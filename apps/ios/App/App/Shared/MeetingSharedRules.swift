import Foundation

// Non-UI meeting rules shared by the iOS 18+ SwiftUI screens and the iOS 17
// UIKit screens (LegacyMeetingRoomsUIKit.swift). Both UIs stay: iOS 17
// aborts building the SwiftUI meeting views. Only the logic is one copy, so a
// fix applies to both and is unit-tested here (Foundation only).

/// What the booking form searches (`MeetingInvitee` conforms in the app).
protocol MeetingInviteeSearchable {
    var id: String { get }
    var fullName: String { get }
    var employeeCode: String { get }
    var department: String { get }
}

/// The booking form's derived values.
enum MeetingBookingForm {
    /// "Nội bộ · Họp giao ban", or just the type without a title.
    static func title(type: String, text: String) -> String {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return content.isEmpty ? type : "\(type) · \(content)"
    }

    /// The content field's label. Online meetings may leave it empty (the
    /// title is then just the type, `title(type:text:)`); rooms keep it.
    static func contentLabel(online: Bool) -> String {
        online ? "Nội dung cuộc họp (không bắt buộc)" : "Nội dung cuộc họp"
    }

    /// A typed title or chosen invitees would be lost by closing.
    static func hasUnsavedInput(title: String, selectedCount: Int) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedCount > 0
    }

    static func endTime(start: Date, durationMinutes: Int) -> Date {
        start.addingTimeInterval(Double(durationMinutes * 60))
    }

    /// Invitees matching the name/code query within the chosen departments;
    /// nothing until a query or a department is given.
    static func people<Invitee: MeetingInviteeSearchable>(
        _ invitees: [Invitee], query: String, departments: Set<String>
    ) -> [Invitee] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty || !departments.isEmpty else { return [] }
        return invitees.filter {
            (departments.isEmpty || departments.contains($0.department))
                && (query.isEmpty
                    || $0.fullName.localizedCaseInsensitiveContains(query)
                    || $0.employeeCode.localizedCaseInsensitiveContains(query))
        }
    }

    /// Distinct non-empty department names, sorted for Vietnamese readers.
    static func departments<Invitee: MeetingInviteeSearchable>(_ invitees: [Invitee]) -> [String] {
        Array(Set(invitees.map(\.department)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func matchingDepartments(_ departments: [String], query: String) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return departments.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    /// The chosen departments' people not invited yet ("Mời tất cả …").
    static func uninvited<Invitee: MeetingInviteeSearchable>(
        _ invitees: [Invitee], departments: Set<String>, selected: Set<String>
    ) -> [Invitee] {
        guard !departments.isEmpty else { return [] }
        return invitees.filter { departments.contains($0.department) && !selected.contains($0.id) }
    }
}

/// "Mời thêm người" and "Chia sẻ link" for an online meeting: in its details
/// and inside the meeting. The server decides who may invite (`canInvite`:
/// the organiser and invited people until the meeting ends) and gives the
/// link (`shareUrl`); both are missing on older servers, which hides them.
/// Anyone opening the link must still sign in and be invited (the website
/// checks it).
enum MeetingInviteRules {
    static let shareHint = "Chỉ người được mời mới vào được bằng link này."

    static func shareText(url: String) -> String {
        "Mời bạn vào cuộc họp trực tuyến: \(url)"
    }

    /// The link to share: an http(s) address, nil otherwise (hide the button).
    static func shareURL(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false else { return nil }
        return raw
    }

    /// A meeting still open: not cancelled and not ended (`endedAt`).
    static func isOpen(status: String, endedAt: String?) -> Bool {
        guard status != "cancelled" else { return false }
        return endedAt?.trimmingCharacters(in: .whitespaces).isEmpty ?? true
    }

    static func showsInvite(online: Bool, canInvite: Bool?, status: String, endedAt: String?) -> Bool {
        online && canInvite == true && isOpen(status: status, endedAt: endedAt)
    }

    static func showsShare(online: Bool, shareUrl: String?, status: String, endedAt: String?) -> Bool {
        online && shareURL(shareUrl) != nil && isOpen(status: status, endedAt: endedAt)
    }

    /// "Đã mời 2 người."
    static func invitedMessage(count: Int) -> String {
        "Đã mời \(count) người."
    }

    /// The picker's list: everyone not in the meeting yet (`excluding`: the
    /// organiser and the invited), matching the name, code or department;
    /// everyone when the query is empty. Sorted by name for Vietnamese readers.
    static func candidates<Invitee: MeetingInviteeSearchable>(
        _ invitees: [Invitee], excluding: Set<String>, query: String
    ) -> [Invitee] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return invitees
            .filter { !excluding.contains($0.id) }
            .filter {
                query.isEmpty
                    || $0.fullName.localizedCaseInsensitiveContains(query)
                    || $0.employeeCode.localizedCaseInsensitiveContains(query)
                    || $0.department.localizedCaseInsensitiveContains(query)
            }
            .sorted { $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending }
    }
}

/// The booking detail's texts and the organiser's actions.
enum MeetingDetailRules {
    static func roleTitle(isOwner: Bool, isLimitedViewer: Bool) -> String {
        if isLimitedViewer { return "Thông tin giới hạn dành cho Phòng Nhân sự" }
        return isOwner ? "Bạn là người tổ chức" : "Bạn được mời tham dự"
    }

    /// SF Symbol name for the role line.
    static func roleIcon(isOwner: Bool, isLimitedViewer: Bool) -> String {
        isLimitedViewer ? "lock.shield.fill" : isOwner ? "person.badge.key.fill" : "person.2.badge.gearshape.fill"
    }

    static func dateTitle(start: Date?) -> String {
        guard let start else { return "Chưa xác định" }
        return VietnamTime.weekdayLongDate.string(from: start).capitalized
    }

    static func durationTitle(start: Date?, end: Date?) -> String {
        guard let start, let end else { return "—" }
        return DurationClock.title(minutes: max(0, Int(end.timeIntervalSince(start) / 60)))
    }

    /// A confirmed booking's organiser can cancel it before it starts…
    static func canCancel(isOwner: Bool, status: String, start: Date?, now: Date) -> Bool {
        guard isOwner, status == "confirmed", let start else { return false }
        return MeetingBookingTime.phase(start: start, end: nil, now: now) == .upcoming
    }

    /// …and end or extend it once it has started.
    static func showsControls(isOwner: Bool, status: String, start: Date?, now: Date) -> Bool {
        guard isOwner, status == "confirmed", let start else { return false }
        return MeetingBookingTime.phase(start: start, end: nil, now: now) != .upcoming
    }

    /// Why "Gia hạn" is unavailable. `next`: the room's next booking, its
    /// title and its start as shown ("HH:mm"); nil while the schedule loads.
    static func extensionBlockMessage(roomName: String, next: (title: String, startText: String)?) -> String {
        guard let next else { return "Không thể gia hạn vì lịch phòng đang được cập nhật." }
        let title = next.title.isEmpty ? "cuộc họp tiếp theo" : "“\(next.title)”"
        return "Không thể gia hạn vì \(roomName) có \(title) lúc \(next.startText)."
    }

    /// A booking added meanwhile can lower the limit below the chosen value.
    static func extensionToSend(chosen: Int, maximum: Int) -> Int {
        min(chosen, maximum)
    }

    /// "Sắp tới" vs "Đã qua" in My meetings: ended exactly at its end time.
    static func isUpcoming(end: Date?, now: Date) -> Bool {
        !MeetingBookingTime.hasEnded(end: end, now: now)
    }
}

/// Online rooms ("Họp trực tuyến") have no duration: a meeting runs until its
/// organiser ends it. The app still sends an end (start + 60 minutes, which
/// newer servers ignore and older ones require) but never shows a planned
/// end: only the start, and the real end (`endedAt`) once it has ended.
/// Physical rooms keep "09:00 – 10:00".
enum OnlineMeetingTime {
    /// Sent as `endsAt` when booking an online room.
    static let plannedMinutes = 60

    /// The server's cap: an online meeting not ended by then is over.
    static let maxDuration: TimeInterval = 12 * 60 * 60

    /// "Sắp tới" (upcoming or running) vs "Đã qua" in My meetings. A room:
    /// until its end. Online: until `endedAt` is set or 12 hours after the
    /// start, never the hidden planned end. Same rule on Android.
    static func isUpcoming(start: Date?, end: Date?, online: Bool, endedAt: String?, now: Date) -> Bool {
        guard online else { return !MeetingBookingTime.hasEnded(end: end, now: now) }
        if let endedAt, !endedAt.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        guard let start else { return !MeetingBookingTime.hasEnded(end: end, now: now) }
        return now < start.addingTimeInterval(maxDuration)
    }

    /// When `isUpcoming` can next change by itself (for redrawing): the end
    /// for a room, start + 12 h for an online meeting still running.
    static func groupChangeDate(start: Date?, end: Date?, online: Bool, endedAt: String?) -> Date? {
        guard online else { return end }
        if let endedAt, !endedAt.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        return start.map { $0.addingTimeInterval(maxDuration) } ?? end
    }

    static func plannedEnd(start: Date) -> Date {
        start.addingTimeInterval(Double(plannedMinutes * 60))
    }

    /// The minutes to book: the chosen duration for a room, the plan online.
    static func bookedMinutes(online: Bool, chosen: Int) -> Int {
        online ? plannedMinutes : chosen
    }

    /// "HH:mm" in Vietnam time; an unparsable value keeps its "HH:mm" part.
    static func clock(_ iso: String) -> String {
        guard let date = VietnamTime.date(fromISO8601: iso) else {
            return String(iso.split(separator: "T").last?.prefix(5) ?? "")
        }
        return VietnamTime.clock.string(from: date)
    }

    /// Lists, timeline and cards: "09:00 – 10:00" for a room, "09:00" online.
    static func range(startsAt: String, endsAt: String, online: Bool) -> String {
        online ? clock(startsAt) : "\(clock(startsAt)) – \(clock(endsAt))"
    }

    /// "Bắt đầu 09:00".
    static func startTitle(_ start: Date) -> String {
        "Bắt đầu \(VietnamTime.clock.string(from: start))"
    }

    /// "Kết thúc 10:12" once ended; nil while it runs (no end to show).
    static func endedTitle(endedAt: String?) -> String? {
        guard let endedAt, !endedAt.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return "Kết thúc \(clock(endedAt))"
    }

    /// Booking details: "09:00 – 10:00" for a room; online the start, and
    /// "09:00 – 10:12" with the real end once ended.
    static func detailRange(startsAt: String, endsAt: String, online: Bool, endedAt: String?) -> String {
        guard online else { return "\(clock(startsAt)) – \(clock(endsAt))" }
        guard let endedAt, !endedAt.trimmingCharacters(in: .whitespaces).isEmpty else { return clock(startsAt) }
        return "\(clock(startsAt)) – \(clock(endedAt))"
    }
}
