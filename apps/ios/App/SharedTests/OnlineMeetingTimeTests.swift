import XCTest
@testable import SukavinaShared

final class OnlineMeetingTimeTests: XCTestCase {
    // 02:00Z is 09:00 in Vietnam.
    private let start = "2026-12-01T02:00:00.000Z"
    private let end = "2026-12-01T03:00:00.000Z"
    private let ended = "2026-12-01T03:12:30Z"

    func testPlannedEndIsOneHour() throws {
        let date = try XCTUnwrap(VietnamTime.date(fromISO8601: start))
        XCTAssertEqual(OnlineMeetingTime.plannedEnd(start: date).timeIntervalSince(date), 3600)
        XCTAssertEqual(OnlineMeetingTime.bookedMinutes(online: true, chosen: 30), 60)
        XCTAssertEqual(OnlineMeetingTime.bookedMinutes(online: false, chosen: 30), 30)
    }

    func testRangeShowsOnlyTheStartOnline() {
        XCTAssertEqual(OnlineMeetingTime.range(startsAt: start, endsAt: end, online: false), "09:00 – 10:00")
        XCTAssertEqual(OnlineMeetingTime.range(startsAt: start, endsAt: end, online: true), "09:00")
    }

    func testStartAndEndedTitles() throws {
        let date = try XCTUnwrap(VietnamTime.date(fromISO8601: start))
        XCTAssertEqual(OnlineMeetingTime.startTitle(date), "Bắt đầu 09:00")
        XCTAssertNil(OnlineMeetingTime.endedTitle(endedAt: nil))
        XCTAssertNil(OnlineMeetingTime.endedTitle(endedAt: " "))
        XCTAssertEqual(OnlineMeetingTime.endedTitle(endedAt: ended), "Kết thúc 10:12")
    }

    func testDetailRange() {
        XCTAssertEqual(OnlineMeetingTime.detailRange(startsAt: start, endsAt: end, online: false, endedAt: nil), "09:00 – 10:00")
        XCTAssertEqual(OnlineMeetingTime.detailRange(startsAt: start, endsAt: end, online: false, endedAt: ended), "09:00 – 10:00")
        XCTAssertEqual(OnlineMeetingTime.detailRange(startsAt: start, endsAt: end, online: true, endedAt: nil), "09:00")
        XCTAssertEqual(OnlineMeetingTime.detailRange(startsAt: start, endsAt: end, online: true, endedAt: ended), "09:00 – 10:12")
    }

    func testMyMeetingsGrouping() throws {
        let startDate = try XCTUnwrap(VietnamTime.date(fromISO8601: start))
        let planned = try XCTUnwrap(VietnamTime.date(fromISO8601: end))
        let afterPlan = startDate.addingTimeInterval(2 * 3600)
        // A room: over at its end.
        XCTAssertTrue(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: false, endedAt: nil, now: startDate))
        XCTAssertFalse(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: false, endedAt: nil, now: planned))
        // Online: still running after the hidden planned end…
        XCTAssertTrue(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: true, endedAt: nil, now: afterPlan))
        XCTAssertTrue(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: true, endedAt: " ", now: afterPlan))
        // …until ended, or 12 hours after the start.
        XCTAssertFalse(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: true, endedAt: ended, now: afterPlan))
        XCTAssertTrue(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: true, endedAt: nil, now: startDate.addingTimeInterval(12 * 3600 - 1)))
        XCTAssertFalse(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: true, endedAt: nil, now: startDate.addingTimeInterval(12 * 3600)))
        // Not started yet: upcoming.
        XCTAssertTrue(OnlineMeetingTime.isUpcoming(start: startDate, end: planned, online: true, endedAt: nil, now: startDate.addingTimeInterval(-600)))

        XCTAssertEqual(OnlineMeetingTime.groupChangeDate(start: startDate, end: planned, online: false, endedAt: nil), planned)
        XCTAssertEqual(OnlineMeetingTime.groupChangeDate(start: startDate, end: planned, online: true, endedAt: nil), startDate.addingTimeInterval(12 * 3600))
        XCTAssertNil(OnlineMeetingTime.groupChangeDate(start: startDate, end: planned, online: true, endedAt: ended))
    }

    func testUnparsableTimeKeepsItsClockPart() {
        XCTAssertEqual(OnlineMeetingTime.clock("2026-12-01T09:30"), "09:30")
    }
}
