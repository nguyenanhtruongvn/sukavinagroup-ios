import XCTest
@testable import SukavinaShared

/// The meeting screen's rules (contract of 2026-12-02): roles, moderation,
/// server packets, disconnect reasons, tile order, chat and attendance.
final class MeetingCallRulesTests: XCTestCase {
    private func data(_ json: String) -> Data { Data(json.utf8) }

    func testRolesAndBadges() {
        XCTAssertEqual(MeetingRole.parse("host"), .host)
        XCTAssertEqual(MeetingRole.parse(" CoHost "), .cohost)
        XCTAssertNil(MeetingRole.parse(nil))
        XCTAssertNil(MeetingRole.parse(""))
        XCTAssertNil(MeetingRole.parse("admin"))
        XCTAssertEqual(MeetingRole.host.badge, "Chủ trì")
        XCTAssertEqual(MeetingRole.cohost.badge, "Đồng chủ trì")
        XCTAssertEqual(MeetingRole.guest.badge, "Khách")
        XCTAssertNil(MeetingRole.member.badge)
        XCTAssertTrue(MeetingRole.cohost.canModerate)
        XCTAssertFalse(MeetingRole.guest.canModerate)
    }

    func testModerationNeverTargetsTheHostOrYourself() {
        XCTAssertTrue(MeetingModeration.canMuteOrRemove(localCanModerate: true, targetRole: .member, isSelf: false))
        XCTAssertTrue(MeetingModeration.canMuteOrRemove(localCanModerate: true, targetRole: .guest, isSelf: false))
        XCTAssertTrue(MeetingModeration.canMuteOrRemove(localCanModerate: true, targetRole: nil, isSelf: false))
        XCTAssertFalse(MeetingModeration.canMuteOrRemove(localCanModerate: true, targetRole: .host, isSelf: false))
        XCTAssertFalse(MeetingModeration.canMuteOrRemove(localCanModerate: true, targetRole: .member, isSelf: true))
        XCTAssertFalse(MeetingModeration.canMuteOrRemove(localCanModerate: false, targetRole: .member, isSelf: false))
    }

    func testOnlyTheHostTogglesCohostForEmployees() {
        XCTAssertTrue(MeetingModeration.canToggleCohost(localRole: .host, targetRole: .member, isSelf: false, rolesSupported: true))
        XCTAssertTrue(MeetingModeration.canToggleCohost(localRole: .host, targetRole: .cohost, isSelf: false, rolesSupported: true))
        XCTAssertFalse(MeetingModeration.canToggleCohost(localRole: .host, targetRole: .guest, isSelf: false, rolesSupported: true))
        XCTAssertFalse(MeetingModeration.canToggleCohost(localRole: .cohost, targetRole: .member, isSelf: false, rolesSupported: true))
        XCTAssertFalse(MeetingModeration.canToggleCohost(localRole: .host, targetRole: .member, isSelf: false, rolesSupported: false))
        XCTAssertFalse(MeetingModeration.canToggleCohost(localRole: .host, targetRole: nil, isSelf: false, rolesSupported: true))
        XCTAssertTrue(MeetingModeration.canEndForEveryone(localCanModerate: true, rolesSupported: true))
        XCTAssertFalse(MeetingModeration.canEndForEveryone(localCanModerate: true, rolesSupported: false))
    }

    func testNoticesOnlyForTheTarget() {
        let muted = data(#"{"type":"muted","identity":"e1","by":"Nguyễn An"}"#)
        XCTAssertEqual(MeetingNotice.message(muted, localIdentity: "e1"), "Nguyễn An đã tắt micro của bạn")
        XCTAssertNil(MeetingNotice.message(muted, localIdentity: "e2"))
        XCTAssertEqual(MeetingNotice.message(data(#"{"type":"cohost","identity":"e1","on":true}"#), localIdentity: "e1"),
                       "Bạn đã được giao quyền đồng chủ trì")
        XCTAssertEqual(MeetingNotice.message(data(#"{"type":"cohost","identity":"e1","on":false}"#), localIdentity: "e1"),
                       "Bạn đã bị thu hồi quyền đồng chủ trì")
        XCTAssertNil(MeetingNotice.message(data(#"{"type":"cohost","identity":"e1"}"#), localIdentity: "e1"))
        XCTAssertNil(MeetingNotice.message(data(#"{"type":"other","identity":"e1"}"#), localIdentity: "e1"))
        XCTAssertNil(MeetingNotice.message(data("not json"), localIdentity: "e1"))
        XCTAssertNil(MeetingNotice.message(muted, localIdentity: ""))
    }

    func testLobbyPacketsAndGuests() {
        XCTAssertEqual(MeetingLobby.waiting(data(#"{"waiting":2}"#)), 2)
        XCTAssertEqual(MeetingLobby.waiting(data(#"{"waiting":-1}"#)), 0)
        XCTAssertNil(MeetingLobby.waiting(data(#"{"waiting":"2"}"#)))
        XCTAssertNil(MeetingLobby.waiting(data("[]")))
        let guests = MeetingLobby.guests(data("""
            [{"id":"b","name":"Khách B","requestedAt":"2026-12-02T02:05:00.000Z"},
             {"id":"a","name":" ","requestedAt":"2026-12-02T02:01:00Z"},
             {"name":"no id"}, 42, {"id":"c","name":"Khách C"}]
            """))
        XCTAssertEqual(guests.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(guests.first?.name, "Khách")
        XCTAssertTrue(MeetingLobby.guests(data("{}")).isEmpty)
        XCTAssertNil(MeetingLobby.bannerText([]))
        XCTAssertEqual(MeetingLobby.bannerText([guests[1]]), "Khách B đang chờ vào")
        XCTAssertEqual(MeetingLobby.bannerText(guests), "3 khách đang chờ vào")
    }

    func testDisconnectReasons() {
        XCTAssertEqual(MeetingEndReason.from(liveKitErrorCode: 502), .removed)
        XCTAssertEqual(MeetingEndReason.from(liveKitErrorCode: 500), .otherDevice)
        XCTAssertEqual(MeetingEndReason.from(liveKitErrorCode: 503), .ended)
        XCTAssertEqual(MeetingEndReason.from(liveKitErrorCode: nil), .lost)
        XCTAssertEqual(MeetingEndReason.from(liveKitErrorCode: 601), .lost)
        XCTAssertEqual(MeetingEndReason.removed.message, "Bạn đã được mời ra khỏi cuộc họp.")
        XCTAssertEqual(MeetingEndReason.otherDevice.message, "Bạn đã vào cuộc họp trên thiết bị khác.")
        XCTAssertEqual(MeetingEndReason.ended.message, "Cuộc họp đã kết thúc.")
        XCTAssertTrue(MeetingEndReason.lost.canReconnect)
        XCTAssertFalse(MeetingEndReason.removed.canReconnect)
        XCTAssertFalse(MeetingEndReason.ended.canReconnect)
    }

    func testStageOrderIsStableWhileEveryoneIsVisible() {
        let now = Date()
        let result = MeetingStageOrder.next(
            previous: ["local", "b", "a"], present: ["local", "a", "b", "c"], speaking: ["c"], lastSpoke: ["c": now],
            front: ["local"], visible: 9, now: now, lastPromotion: nil
        )
        XCTAssertEqual(result.order, ["local", "b", "a", "c"])
        XCTAssertFalse(result.promoted)
    }

    func testStageOrderPromotesAHiddenSpeakerOverTheQuietest() {
        let now = Date()
        let lastSpoke = ["a": now.addingTimeInterval(-5), "b": now.addingTimeInterval(-60), "d": now]
        let result = MeetingStageOrder.next(
            previous: ["local", "a", "b", "c", "d"], present: ["local", "a", "b", "c", "d"], speaking: ["d"],
            lastSpoke: lastSpoke, front: ["local"], visible: 4, now: now, lastPromotion: nil
        )
        // c never spoke: the quietest visible tile gives its place to d.
        XCTAssertEqual(result.order, ["local", "a", "b", "d", "c"])
        XCTAssertTrue(result.promoted)
        // Hysteresis: not again within the interval.
        let again = MeetingStageOrder.next(
            previous: result.order, present: result.order, speaking: ["c"], lastSpoke: lastSpoke.merging(["c": now]) { $1 },
            front: ["local"], visible: 4, now: now.addingTimeInterval(1), lastPromotion: now
        )
        XCTAssertEqual(again.order, result.order)
        XCTAssertFalse(again.promoted)
    }

    func testStageOrderKeepsPinnedAndYouInFront() {
        let result = MeetingStageOrder.next(
            previous: ["local", "a", "b"], present: ["local", "a", "b"], speaking: [], lastSpoke: [:],
            front: ["b", "local"], visible: 9, now: Date(), lastPromotion: nil
        )
        XCTAssertEqual(result.order, ["b", "local", "a"])
        let gone = MeetingStageOrder.next(
            previous: ["b", "local", "a"], present: ["local", "a"], speaking: [], lastSpoke: [:],
            front: ["b", "local"], visible: 9, now: Date(), lastPromotion: nil
        )
        XCTAssertEqual(gone.order, ["local", "a"])
    }

    func testCameraQuality() {
        XCTAssertEqual(MeetingCameraQuality.height(people: 1, thermal: 0), 1080)
        XCTAssertEqual(MeetingCameraQuality.height(people: 2, thermal: 1), 1080)
        XCTAssertEqual(MeetingCameraQuality.height(people: 3, thermal: 0), 720)
        XCTAssertEqual(MeetingCameraQuality.height(people: 2, thermal: 2), 540)
        XCTAssertEqual(MeetingCameraQuality.height(people: 8, thermal: 3), 360)
    }

    func testChatPacketsOnlyFromTheServerAndWellFormed() {
        let good = data(#"{"id":"m1","employeeId":"e1","senderName":"An","text":"Chào","createdAt":"2026-12-02T02:00:00Z"}"#)
        XCTAssertEqual(MeetingChatPackets.message(good, fromParticipant: false)?.id, "m1")
        // Security rule: a participant cannot inject chat.
        XCTAssertNil(MeetingChatPackets.message(good, fromParticipant: true))
        XCTAssertNil(MeetingChatPackets.message(data(#"{"id":"m1","senderName":"An","text":5,"createdAt":"2026-12-02T02:00:00Z"}"#), fromParticipant: false))
        XCTAssertNil(MeetingChatPackets.message(data(#"{"id":"m1","senderName":"An","text":"x","createdAt":"hôm qua"}"#), fromParticipant: false))
        XCTAssertNil(MeetingChatPackets.message(data("garbage"), fromParticipant: false))
        // A guest's message has no employee id; fractional seconds parse too.
        let guest = MeetingChatPackets.message(
            data(#"{"id":"m2","employeeId":null,"senderName":"Hải (Khách)","text":"Hi","createdAt":"2026-12-02T02:00:00.123Z","truncated":true}"#),
            fromParticipant: false
        )
        XCTAssertEqual(guest?.employeeId, "")
        XCTAssertEqual(guest?.truncated, true)
    }

    func testChatHistorySkipsBadItemsAndSorts() {
        let history = MeetingChatPackets.history(data("""
            [{"id":"b","employeeId":"e","senderName":"A","text":"2","createdAt":"2026-12-02T02:00:01.500Z"},
             {"id":"x","senderName":"A","text":"bad","createdAt":""},
             {"id":"a","employeeId":"e","senderName":"A","text":"1","createdAt":"2026-12-02T02:00:01Z"}]
            """))
        XCTAssertEqual(MeetingChatPackets.sorted(history).map(\.id), ["a", "b"])
        XCTAssertTrue(MeetingChatPackets.history(data(#"{"message":"x"}"#)).isEmpty)
        let long = MeetingChatMessage(id: "1", employeeId: "", senderName: "An", text: String(repeating: "a", count: 100) + "\nb", createdAt: "")
        XCTAssertEqual(MeetingChatPackets.preview(long, limit: 10), "An: aaaaaaaaaa…")
    }

    func testAttendanceRows() throws {
        let entries = try JSONDecoder().decode([MeetingAttendanceEntry].self, from: data("""
            [{"identity":"e2","name":"Trần Bình","joinedAt":"2026-12-02T02:10:00Z","leftAt":null,"seconds":30},
             {"identity":"e1","name":"Nguyễn An","joinedAt":"2026-12-02T02:00:00.000Z","leftAt":"2026-12-02T03:05:00Z","seconds":3900},
             {"identity":"e3","name":"","joinedAt":"2026-12-02T02:00:00Z","seconds":"x"},
             {"identity":"e1","name":"Nguyễn An","joinedAt":"2026-12-02T03:10:00Z","leftAt":"2026-12-02T03:55:00Z","seconds":2700.4}]
            """))
        let rows = MeetingAttendanceText.rows(entries)
        XCTAssertEqual(rows.map(\.name), ["Nguyễn An", "Trần Bình", "Nguyễn An"])
        XCTAssertEqual(rows[0].detail, "09:00 – 10:05 · 1 giờ 05 phút")
        XCTAssertEqual(rows[1].detail, "09:10 – đang trong phòng · dưới 1 phút")
        XCTAssertEqual(rows[2].detail, "10:10 – 10:55 · 45 phút")
        XCTAssertEqual(MeetingAttendanceText.title(entries), "Điểm danh (2 người)")
        XCTAssertEqual(MeetingAttendanceText.title([]), "Điểm danh")
    }

    func testRelayedGuestReaction() {
        let allowed = ["👍", "🎉"]
        let parsed = MeetingRelayedReaction.parse(data(#"{"emoji":"👍","name":" Lan ","identity":"guest-1"}"#), localIdentity: "emp-1", allowed: allowed)
        XCTAssertEqual(parsed?.emoji, "👍")
        XCTAssertEqual(parsed?.name, "Lan")
        // Our own echo, an unknown emoji, no name, or a bad packet: nothing.
        XCTAssertNil(MeetingRelayedReaction.parse(data(#"{"emoji":"👍","name":"Lan","identity":"guest-1"}"#), localIdentity: "guest-1", allowed: allowed))
        XCTAssertNil(MeetingRelayedReaction.parse(data(#"{"emoji":"<b>","name":"Lan"}"#), localIdentity: "emp-1", allowed: allowed))
        XCTAssertNil(MeetingRelayedReaction.parse(data(#"{"emoji":"👍","name":"  "}"#), localIdentity: "emp-1", allowed: allowed))
        XCTAssertNil(MeetingRelayedReaction.parse(data("nope"), localIdentity: "emp-1", allowed: allowed))
    }

    func testGuestShareText() {
        XCTAssertTrue(MeetingInviteRules.guestShareText(url: "https://sukavinagroup.net/khach/t").hasSuffix("https://sukavinagroup.net/khach/t"))
    }
}
