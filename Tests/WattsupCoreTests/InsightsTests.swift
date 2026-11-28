import XCTest
@testable import WattsupCore

final class SessionTests: XCTestCase {
    func charging(_ pct: Int, batteryMA: Int = 3000) -> [String: Any] {
        var d = Fixture.charging(input: 43000, battery: batteryMA)
        d["CurrentCapacity"] = pct
        return d
    }

    func testReceiptFromPlugInToUnplug() throws {
        var t = SessionTracker()
        var finished: ChargingSession?
        // 20 minutes at 2 s steps, rising from 60% to 85%
        for i in 0...600 {
            let pct = 60 + i * 25 / 600
            finished = t.update(Fixture.snapshot(charging(pct), at: Double(i) * 2), limited: i < 300) ?? finished
        }
        XCTAssertNil(finished, "still plugged in")
        XCTAssertNil(t.update(Fixture.snapshot(Fixture.discharging(), at: 1202), limited: false), "could be a blip")
        finished = t.update(Fixture.snapshot(Fixture.discharging(), at: 1212), limited: false)
        let s = try XCTUnwrap(finished)
        XCTAssertEqual(s.startPercent, 60)
        XCTAssertEqual(s.endPercent, 85)
        XCTAssertEqual(s.duration, 1200, accuracy: 0.01)
        // 12.789 V x 3 A for 1200 s is about 12.8 Wh into the battery
        XCTAssertEqual(s.batteryWh, 12.789 * 3 * 1200 / 3600, accuracy: 0.1)
        XCTAssertEqual(s.limitedShare, 0.5, accuracy: 0.01)
        XCTAssertNotNil(s.minutesTo80)
        XCTAssertTrue(s.summary.hasPrefix("60% to 85% in 20 min"), s.summary)
    }

    func testBlipsAreNotReceipts() {
        var t = SessionTracker()
        _ = t.update(Fixture.snapshot(charging(50), at: 0), limited: false)
        _ = t.update(Fixture.snapshot(charging(50), at: 30), limited: false)
        XCTAssertNil(t.update(Fixture.snapshot(Fixture.discharging(), at: 32), limited: false), "under two minutes")
        XCTAssertNil(t.update(Fixture.snapshot(Fixture.discharging(), at: 50), limited: false), "under two minutes")
    }

    /// The same brick read at its 5 V start state, as a dark wake does for a moment.
    func fiveVolt(_ pct: Int) -> [String: Any] {
        var d = charging(pct)
        d["AdapterDetails"] = ["IsWireless": false, "AdapterVoltage": 5000, "Watts": 15, "Current": 3000,
                               "UsbHvcHvcIndex": 0, "UsbHvcMenu": [["Index": 0, "MaxCurrent": 3000, "MaxVoltage": 5000]]]
        return d
    }

    func testDarkWakeBlipKeepsOneSession() throws {
        var t = SessionTracker()
        var finished: [ChargingSession] = []
        func feed(_ d: [String: Any], _ at: Double) { if let f = t.update(Fixture.snapshot(d, at: at), limited: false) { finished.append(f) } }
        for i in 0...300 { feed(charging(90), Double(i) * 2) }
        feed(fiveVolt(90), 602)
        feed(fiveVolt(90), 604)
        for i in 0...300 { feed(charging(91), 606 + Double(i) * 2) }
        XCTAssertTrue(finished.isEmpty, "a 4 s blip is not an unplug")
        feed(Fixture.discharging(), 1300)
        feed(Fixture.discharging(), 1320)
        let s = try XCTUnwrap(finished.first)
        XCTAssertEqual(finished.count, 1)
        XCTAssertEqual(s.duration, 1206, accuracy: 0.01)
        XCTAssertEqual(s.endPercent, 91)
    }

    func testSwapToAnotherChargerStartsWhenItArrived() throws {
        var t = SessionTracker()
        var finished: [ChargingSession] = []
        func feed(_ d: [String: Any], _ at: Double) { if let f = t.update(Fixture.snapshot(d, at: at), limited: false) { finished.append(f) } }
        for i in 0...150 { feed(charging(50), Double(i) * 2) }
        for i in 0...200 { feed(fiveVolt(51), 302 + Double(i) * 2) }
        let first = try XCTUnwrap(finished.first)
        XCTAssertEqual(first.duration, 300, accuracy: 0.01)
        feed(Fixture.discharging(), 800)
        feed(Fixture.discharging(), 820)
        XCTAssertEqual(finished.count, 2)
        XCTAssertEqual(finished[1].start.timeIntervalSince(first.end), 2, accuracy: 0.01, "starts at the first 5 V reading")
    }

    func receipt(_ start: Double, _ end: Double, charger: String = "a", from: Int, to: Int, wh: Double) -> ChargingSession {
        ChargingSession(start: Date(timeIntervalSince1970: start), end: Date(timeIntervalSince1970: end), charger: charger,
                        chargerTitle: charger, startPercent: from, endPercent: to, batteryWh: wh, wallWh: wh * 1.2,
                        peakInputWatts: wh, limitedSeconds: 10, minutesTo80: nil)
    }

    func testCoalescesReceiptsSplitByARelaunch() throws {
        let merged = ChargingSession.coalesced([receipt(1000, 1600, from: 97, to: 98, wh: 5.9),
                                                receipt(0, 400, from: 90, to: 92, wh: 3),
                                                receipt(1601, 1900, from: 98, to: 99, wh: 1.3),
                                                receipt(1905, 2000, charger: "b", from: 99, to: 99, wh: 0)])
        XCTAssertEqual(merged.count, 3, "a 600 s gap and another charger stay separate")
        let s = merged[1]
        XCTAssertEqual(s.duration, 900, accuracy: 0.01)
        XCTAssertEqual(s.startPercent, 97)
        XCTAssertEqual(s.endPercent, 99)
        XCTAssertEqual(s.batteryWh, 7.2, accuracy: 1e-9)
        XCTAssertEqual(s.peakInputWatts, 5.9)
        XCTAssertEqual(s.limitedSeconds, 20)
    }

    func testCoalescedFindsTimeTo80AcrossTheSplit() throws {
        var a = receipt(0, 600, from: 60, to: 79, wh: 10), b = receipt(601, 900, from: 79, to: 85, wh: 4)
        b.minutesTo80 = 2
        let s = try XCTUnwrap(ChargingSession.coalesced([a, b]).first)
        XCTAssertEqual(try XCTUnwrap(s.minutesTo80), 601.0 / 60 + 2, accuracy: 1e-9)
        a.minutesTo80 = 5
        XCTAssertEqual(ChargingSession.coalesced([a, b]).first?.minutesTo80, 5)
    }
}

final class InsightsTests: XCTestCase {
    func minute(_ i: Int, demand: Double, plugged: Bool = true, percent: Int = 80, temp: Double = 30) -> PowerSample {
        var s = PowerSample(Fixture.snapshot(Fixture.charging(), at: 0))
        s.date = Date(timeIntervalSince1970: Double(i) * 60)
        s.seconds = 60; s.demandWatts = demand; s.isExternalPower = plugged; s.percent = percent; s.temperatureC = temp
        return s
    }

    func brick(_ id: String, watts: Double, name: String) -> Brick {
        var r = ChargerRecord(fingerprint: id, title: "\(Int(watts)) W USB-C charger", ratedWatts: nil, ceilingWatts: watts,
                              profiles: [], firstSeen: Date(), lastSeen: Date(), secondsConnected: 60,
                              peakInputWatts: 0, peakDemandWatts: 0, lastVerdict: nil)
        r.nickname = name
        return Brick.group([r])[0]
    }

    func testPacksTheSmallestThatCoversHeavyUse() throws {
        // Two hours: mostly 20 W, a heavy tail near 60 W
        let samples = (0..<120).map { minute($0, demand: $0 % 20 == 0 ? 62 : 20) }
        let advice = try XCTUnwrap(PackAdvice(samples: samples, bricks: [brick("a", watts: 45, name: "Small"),
                                                                        brick("b", watts: 70, name: "Medium"),
                                                                        brick("c", watts: 100, name: "Big")]))
        XCTAssertEqual(advice.typicalWatts, 20)
        XCTAssertEqual(advice.heavyWatts, 62)
        XCTAssertEqual(advice.keepsUp?.displayName, "Medium")
        XCTAssertEqual(advice.fastest?.displayName, "Big")
        XCTAssertEqual(advice.headline, "Pack Medium")
    }

    func testNeedsAnHourOfChargerTime() {
        XCTAssertNil(PackAdvice(samples: (0..<30).map { minute($0, demand: 20) }, bricks: [brick("a", watts: 45, name: "x")]))
    }

    func testBatteryCareHabits() throws {
        var samples = (0..<1680).map { minute($0, demand: 20, percent: 99, temp: 30) }         // 28 h plugged near full
        samples += (1680..<1800).map { minute($0, demand: 20, plugged: false, percent: 60 - ($0 - 1680) / 2, temp: 41) } // 2 h hot, draining to 1%
        let care = try XCTUnwrap(BatteryCare(samples: samples))
        XCTAssertEqual(care.highChargeHours, 28, accuracy: 0.01)
        XCTAssertEqual(care.hotHours, 2, accuracy: 0.01)
        XCTAssertEqual(care.deepDischarges, 1)
        XCTAssertTrue(care.tips.contains { $0.contains("charge limit") })
        XCTAssertTrue(care.tips.contains { $0.contains("Heat") })
    }

    func testWeeklyAdviceWaitsForADayOfHistory() throws {
        let care = try XCTUnwrap(BatteryCare(samples: (0..<240).map { minute($0, demand: 20, percent: 99) }))
        XCTAssertEqual(care.highChargeHours, 4, accuracy: 0.01, "the plain count still shows")
        XCTAssertFalse(care.tips.contains { $0.contains("hours a week") }, "no weekly projection from 4 hours")
        XCTAssertTrue(care.tips.contains { $0.contains("after a day of history") })
    }
}
