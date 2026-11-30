import XCTest
@testable import SukavinaShared

final class MeetingMinutesTests: XCTestCase {
    private func decode(_ json: String) throws -> MeetingMinutes {
        try JSONDecoder().decode(MeetingMinutes.self, from: Data(json.utf8))
    }

    func testDecodesReadyMinutes() throws {
        let minutes = try decode("""
        {"status":"ready","summary":"  Chốt kế hoạch quý.  ","transcript":[
          {"name":"Nguyễn An","start":0,"text":"Chào mọi người"},
          {"name":"Trần Bình","start":65.7,"text":"Tôi đồng ý"}],
         "startedAt":"2026-11-30T02:00:00.000Z","durationSec":2700,
         "audioUrl":"https://sukavinagroup.net/media/minutes/a.m4a"}
        """)
        XCTAssertEqual(minutes.status, .ready)
        XCTAssertEqual(minutes.summaryText, "Chốt kế hoạch quý.")
        XCTAssertEqual(minutes.transcript.count, 2)
        XCTAssertEqual(minutes.transcript[1].start, 65.7, accuracy: 0.001)
        XCTAssertEqual(minutes.durationSec, 2700)
        XCTAssertEqual(minutes.audioURL?.host, "sukavinagroup.net")
        XCTAssertEqual(MeetingMinutesText.line(minutes.transcript[1]), "[01:05] Trần Bình: Tôi đồng ý")
    }

    func testMissingAndOddFieldsKeepDefaults() throws {
        let empty = try decode("{}")
        XCTAssertEqual(empty.status, .empty)
        XCTAssertNil(empty.summaryText)
        XCTAssertEqual(empty.transcript, [])
        XCTAssertNil(empty.durationSec)
        XCTAssertNil(empty.audioURL)

        let odd = try decode("""
        {"status":"PROCESSING","summary":null,"transcript":null,"durationSec":12.6,"audioUrl":"http://x.test/a.m4a"}
        """)
        XCTAssertEqual(odd.status, .processing)
        XCTAssertEqual(odd.transcript, [])
        XCTAssertEqual(odd.durationSec, 13)
        XCTAssertNil(odd.audioURL, "only https is played")

        let unknown = try decode(#"{"status":"archived","transcript":[{"text":"x"}]}"#)
        XCTAssertEqual(unknown.status, .empty)
        XCTAssertEqual(unknown.transcript, [MeetingMinutes.Line(name: "", start: 0, text: "x")])
        XCTAssertEqual(MeetingMinutesText.line(unknown.transcript[0]), "[00:00] x")
    }

    func testDocumentURL() throws {
        let ready = try decode("""
        {"status":"ready","summary":"Tóm tắt","transcript":[],"audioUrl":null,
         "documentUrl":"https://sukavinagroup.net/api/minutes/a.docx?sig=abc"}
        """)
        XCTAssertEqual(ready.documentURL?.absoluteString, "https://sukavinagroup.net/api/minutes/a.docx?sig=abc")
        XCTAssertEqual(ready.transcript, [])
        XCTAssertNil(ready.audioURL)

        XCTAssertNil(try decode(#"{"status":"ready"}"#).documentURL, "older servers send none")
        XCTAssertNil(try decode(#"{"status":"ready","documentUrl":null}"#).documentURL)
        XCTAssertNil(try decode(#"{"status":"ready","documentUrl":42}"#).documentURL)
        XCTAssertNil(try decode(#"{"status":"ready","documentUrl":"http://x.test/a.docx"}"#).documentURL, "only https")
        XCTAssertNil(try decode(#"{"status":"ready","documentUrl":"/minutes/a.docx"}"#).documentURL, "absolute only")
    }

    func testDownloadedFileName() {
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: "Bien-ban-Hop-giao-ban.docx"), "Bien-ban-Hop-giao-ban.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: "Biên bản họp.docx"), "Biên bản họp.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: "../../etc/x.docx"), "x.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: "Bien-ban"), "Bien-ban.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: nil), "Bien-ban-hop.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: "  "), "Bien-ban-hop.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: "Unknown"), "Bien-ban-hop.docx")
        XCTAssertEqual(MeetingMinutesText.fileName(suggested: ".."), "Bien-ban-hop.docx")
    }

    func testStatusMessages() {
        XCTAssertEqual(MeetingMinutesText.message(for: .recording), "Đang ghi âm cuộc họp. Bản tóm tắt sẽ có sau khi họp xong.")
        XCTAssertEqual(MeetingMinutesText.message(for: .processing), "Đang tạo bản tóm tắt… (sau khi họp xong)")
        XCTAssertEqual(MeetingMinutesText.message(for: .failed), "Không tạo được bản tóm tắt.")
        XCTAssertNil(MeetingMinutesText.message(for: .ready))
        XCTAssertNotNil(MeetingMinutesText.message(for: .empty))
    }

    func testSectionOnlyForOnlineRoomsWithAStatus() {
        XCTAssertTrue(MeetingMinutesText.showsSection(isOnlineRoom: true, minutesStatus: "processing"))
        XCTAssertFalse(MeetingMinutesText.showsSection(isOnlineRoom: true, minutesStatus: nil))
        XCTAssertFalse(MeetingMinutesText.showsSection(isOnlineRoom: true, minutesStatus: " "))
        XCTAssertFalse(MeetingMinutesText.showsSection(isOnlineRoom: false, minutesStatus: "ready"))
    }

    func testClockAndProgress() {
        XCTAssertEqual(MeetingMinutesText.clock(0), "00:00")
        XCTAssertEqual(MeetingMinutesText.clock(-4), "00:00")
        XCTAssertEqual(MeetingMinutesText.clock(.nan), "00:00")
        XCTAssertEqual(MeetingMinutesText.clock(.infinity), "00:00")
        XCTAssertEqual(MeetingMinutesText.clock(59.9), "00:59")
        XCTAssertEqual(MeetingMinutesText.clock(307), "05:07")
        XCTAssertEqual(MeetingMinutesText.clock(3599), "59:59")
        XCTAssertEqual(MeetingMinutesText.clock(3723), "1:02:03")
        XCTAssertEqual(MeetingMinutesText.progress(elapsed: 72, total: 2700), "01:12 / 45:00")
        XCTAssertEqual(MeetingMinutesText.progress(elapsed: 3000, total: 2700), "45:00 / 45:00")
        XCTAssertEqual(MeetingMinutesText.progress(elapsed: 72, total: nil), "01:12")
        XCTAssertEqual(MeetingMinutesText.progress(elapsed: 72, total: .nan), "01:12")
    }

    func testNearbyMessage() {
        XCTAssertNil(MeetingSameRoomText.nearbyMessage([]))
        XCTAssertNil(MeetingSameRoomText.nearbyMessage([" ", ""]))
        XCTAssertEqual(MeetingSameRoomText.names(["Lê Chi", " Lê Chi ", "Phạm Dung"]), ["Lê Chi", "Phạm Dung"])
        XCTAssertEqual(
            MeetingSameRoomText.nearbyMessage(["Lê Chi", "Phạm Dung"]),
            "Lê Chi, Phạm Dung đang tham gia từ cùng mạng với bạn. Nếu ngồi cùng phòng, hãy bật “Ngồi cùng phòng” (tắt micro và loa trên máy này) để tránh tiếng vang."
        )
    }
}
