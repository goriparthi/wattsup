import Foundation

/// Spots a charger arriving: a reading off power, then a settled one. Only a real unplug arms it,
/// since a dark wake reads a plugged in charger at 5 V without ever going off power.
public struct GreetingTracker: Sendable {
    public struct Arrival: Equatable, Sendable {
        public var snapshot: PowerSnapshot
        /// The most recent sighting of this physical charger before now; nil for a new one
        public var lastSeen: Date?
        public var previous: ChargerRecord?
        public var connectedAt: Date

        public init(snapshot: PowerSnapshot, lastSeen: Date?, previous: ChargerRecord?, connectedAt: Date) {
            self.snapshot = snapshot
            self.lastSeen = lastSeen
            self.previous = previous
            self.connectedAt = connectedAt
        }
    }

    /// One hello per charger in this span, so a flaky cable dropping out does not chatter.
    public static let repeatAfter: TimeInterval = 60
    /// How long to wait after settling for macOS's time to full before greeting without it.
    public static let estimateWait: TimeInterval = 20

    private var armed = false
    private var pending: Arrival?
    private var greeted: [String: Date] = [:]

    public init() {}

    /// Feed every reading before it is folded into the log; returns an arrival once it is ready.
    public mutating func update(_ s: PowerSnapshot, verdict: ChargerAssessment.Verdict, log: ChargerLog) -> Arrival? {
        guard s.isExternalPower, let adapter = s.adapter else {
            armed = true
            pending = nil
            return nil
        }
        guard verdict != .negotiating else { return nil }
        let fp = adapter.fingerprint

        if var p = pending {
            guard p.snapshot.adapter?.fingerprint == fp else { pending = nil; armed = true; return nil }
            let ready = s.state != .charging || s.minutesToFull != nil
                || s.date.timeIntervalSince(p.connectedAt) >= Self.estimateWait
            guard ready else { return nil }
            pending = nil
            greeted[fp] = s.date
            p.snapshot = s
            return p
        }

        // At launch the charger was already in, so nothing arrived
        guard armed else { return nil }
        armed = false
        if let last = greeted[fp], s.date.timeIntervalSince(last) < Self.repeatAfter { return nil }
        let brick = log.record(for: fp)?.brick
        let members = log.records.filter { $0.fingerprint == fp || (brick != nil && $0.brick == brick) }
        let latest = members.max { $0.lastSeen < $1.lastSeen }
        pending = Arrival(snapshot: s, lastSeen: latest?.lastSeen, previous: log.record(for: fp) ?? latest,
                          connectedAt: s.date)
        return update(s, verdict: verdict, log: log)
    }
}

/// The hello shown when a charger is plugged in: when it was last seen, how long to full, how
/// efficient it runs, and what you have been through together. Measured values only.
public struct ChargerGreeting: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var lines: [String]
    public var ceilingWatts: Double?
    public var isNew: Bool
    /// When the charger was plugged in; one greeting per arrival
    public var date: Date

    public var body: String { lines.joined(separator: "\n") }

    public init(_ a: GreetingTracker.Arrival, log: ChargerLog, sessions: [ChargingSession],
                calendar: Calendar = .current, locale: Locale = .current) {
        let s = a.snapshot
        let adapter = s.adapter
        let fp = adapter?.fingerprint
        let name = log.name(for: fp) ?? a.previous.flatMap { log.name(for: $0.fingerprint) } ?? adapter?.title ?? "Charger"
        isNew = a.lastSeen == nil
        date = a.connectedAt
        ceilingWatts = adapter?.ceilingWatts

        if let seen = a.lastSeen {
            let away = s.date.timeIntervalSince(seen)
            if away < 600 {
                title = "Back already, \(name)"
                subtitle = "Unplugged for " + (away < 60 ? "\(max(1, Int(away))) s" : Units.duration(minutes: Int(away / 60)))
            } else {
                title = away >= 14 * 86400 ? "Long time no see, \(name)" : "Welcome back, \(name)"
                subtitle = "Last plugged in \(Units.seen(seen, now: s.date, calendar: calendar, locale: locale)), \(Units.ago(away))"
            }
        } else {
            title = "Nice to meet you, \(name)"
            subtitle = "First time Wattsup has seen this charger"
        }

        var lines: [String] = []
        lines.append(Self.plan(s, calendar: calendar, locale: locale))
        if let adapter { lines.append(Self.power(adapter, isNew: isNew)) }

        if let e = ChargerEfficiency(snapshot: s) {
            lines.append("Running \(Units.percent(e.efficiency)) efficient (\(e.grade.title)), \(Units.watts(e.lossWatts)) lost as heat.")
        } else if let avg = a.previous?.averageEfficiency {
            lines.append("Usually \(Units.percent(avg)) efficient (\(ChargerEfficiency.Grade.of(avg).title)).")
        }

        let brick = a.previous?.brick ?? fp
        let mine = sessions.filter { (log.record(for: $0.charger)?.brick ?? $0.charger) == brick }
            .sorted { $0.start < $1.start }
        if let last = mine.last {
            let wh = mine.reduce(0) { $0 + $1.batteryWh }
            let hours = log.records.filter { $0.brick == brick }.reduce(0) { $0 + $1.secondsConnected } / 3600
            var together = "\(Self.ordinal(mine.count + 1, locale: locale)) charge together"
            together += hours >= 1 ? String(format: ": %.0f h connected, %.0f Wh banked.", hours, wh) : "."
            lines.append(together)
            let minutes = max(1, Int(last.duration / 60))
            lines.append("Last time: \(last.startPercent)% to \(last.endPercent)% in \(Units.duration(minutes: minutes)).")
        }
        if let fact = Self.standout(adapter, previous: a.previous, log: log, brick: brick, locale: locale) {
            lines.append(fact)
        }
        self.lines = lines
    }

    /// How the battery is set: time to full with the clock time, or why it is not charging.
    static func plan(_ s: PowerSnapshot, calendar: Calendar, locale: Locale) -> String {
        switch s.state {
        case .charging:
            guard let m = s.minutesToFull ?? s.estimatedMinutes else { return "At \(s.percent)% and charging." }
            let f = DateFormatter()
            f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = locale
            f.dateStyle = .none; f.timeStyle = .short
            let by = f.string(from: s.date.addingTimeInterval(Double(m) * 60))
            let about = s.minutesToFull == nil ? "about " : ""
            return "At \(s.percent)%, full in \(about)\(Units.duration(minutes: m)), by \(by)."
        case .full: return "Battery is full, so the charger runs the Mac directly."
        case .held: return "Charging on hold at \(s.percent)%; the charger runs the Mac directly."
        case .discharging: return "At \(s.percent)%."
        }
    }

    static func power(_ a: AdapterInfo, isNew: Bool) -> String {
        var s: String
        if let v = a.negotiatedVolts, let amps = a.negotiatedAmps, v > 0, amps > 0 {
            s = "Negotiated \(trim(v)) V at \(trim(amps)) A, a \(Units.watts(v * amps, digits: 0)) ceiling"
        } else {
            s = "Ceiling \(Units.watts(a.ceilingWatts, digits: 0))"
        }
        if isNew, a.profiles.count > 1 {
            s += " from a menu of \(a.profiles.count) profiles"
            if let best = a.bestProfile, best.watts > (a.ceilingWatts ?? 0) + 0.5 {
                s += ", up to \(Units.watts(best.watts, digits: 0))"
            }
        }
        return s + "."
    }

    /// One fun fact that is still a measurement: rank by power, peak seen, or the report card.
    static func standout(_ adapter: AdapterInfo?, previous: ChargerRecord?, log: ChargerLog, brick: String?,
                         locale: Locale) -> String? {
        var bricks: [String: Double] = [:]
        for r in log.records where r.brick != brick {
            bricks[r.brick] = max(bricks[r.brick] ?? 0, r.ceilingWatts ?? 0)
        }
        let mine = max(adapter?.ceilingWatts ?? 0, previous?.ceilingWatts ?? 0)
        let others = bricks.values.filter { $0 > 0 }
        if previous == nil {
            if !others.isEmpty, mine > others.max()! + 0.5 {
                return "The most powerful of the \(others.count + 1) chargers you have plugged in."
            }
            return "Charger \(ordinal(bricks.count + 1, locale: locale)) in your collection."
        }
        if others.count >= 1, mine > others.max()! + 0.5 {
            return "Your most powerful charger, of \(others.count + 1)."
        }
        if let p = previous, p.peakInputWatts >= 1 {
            var fact = "Peak seen on it: \(Units.watts(p.peakInputWatts, digits: 0))"
            if let grade = p.quality { fact += ", report card \(grade.title)" }
            return fact + "."
        }
        return nil
    }

    static func trim(_ v: Double) -> String { String(format: "%g", (v * 100).rounded() / 100) }

    static func ordinal(_ n: Int, locale: Locale) -> String {
        let f = NumberFormatter()
        f.numberStyle = .ordinal
        f.locale = locale
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}
