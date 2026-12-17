import AppKit
import Observation
import UserNotifications
import WattsupCore

/// Feeds each reading to the alert rules and posts what they return as notifications.
@MainActor
final class AlertCenter {
    private var engine: AlertEngine
    private let settings: AppSettings
    /// Notifications need a real app bundle; the bare debug binary has none.
    private let canNotify = Bundle.main.bundleIdentifier != nil

    private let router = NotificationRouter()
    let access = NotificationAccess()

    init(settings: AppSettings) {
        self.settings = settings
        engine = AlertEngine(enabled: settings.alerts, chargedLevel: settings.chargedAlertLevel)
    }

    /// Clicking a charger hello or receipt opens the dashboard.
    var openDashboard: (() -> Void)? {
        get { router.open }
        set { router.open = newValue }
    }

    func start() {
        guard canNotify else { return }
        UNUserNotificationCenter.current().delegate = router
        guard !settings.alerts.isEmpty else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [access] granted, error in
            if let error { log.error("Notification permission failed: \(error.localizedDescription)") }
            log.info("Notifications \(granted ? "allowed" : "not allowed")")
            DispatchQueue.main.async { access.refresh() }
        }
    }

    private var lastReceipt: Date?

    /// Posts a finished charging session, if the user turned receipts on.
    func receipt(_ session: ChargingSession?, chargerName: String?) {
        guard let session, session.start != lastReceipt else { return }
        lastReceipt = session.start
        guard canNotify, settings.alerts.contains(.chargingReceipt) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Charged on \(chargerName ?? session.chargerTitle)"
        content.body = session.summary
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "receipt-\(session.start.timeIntervalSince1970)",
                                                                    content: content, trigger: nil)) { error in
            if let error { log.error("Could not post a receipt: \(error.localizedDescription)") }
        }
    }

    private var lastGreeting: Date?

    /// Posts the hello for a charger just plugged in, with its ceiling as the thumbnail.
    func greet(_ hello: ChargerGreeting?) {
        guard let hello, hello.date != lastGreeting else { return }
        lastGreeting = hello.date
        guard canNotify, settings.alerts.contains(.chargerHello) else { return }
        let content = UNMutableNotificationContent()
        content.title = hello.title
        content.subtitle = hello.subtitle
        content.body = hello.body
        content.threadIdentifier = "charger-hello"
        content.userInfo = ["open": "dashboard"]
        if let url = GreetingArt.write(hello),
           let art = try? UNNotificationAttachment(identifier: "ceiling", url: url) {
            content.attachments = [art]
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hello-\(hello.date.timeIntervalSince1970)",
                                                                    content: content, trigger: nil)) { error in
            if let error { log.error("Could not post a charger hello: \(error.localizedDescription)") }
        }
    }

    func evaluate(_ snapshot: PowerSnapshot?, _ assessment: ChargerAssessment?) {
        guard let snapshot else { return }
        engine.enabled = settings.alerts
        engine.chargedLevel = settings.chargedAlertLevel
        for event in engine.evaluate(snapshot, assessment: assessment) {
            log.info("Alert: \(event.title)")
            guard canNotify else { continue }
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            let request = UNNotificationRequest(identifier: "\(event.kind.rawValue)-\(Date().timeIntervalSince1970)",
                                                content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error { log.error("Could not post notification: \(error.localizedDescription)") }
            }
        }
    }
}

/// Whether macOS lets Wattsup post, so Settings can say so instead of failing silently.
@MainActor @Observable
final class NotificationAccess {
    private(set) var isBlocked: Bool

    /// `blocked` presets the state for offscreen renders, where macOS cannot be asked.
    init(blocked: Bool = false) { isBlocked = blocked }

    func refresh() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let blocked = settings.authorizationStatus == .denied
            DispatchQueue.main.async { self.isBlocked = blocked }
        }
    }
}

/// Shows banners even while Wattsup's popover is frontmost, and routes clicks.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    @MainActor var open: (() -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let wantsDashboard = response.notification.request.content.userInfo["open"] as? String == "dashboard"
            && response.actionIdentifier == UNNotificationDefaultActionIdentifier
        DispatchQueue.main.async {
            if wantsDashboard { MainActor.assumeIsolated { self.open?() } }
            done()
        }
    }
}

/// The hello's thumbnail: the charger's ceiling in watts under a charging bolt, in brand colors.
@MainActor
enum GreetingArt {
    static let side: CGFloat = 256

    static func image(_ hello: ChargerGreeting) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                Brand.canvas.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 56, yRadius: 56).fill()
                (hello.isNew ? Brand.citron : Brand.charging).setStroke()
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 10, dy: 10), xRadius: 48, yRadius: 48)
                ring.lineWidth = 8
                ring.stroke()
                if let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 64, weight: .bold)
                        .applying(.init(paletteColors: [hello.isNew ? Brand.citron : Brand.charging]))) {
                    let s = bolt.size
                    bolt.draw(in: NSRect(x: (side - s.width) / 2, y: 140, width: s.width, height: s.height))
                }
                let watts = hello.ceilingWatts.map { String(format: "%.0f W", $0) } ?? "USB-C"
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                let big = NSAttributedString(string: watts, attributes: [
                    .font: NSFont.systemFont(ofSize: 76, weight: .heavy), .foregroundColor: Brand.textPrimary,
                    .paragraphStyle: style])
                big.draw(in: NSRect(x: 0, y: 44, width: side, height: 92))
                let caption = NSAttributedString(string: hello.isNew ? "NEW" : "WELCOME BACK", attributes: [
                    .font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: Brand.textSecondary,
                    .kern: 2, .paragraphStyle: style])
                caption.draw(in: NSRect(x: 0, y: 22, width: side, height: 28))
            }
            return true
        }
    }

    /// The notification store moves the file it is given, so each hello gets its own.
    static func write(_ hello: ChargerGreeting, to dir: URL? = nil) -> URL? {
        let folder = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("WattsupHello", isDirectory: true)
        let url = folder.appendingPathComponent("hello-\(Int(hello.date.timeIntervalSince1970)).png")
        let img = image(hello)
        guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            log.error("Could not draw the charger hello thumbnail")
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            log.error("Could not save the charger hello thumbnail: \(error.localizedDescription)")
            return nil
        }
    }
}
