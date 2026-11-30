import Foundation

// "Biên bản cuộc họp": automatic minutes of an online meeting (the meeting is
// audio-recorded, the server transcribes and summarises it). Decoding and
// texts only, so they are unit-tested; the screens are MeetingMinutesViews.

/// GET me/meeting-bookings/{id}/minutes. Every field may be missing on an
/// older or partial response.
struct MeetingMinutes: Decodable, Equatable {
    struct Line: Decodable, Equatable {
        let name: String
        /// Seconds from the start of the recording.
        let start: Double
        let text: String

        init(name: String, start: Double, text: String) {
            self.name = name
            self.start = start
            self.text = text
        }

        private enum CodingKeys: String, CodingKey { case name, start, text }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? ""
            start = (try? values.decodeIfPresent(Double.self, forKey: .start)) ?? 0
            text = (try? values.decodeIfPresent(String.self, forKey: .text)) ?? ""
        }
    }

    let status: MeetingMinutesStatus
    let summary: String?
    let transcript: [Line]
    let startedAt: String?
    let durationSec: Int?
    let audioUrl: String?
    /// The summary as a Word file (signed https link, valid a few hours).
    let documentUrl: String?

    init(status: MeetingMinutesStatus, summary: String? = nil, transcript: [Line] = [],
         startedAt: String? = nil, durationSec: Int? = nil, audioUrl: String? = nil, documentUrl: String? = nil) {
        self.status = status
        self.summary = summary
        self.transcript = transcript
        self.startedAt = startedAt
        self.durationSec = durationSec
        self.audioUrl = audioUrl
        self.documentUrl = documentUrl
    }

    private enum CodingKeys: String, CodingKey {
        case status, summary, transcript, startedAt, durationSec, audioUrl, documentUrl
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        status = MeetingMinutesStatus(raw: try? values.decodeIfPresent(String.self, forKey: .status))
        summary = try? values.decodeIfPresent(String.self, forKey: .summary)
        transcript = (try? values.decodeIfPresent([Line].self, forKey: .transcript)) ?? []
        startedAt = try? values.decodeIfPresent(String.self, forKey: .startedAt)
        if let whole = try? values.decodeIfPresent(Int.self, forKey: .durationSec) {
            durationSec = whole
        } else if let seconds = try? values.decodeIfPresent(Double.self, forKey: .durationSec), seconds.isFinite {
            durationSec = Int(seconds.rounded())
        } else {
            durationSec = nil
        }
        audioUrl = try? values.decodeIfPresent(String.self, forKey: .audioUrl)
        documentUrl = try? values.decodeIfPresent(String.self, forKey: .documentUrl)
    }

    /// The recording to play: an absolute https address only.
    var audioURL: URL? { Self.httpsURL(audioUrl) }

    /// The Word file to download: an absolute https address only.
    var documentURL: URL? { Self.httpsURL(documentUrl) }

    static func httpsURL(_ value: String?) -> URL? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: value), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// The summary without surrounding blank space; nil when empty.
    var summaryText: String? {
        let text = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}

enum MeetingMinutesStatus: String, Equatable {
    case recording, processing, ready, failed
    /// "none": no recording for this meeting.
    case empty = "none"

    /// Unknown or missing values count as `.empty` (nothing to show).
    init(raw: String?) {
        self = raw.flatMap { MeetingMinutesStatus(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? .empty
    }
}

enum MeetingMinutesText {
    static let title = "Biên bản cuộc họp"
    static let transcriptTitle = "Toàn bộ lời thoại"
    static let downloadTitle = "Tải biên bản (Word)"
    static let downloadFailed = "Không tải được biên bản."
    /// Under a ready summary.
    static let machineNote = "Tóm tắt do máy tự tạo từ lời nói trong cuộc họp, có thể chưa chính xác. Hãy kiểm tra lại trước khi sử dụng."
    static let fallbackFileName = "Bien-ban-hop.docx"

    /// The downloaded file's name: the server's (Content-Disposition), without
    /// any folder part, else `fallbackFileName`. A name without an extension
    /// gets ".docx".
    static func fileName(suggested: String?) -> String {
        let raw = suggested?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let cleaned = String(last.filter { $0 != ":" && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) })
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard !cleaned.isEmpty, cleaned.lowercased() != "unknown" else { return fallbackFileName }
        return (cleaned as NSString).pathExtension.isEmpty ? cleaned + ".docx" : cleaned
    }

    /// Booking details show the minutes section only for an online room with
    /// a minutes status from the server (older servers send none).
    static func showsSection(isOnlineRoom: Bool, minutesStatus: String?) -> Bool {
        guard isOnlineRoom, let minutesStatus else { return false }
        return !minutesStatus.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// What the section says instead of the minutes; nil when they are ready.
    static func message(for status: MeetingMinutesStatus) -> String? {
        switch status {
        case .recording: return "Đang ghi âm cuộc họp. Bản tóm tắt sẽ có sau khi họp xong."
        case .processing: return "Đang tạo bản tóm tắt… (sau khi họp xong)"
        case .failed: return "Không tạo được bản tóm tắt."
        case .empty: return "Chưa có biên bản cho cuộc họp này."
        case .ready: return nil
        }
    }

    /// "05:07", or "1:02:03" from an hour on. Invalid or negative is "00:00".
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// "[05:07] Nguyễn An: Nội dung".
    static func line(_ line: MeetingMinutes.Line) -> String {
        let name = line.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "[\(clock(line.start))] \(text)" : "[\(clock(line.start))] \(name): \(text)"
    }

    /// "01:12 / 45:00" under the play button.
    static func progress(elapsed: Double, total: Double?) -> String {
        guard let total, total.isFinite, total > 0 else { return clock(elapsed) }
        return "\(clock(min(elapsed, total))) / \(clock(total))"
    }
}

/// "Ngồi cùng phòng": two devices in one room echo, so one can mute its
/// microphone and speaker. The join response names people on the same network.
enum MeetingSameRoomText {
    static let menuTitle = "Ngồi cùng phòng"
    static let bannerNote = "Ngồi cùng phòng: micro và loa đang tắt"
    static let nearbyTitle = "Có người đang họp gần bạn?"
    static let micAlertTitle = "Đang bật Ngồi cùng phòng"
    static let micAlertMessage = "Micro và loa trên máy này đang tắt để tránh tiếng vang. Tắt chế độ này để nói?"

    /// Distinct, non-empty names in the server's order.
    static func names(_ nearby: [String]) -> [String] {
        var seen = Set<String>()
        return nearby
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// nil when nobody nearby (no question to ask).
    static func nearbyMessage(_ nearby: [String]) -> String? {
        let names = names(nearby)
        guard !names.isEmpty else { return nil }
        return "\(names.joined(separator: ", ")) đang tham gia từ cùng mạng với bạn. Nếu ngồi cùng phòng, hãy bật “Ngồi cùng phòng” (tắt micro và loa trên máy này) để tránh tiếng vang."
    }
}
