import XCTest
@testable import KestrelCore

final class RoutineTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// 2026-12-23 is a Wednesday.
    private func date(_ day: Int, _ hour: Int, _ minute: Int, month: Int = 12, year: Int = 2026) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func routine(_ s: RoutineSchedule?, lastRun: Date? = nil, enabled: Bool = true) -> Routine {
        Routine(name: "R", prompt: "do it", schedule: s, enabled: enabled, lastRun: lastRun)
    }

    func testNoSchedule() {
        XCTAssertNil(routine(nil).nextRun(after: date(23, 8, 0), calendar: cal))
    }

    func testDaily() {
        let r = routine(.daily(hour: 9, minute: 0))
        XCTAssertEqual(r.nextRun(after: date(23, 8, 59), calendar: cal), date(23, 9, 0))
        // Strictly after: exactly 09:00 moves to tomorrow.
        XCTAssertEqual(r.nextRun(after: date(23, 9, 0), calendar: cal), date(24, 9, 0))
        XCTAssertEqual(r.nextRun(after: date(23, 22, 0), calendar: cal), date(24, 9, 0))
        // Rolls over the year.
        XCTAssertEqual(r.nextRun(after: date(31, 10, 0), calendar: cal), date(1, 9, 0, month: 1, year: 2027))
    }

    func testWeekdaysSkipsWeekend() {
        let r = routine(.weekdays(hour: 8, minute: 30))
        // Wednesday morning → same day.
        XCTAssertEqual(r.nextRun(after: date(23, 7, 0), calendar: cal), date(23, 8, 30))
        // Friday 25th after 08:30 → Monday 28th.
        XCTAssertEqual(r.nextRun(after: date(25, 9, 0), calendar: cal), date(28, 8, 30))
        // Saturday → Monday.
        XCTAssertEqual(r.nextRun(after: date(26, 7, 0), calendar: cal), date(28, 8, 30))
    }

    func testWeekly() {
        // Monday = 2.
        let r = routine(.weekly(weekday: 2, hour: 18, minute: 15))
        XCTAssertEqual(r.nextRun(after: date(23, 12, 0), calendar: cal), date(28, 18, 15))
        XCTAssertEqual(r.nextRun(after: date(28, 18, 15), calendar: cal), date(4, 18, 15, month: 1, year: 2027))
        // Wednesday = 4, later today.
        let w = routine(.weekly(weekday: 4, hour: 20, minute: 0))
        XCTAssertEqual(w.nextRun(after: date(23, 12, 0), calendar: cal), date(23, 20, 0))
        XCTAssertNil(routine(.weekly(weekday: 9, hour: 1, minute: 0)).nextRun(after: date(23, 12, 0), calendar: cal))
    }

    func testEveryMinutes() {
        let now = date(23, 10, 0)
        // Never run: one interval from now.
        XCTAssertEqual(routine(.everyMinutes(30)).nextRun(after: now, calendar: cal), date(23, 10, 30))
        // Counts from the last run.
        XCTAssertEqual(routine(.everyMinutes(30), lastRun: date(23, 9, 50)).nextRun(after: now, calendar: cal),
                       date(23, 10, 20))
        // Long gap: next slot on the last-run grid after now.
        XCTAssertEqual(routine(.everyMinutes(30), lastRun: date(23, 8, 0)).nextRun(after: now, calendar: cal),
                       date(23, 10, 30))
        // Below the minimum is clamped to 15.
        XCTAssertEqual(routine(.everyMinutes(5)).nextRun(after: now, calendar: cal), date(23, 10, 15))
    }

    func testPending() {
        let r = routine(.daily(hour: 9, minute: 0))
        XCTAssertEqual(r.pending(now: date(23, 9, 0), since: date(23, 8, 50), calendar: cal), .due(date(23, 9, 0)))
        XCTAssertEqual(r.pending(now: date(23, 8, 59), since: date(23, 8, 50), calendar: cal), .notDue)
        // Woke from sleep at 11:00: 09:00 is more than 10 minutes old.
        XCTAssertEqual(r.pending(now: date(23, 11, 0), since: date(23, 8, 50), calendar: cal), .missed(date(23, 9, 0)))
        // Already ran today.
        let ran = routine(.daily(hour: 9, minute: 0), lastRun: date(23, 9, 0))
        XCTAssertEqual(ran.pending(now: date(23, 9, 5), since: date(23, 8, 50), calendar: cal), .notDue)
        // Disabled never fires.
        XCTAssertEqual(routine(.daily(hour: 9, minute: 0), enabled: false)
            .pending(now: date(23, 9, 0), since: date(23, 8, 50), calendar: cal), .notDue)
    }

    func testCodableRoundTrip() throws {
        let items = [
            routine(.daily(hour: 7, minute: 5)), routine(.weekdays(hour: 8, minute: 0)),
            routine(.weekly(weekday: 3, hour: 9, minute: 45)), routine(.everyMinutes(45), lastRun: date(23, 1, 0)),
            routine(nil),
        ]
        let data = try JSONEncoder().encode(items)
        XCTAssertEqual(try JSONDecoder().decode([Routine].self, from: data), items)
    }

    func testSummary() {
        XCTAssertEqual(RoutineSchedule.daily(hour: 9, minute: 5).summary(calendar: cal), "Daily 09:05")
        XCTAssertEqual(RoutineSchedule.everyMinutes(30).summary(calendar: cal), "Every 30 min")
        XCTAssertEqual(RoutineSchedule.everyMinutes(60).summary(calendar: cal), "Every hour")
    }
}
