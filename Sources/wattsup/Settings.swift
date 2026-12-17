import Foundation
import Observation
import ServiceManagement
import WattsupCore

enum MenuBarIcon: String, CaseIterable, Identifiable {
    case power, battery, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .power: return "Power, bolt and plug"
        case .battery: return "Battery state"
        case .none: return "None"
        }
    }
}

enum MenuBarLayout: String, CaseIterable, Identifiable {
    case line, stacked
    var id: String { rawValue }
    var title: String { self == .line ? "Single line" : "Stacked, two rows" }
}

/// User preferences, persisted in UserDefaults.
@MainActor @Observable
final class AppSettings {
    private enum Key {
        static let metrics = "menuBarMetrics", order = "menuBarOrder", icon = "menuBarIcon", colors = "menuBarColors"
        static let layout = "menuBarLayout", autoUpdate = "checksForUpdates", outlined = "menuBarOutlined"
        static let alerts = "alerts", alertsOffered = "alertsOffered", chargedLevel = "chargedAlertLevel", price = "electricityPricePerKWh"
    }
    private let defaults: UserDefaults

    /// Every reading in the user's order; the checkbox state lives in `shown`.
    var order: [MenuBarMetric] {
        didSet { defaults.set(MenuBarMetric.encode(order), forKey: Key.order) }
    }
    var shown: Set<MenuBarMetric> {
        didSet { defaults.set(MenuBarMetric.encode(metrics), forKey: Key.metrics) }
    }

    /// The shown readings, left to right in the menu bar or top row first when stacked.
    var metrics: [MenuBarMetric] {
        get { order.filter(shown.contains) }
        set {
            shown = Set(newValue)
            order = MenuBarMetric.completeOrder(newValue + order.filter { !newValue.contains($0) })
        }
    }
    var icon: MenuBarIcon { didSet { defaults.set(icon.rawValue, forKey: Key.icon) } }
    var usesColors: Bool { didSet { defaults.set(usesColors, forKey: Key.colors) } }
    var outlined: Bool { didSet { defaults.set(outlined, forKey: Key.outlined) } }
    var layout: MenuBarLayout { didSet { defaults.set(layout.rawValue, forKey: Key.layout) } }
    var checksForUpdates: Bool { didSet { defaults.set(checksForUpdates, forKey: Key.autoUpdate) } }
    var alerts: Set<AlertKind> { didSet { defaults.set(alerts.map(\.rawValue).sorted(), forKey: Key.alerts) } }
    var chargedAlertLevel: Int { didSet { defaults.set(chargedAlertLevel, forKey: Key.chargedLevel) } }
    /// Optional, in the local currency; zero or unset hides cost.
    var pricePerKWh: Double { didSet { defaults.set(pricePerKWh, forKey: Key.price) } }

    /// A bare debug binary has no bundle; registering it makes macOS open it in Terminal at login.
    static let isBundledApp = Bundle.main.bundleURL.pathExtension == "app"
    private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var loginItemError: String?

    /// Injectable so tests never touch the real preferences.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.string(forKey: Key.metrics).map(MenuBarMetric.decode) ?? MenuBarMetric.defaults
        shown = Set(saved)
        // Builds before full ordering only saved the shown list; those lead, the rest follow
        order = MenuBarMetric.completeOrder(defaults.string(forKey: Key.order).map(MenuBarMetric.decode) ?? saved)
        icon = defaults.string(forKey: Key.icon).flatMap(MenuBarIcon.init) ?? .power
        usesColors = defaults.object(forKey: Key.colors) as? Bool ?? true
        outlined = defaults.object(forKey: Key.outlined) as? Bool ?? true
        layout = defaults.string(forKey: Key.layout).flatMap(MenuBarLayout.init) ?? .line
        checksForUpdates = defaults.object(forKey: Key.autoUpdate) as? Bool ?? true
        var savedAlerts = (defaults.array(forKey: Key.alerts) as? [String]).map { Set($0.compactMap(AlertKind.init)) }
        if savedAlerts != nil {
            // Kinds added since the list was saved join it at their default; observers do not run in init
            savedAlerts?.formUnion(AlertKind.newDefaults(known: defaults.array(forKey: Key.alertsOffered) as? [String]))
            defaults.set(savedAlerts!.map(\.rawValue).sorted(), forKey: Key.alerts)
        }
        defaults.set(AlertKind.allCases.map(\.rawValue), forKey: Key.alertsOffered)
        alerts = savedAlerts ?? Set(AlertKind.allCases.filter(\.enabledByDefault))
        chargedAlertLevel = defaults.object(forKey: Key.chargedLevel) as? Int ?? 80
        pricePerKWh = defaults.double(forKey: Key.price)
    }

    /// Showing or hiding a reading never moves it; its place in the order is kept.
    func toggle(_ metric: MenuBarMetric) {
        if shown.contains(metric) { shown.remove(metric) } else { shown.insert(metric) }
    }

    /// Moves a reading one place earlier or later in the full order.
    func shift(_ metric: MenuBarMetric, by offset: Int) {
        guard let i = order.firstIndex(of: metric), order.indices.contains(i + offset) else { return }
        order.swapAt(i, i + offset)
    }

    func resetMenuBar() {
        order = MenuBarMetric.defaultOrder
        shown = Set(MenuBarMetric.defaults)
        layout = .line
        usesColors = true
        icon = .power
        outlined = true
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        guard Self.isBundledApp else {
            loginItemError = "Only the installed Wattsup.app can open at login."
            return
        }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            log.error("Login item change failed: \(error.localizedDescription)")
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }
}
