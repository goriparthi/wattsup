import Foundation

/// A receipt for one stretch on a charger: from plugging in to unplugging.
public struct ChargingSession: Codable, Equatable, Sendable, Identifiable {
    public var start: Date
    public var end: Date
    public var charger: String
    public var chargerTitle: String
    public var startPercent: Int
    public var endPercent: Int
    /// Energy that went into the battery and that came from the wall, in watt hours
    public var batteryWh: Double
    public var wallWh: Double
    public var peakInputWatts: Double
    /// Seconds the charger check said the charger was the bottleneck or could not keep up
    public var limitedSeconds: Double
    /// Minutes from plugging in to reaching 80%, when the session started below it
    public var minutesTo80: Double?
    public var id: Date { start }

    public var duration: TimeInterval { end.timeIntervalSince(start) }
    public var averageInputWatts: Double { duration > 0 ? wallWh / (duration / 3600) : 0 }
    public var limitedShare: Double { duration > 0 ? min(1, limitedSeconds / duration) : 0 }

    public var summary: String {
        var s = "\(startPercent)% to \(endPercent)% in \(Units.duration(minutes: max(1, Int(duration / 60))))"
        s += String(format: ", %.0f Wh in, peak %.0f W", batteryWh, peakInputWatts)
        if limitedShare >= 0.5 { s += ", charger limited most of the time" }
        return s
    }
}

public extension ChargingSession {
    /// Joins receipts on the same charger split by a short break, such as an app relaunch.
    static func coalesced(_ sessions: [ChargingSession]) -> [ChargingSession] {
        var out: [ChargingSession] = []
        for s in sessions.sorted(by: { $0.start < $1.start }) {
            guard var prev = out.last, prev.charger == s.charger,
                  s.start.timeIntervalSince(prev.end) <= SessionTracker.reconnectGrace else { out.append(s); continue }
            if prev.minutesTo80 == nil, prev.startPercent < 80 {
                prev.minutesTo80 = s.minutesTo80.map { s.start.timeIntervalSince(prev.start) / 60 + $0 }
                    ?? (s.startPercent >= 80 ? s.start.timeIntervalSince(prev.start) / 60 : nil)
            }
            prev.end = max(prev.end, s.end)
            prev.endPercent = s.endPercent
            prev.batteryWh += s.batteryWh
            prev.wallWh += s.wallWh
            prev.peakInputWatts = max(prev.peakInputWatts, s.peakInputWatts)
            prev.limitedSeconds += s.limitedSeconds
            out[out.count - 1] = prev
        }
        return out
    }
}

/// Builds sessions from readings. Gaps over a minute, such as sleep, are not counted as charging.
public struct SessionTracker: Sendable {
    private var open: ChargingSession?
    /// Last reading on the open session's charger, and the first reading since it went away
    private var lastOnCharger: PowerSnapshot?
    private var awaySince: PowerSnapshot?
    public static let minimumSeconds: TimeInterval = 120
    /// A break shorter than this is the same session: a dark wake briefly reads the charger at 5 V.
    public static let reconnectGrace: TimeInterval = 10

    public init() {}

    private static func fingerprint(_ s: PowerSnapshot) -> String? { s.isExternalPower ? s.adapter?.fingerprint : nil }

    /// Feeds one reading; returns a finished session once the charger has been gone for the grace period.
    public mutating func update(_ s: PowerSnapshot, limited: Bool) -> ChargingSession? {
        let fp = Self.fingerprint(s)
        var finished: ChargingSession?
        if let current = open {
            if fp == current.charger {
                awaySince = nil
                extend(with: s, limited: limited)
                return nil
            }
            let away = awaySince ?? s
            awaySince = away
            guard s.date.timeIntervalSince(away.date) >= Self.reconnectGrace else { return nil }
            finished = current.duration >= Self.minimumSeconds ? current : nil
            open = nil
        }
        guard let fp, let adapter = s.adapter else { awaySince = nil; return finished }
        // The new charger has been there since the old one went away, so the session starts then
        let first = awaySince.flatMap { Self.fingerprint($0) == fp ? $0 : nil } ?? s
        awaySince = nil
        open = ChargingSession(start: first.date, end: first.date, charger: fp, chargerTitle: adapter.title,
                               startPercent: first.percent, endPercent: first.percent, batteryWh: 0, wallWh: 0,
                               peakInputWatts: first.inputWatts ?? 0, limitedSeconds: 0, minutesTo80: nil)
        lastOnCharger = first
        if first.date != s.date { extend(with: s, limited: limited) }
        return finished
    }

    private mutating func extend(with s: PowerSnapshot, limited: Bool) {
        defer { lastOnCharger = s }
        guard var session = open, let previous = lastOnCharger else { return }
        let dt = s.date.timeIntervalSince(previous.date)
        if dt > 0 && dt <= 60 {
            session.batteryWh += max(0, s.batteryWatts) * dt / 3600
            session.wallWh += (s.wallWatts ?? s.inputWatts ?? 0) * dt / 3600
            if limited { session.limitedSeconds += dt }
        }
        session.end = s.date
        session.endPercent = s.percent
        session.peakInputWatts = max(session.peakInputWatts, s.inputWatts ?? 0)
        if session.minutesTo80 == nil, session.startPercent < 80, s.percent >= 80 {
            session.minutesTo80 = s.date.timeIntervalSince(session.start) / 60
        }
        open = session
    }

    /// The session in progress, for saving on quit.
    public var current: ChargingSession? {
        guard let open, open.duration >= Self.minimumSeconds else { return nil }
        return open
    }
}
