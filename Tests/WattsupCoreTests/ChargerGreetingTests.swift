import XCTest
@testable import WattsupCore

final class ChargerGreetingTests: XCTestCase {
    let en = Locale(identifier: "en_US")
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func snap(_ d: [String: Any] = Fixture.charging(), at t: Double) -> PowerSnapshot { Fixture.snapshot(d, at: t) }
    var fp: String { snap(at: 0).adapter!.fingerprint }

    /// A log that last saw the fixture charger at `seen`, with one other 30 W brick.
    func log(seen: Double?) -> ChargerLog {
        var log = ChargerLog()
        if let seen {
            // An hour on the charger, read every 20 s
            for t in stride(from: seen - 3600, through: seen, by: 20) {
                log.record(snap(at: t), verdict: "Charger has headroom")
            }
        }
        var other = Fixture.charging()
        var adapter = Fixture.adapter45
        adapter["Watts"] = 30; adapter["Current"] = 1500
        other["AdapterDetails"] = adapter
        log.record(snap(other, at: -500_000), verdict: "Charger has headroom")
        return log
    }

    func testLaunchOnChargerStaysQuiet() {
        var t = GreetingTracker()
        XCTAssertNil(t.update(snap(at: 100), verdict: .headroom, log: log(seen: 0)))
        XCTAssertNil(t.update(snap(at: 102), verdict: .headroom, log: log(seen: 0)))
    }

    func testWaitsForNegotiationThenGreetsWithPreviousVisit() {
        var t = GreetingTracker()
        let l = log(seen: 0)
        XCTAssertNil(t.update(snap(Fixture.discharging(), at: 86_000), verdict: .unplugged, log: l))
        XCTAssertNil(t.update(snap(at: 86_400), verdict: .negotiating, log: l), "never during negotiation")
        let a = t.update(snap(at: 86_410), verdict: .measuring, log: l)
        XCTAssertEqual(a?.lastSeen, Date(timeIntervalSinceReferenceDate: 0))
        XCTAssertNil(t.update(snap(at: 86_412), verdict: .measuring, log: l), "once per arrival")
    }

    func testQuickReplugIsGreetedButAFlakyCableIsNot() {
        var t = GreetingTracker()
        let l = log(seen: 1000)
        _ = t.update(snap(Fixture.discharging(), at: 1002), verdict: .unplugged, log: l)
        let a = t.update(snap(at: 1004), verdict: .measuring, log: l)
        XCTAssertNotNil(a, "a deliberate replug is a plug in")
        XCTAssertEqual(ChargerGreeting(a!, log: l, sessions: []).subtitle, "Unplugged for 4 s")
        _ = t.update(snap(Fixture.discharging(), at: 1010), verdict: .unplugged, log: l)
        XCTAssertNil(t.update(snap(at: 1012), verdict: .measuring, log: l), "one hello a minute per charger")
    }

    func testDarkWakeAtFiveVoltsWithoutUnplugIsQuiet() {
        var t = GreetingTracker()
        var fiveVolt = Fixture.charging()
        var adapter = Fixture.adapter45
        adapter["AdapterVoltage"] = 5000; adapter["Current"] = 3000; adapter["UsbHvcHvcIndex"] = 0
        fiveVolt["AdapterDetails"] = adapter
        XCTAssertNil(t.update(snap(at: 0), verdict: .headroom, log: log(seen: nil)))
        XCTAssertNil(t.update(snap(fiveVolt, at: 2), verdict: .measuring, log: log(seen: nil)))
        XCTAssertNil(t.update(snap(at: 40), verdict: .measuring, log: log(seen: nil)))
    }

    func testHoldsForTimeToFullButNotForever() {
        var t = GreetingTracker()
        let l = log(seen: nil)
        var calculating = Fixture.charging(); calculating["AvgTimeToFull"] = 65535; calculating["TimeRemaining"] = 65535
        _ = t.update(snap(Fixture.discharging(), at: 0), verdict: .unplugged, log: l)
        XCTAssertNil(t.update(snap(calculating, at: 10), verdict: .measuring, log: l))
        XCTAssertNil(t.update(snap(calculating, at: 20), verdict: .measuring, log: l))
        XCTAssertNotNil(t.update(snap(calculating, at: 10 + GreetingTracker.estimateWait), verdict: .measuring, log: l))
    }

    func testReturningGreetingTellsTheStory() {
        let l = log(seen: 0)
        let session = ChargingSession(start: Date(timeIntervalSinceReferenceDate: -3600), end: Date(timeIntervalSinceReferenceDate: 0),
                                      charger: fp, chargerTitle: "45 W USB-C charger", startPercent: 22, endPercent: 100,
                                      batteryWh: 61, wallWh: 70, peakInputWatts: 44, limitedSeconds: 0, minutesTo80: 40)
        let a = GreetingTracker.Arrival(snapshot: snap(at: 3 * 86400), lastSeen: Date(timeIntervalSinceReferenceDate: 0),
                                        previous: l.record(for: fp), connectedAt: Date(timeIntervalSinceReferenceDate: 3 * 86400))
        let g = ChargerGreeting(a, log: l, sessions: [session], calendar: cal, locale: en)
        XCTAssertEqual(g.title, "Welcome back, 45 W USB-C charger")
        XCTAssertTrue(g.subtitle.hasSuffix(", 3 days ago"), g.subtitle)
        XCTAssertEqual(g.lines[0].replacingOccurrences(of: "\u{202F}", with: " "), "At 89%, full in 47 min, by 12:47 AM.")
        XCTAssertEqual(g.lines[1], "Negotiated 20 V at 2.25 A, a 45 W ceiling.")
        XCTAssertTrue(g.lines[2].hasPrefix("Running 97% efficient (Excellent)"), g.lines[2])
        XCTAssertEqual(g.lines[3], "2nd charge together: 1 h connected, 61 Wh banked.")
        XCTAssertEqual(g.lines[4], "Last time: 22% to 100% in 1 h.")
        XCTAssertEqual(g.lines[5], "Your most powerful charger, of 2.")
        XCTAssertFalse(g.isNew)
    }

    func testNewChargerIsIntroduced() {
        let l = log(seen: nil)
        let a = GreetingTracker.Arrival(snapshot: snap(at: 0), lastSeen: nil, previous: nil,
                                        connectedAt: Date(timeIntervalSinceReferenceDate: 0))
        let g = ChargerGreeting(a, log: l, sessions: [], calendar: cal, locale: en)
        XCTAssertEqual(g.title, "Nice to meet you, 45 W USB-C charger")
        XCTAssertEqual(g.subtitle, "First time Wattsup has seen this charger")
        XCTAssertEqual(g.lines[1], "Negotiated 20 V at 2.25 A, a 45 W ceiling from a menu of 5 profiles.")
        XCTAssertEqual(g.lines.last, "The most powerful of the 2 chargers you have plugged in.")
        XCTAssertTrue(g.isNew)
    }

    func testLongAbsenceAndAgo() {
        XCTAssertEqual(Units.ago(30), "1 min ago")
        XCTAssertEqual(Units.ago(5 * 3600), "5 h ago")
        XCTAssertEqual(Units.ago(3 * 86400), "3 days ago")
        XCTAssertEqual(Units.ago(30 * 86400), "4 weeks ago")
        let a = GreetingTracker.Arrival(snapshot: snap(at: 20 * 86400), lastSeen: Date(timeIntervalSinceReferenceDate: 0),
                                        previous: nil, connectedAt: Date(timeIntervalSinceReferenceDate: 20 * 86400))
        XCTAssertTrue(ChargerGreeting(a, log: ChargerLog(), sessions: []).title.hasPrefix("Long time no see"))
    }

    func testNewAlertKindsJoinOldSavedLists() {
        XCTAssertEqual(AlertKind.newDefaults(known: nil), [.chargerHello])
        XCTAssertEqual(AlertKind.newDefaults(known: AlertKind.allCases.map(\.rawValue)), [])
    }
}
