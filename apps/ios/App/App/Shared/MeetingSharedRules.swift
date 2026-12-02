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

// MARK: - Inside an online meeting (contract of 2026-12-02)
//
// Foundation-only rules of the meeting screen (OnlineMeeting.swift), unit
// tested here. Every new server field is optional: an older server simply
// leaves the feature hidden.

extension MeetingInviteRules {
    /// "Mời khách ngoài công ty": the guest link's share text.
    static func guestShareText(url: String) -> String {
        "Mời bạn tham gia cuộc họp trực tuyến của Sukavina (khách ngoài công ty): \(url)"
    }
}

/// A person's role in the meeting: the join response's `role` and the
/// LiveKit participant attribute `role` set by the server.
enum MeetingRole: String, Equatable {
    case host, cohost, member, guest

    /// nil for a missing or unknown value (older server).
    static func parse(_ raw: String?) -> MeetingRole? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return nil }
        return MeetingRole(rawValue: raw)
    }

    /// The small badge next to a name; none for an ordinary member.
    var badge: String? {
        switch self {
        case .host: return "Chủ trì"
        case .cohost: return "Đồng chủ trì"
        case .guest: return "Khách"
        case .member: return nil
        }
    }

    var canModerate: Bool { self == .host || self == .cohost }
}

/// Who may do what to whom (the server checks it again).
enum MeetingModeration {
    /// Mute or remove: moderators (host, co-host), never the host and never
    /// themselves. `targetRole` nil (older server): only the organiser
    /// moderates there, and the organiser is the local person.
    static func canMuteOrRemove(localCanModerate: Bool, targetRole: MeetingRole?, isSelf: Bool) -> Bool {
        localCanModerate && !isSelf && targetRole != .host
    }

    /// Grant or take back co-host: the host only, for employees (members and
    /// co-hosts), never guests. Needs the new server (`rolesSupported`).
    static func canToggleCohost(localRole: MeetingRole?, targetRole: MeetingRole?, isSelf: Bool, rolesSupported: Bool) -> Bool {
        rolesSupported && localRole == .host && !isSelf && (targetRole == .member || targetRole == .cohost)
    }

    /// "Kết thúc cho mọi người" when leaving: moderators on the new server.
    static func canEndForEveryone(localCanModerate: Bool, rolesSupported: Bool) -> Bool {
        localCanModerate && rolesSupported
    }
}

/// A reaction the server relays for an external guest (guests cannot send
/// data themselves): `{emoji, name, identity}` with no sender participant.
enum MeetingRelayedReaction {
    /// The emoji and name to show, or nil (unknown emoji, no name, or our own echo).
    static func parse(_ data: Data, localIdentity: String, allowed: [String]) -> (emoji: String, name: String)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let emoji = object["emoji"] as? String, allowed.contains(emoji),
              let raw = object["name"] as? String else { return nil }
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !name.isEmpty else { return nil }
        if let identity = object["identity"] as? String, !localIdentity.isEmpty, identity == localIdentity { return nil }
        return (emoji, name)
    }
}

/// `sukavina.notice` packets from the server (no sender participant).
enum MeetingNotice {
    static let topic = "sukavina.notice"

    /// The text to show this person, or nil (not for them, or unreadable).
    static func message(_ data: Data, localIdentity: String) -> String? {
        guard !localIdentity.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String,
              let identity = object["identity"] as? String, identity == localIdentity else { return nil }
        switch type {
        case "muted":
            let by = (object["by"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return by.isEmpty ? "Người chủ trì đã tắt micro của bạn" : "\(by) đã tắt micro của bạn"
        case "cohost":
            guard let on = object["on"] as? Bool else { return nil }
            return on ? "Bạn đã được giao quyền đồng chủ trì" : "Bạn đã bị thu hồi quyền đồng chủ trì"
        default:
            return nil
        }
    }
}

/// External guests waiting in the lobby (moderators only).
struct MeetingLobbyGuest: Decodable, Equatable {
    let id: String
    let name: String
    let requestedAt: String?

    init(id: String, name: String, requestedAt: String?) {
        self.id = id
        self.name = name
        self.requestedAt = requestedAt
    }

    private enum CodingKeys: String, CodingKey { case id, name, requestedAt }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        guard !id.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "Empty guest id")
        }
        let raw = ((try? values.decodeIfPresent(String.self, forKey: .name)) ?? nil)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        name = raw.isEmpty ? "Khách" : raw
        requestedAt = (try? values.decodeIfPresent(String.self, forKey: .requestedAt)) ?? nil
    }
}

enum MeetingLobby {
    static let topic = "sukavina.lobby"

    /// `{"waiting": n}`; nil when unreadable.
    static func waiting(_ data: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let number = object["waiting"] as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value.isFinite else { return nil }
        return max(0, Int(value))
    }

    /// GET lobby: the readable guests, oldest request first; bad items skipped.
    static func guests(_ data: Data) -> [MeetingLobbyGuest] {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        let guests: [MeetingLobbyGuest] = items.compactMap { item in
            guard JSONSerialization.isValidJSONObject(item),
                  let itemData = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(MeetingLobbyGuest.self, from: itemData)
        }
        return guests.enumerated().sorted { lhs, rhs in
            let left = lhs.element.requestedAt.flatMap(VietnamTime.date(fromISO8601:))
            let right = rhs.element.requestedAt.flatMap(VietnamTime.date(fromISO8601:))
            if let left, let right, left != right { return left < right }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// The banner: one guest by name, several by count.
    static func bannerText(_ guests: [MeetingLobbyGuest]) -> String? {
        switch guests.count {
        case 0: return nil
        case 1: return "\(guests[0].name) đang chờ vào"
        default: return "\(guests.count) khách đang chờ vào"
        }
    }
}

/// Why the meeting screen was disconnected, from LiveKit's error type
/// (its raw value: 500 duplicateIdentity, 502 participantRemoved,
/// 503 roomDeleted); nil and every other value is a lost connection.
enum MeetingEndReason: Equatable {
    case removed, otherDevice, ended, lost

    static func from(liveKitErrorCode code: Int?) -> MeetingEndReason {
        switch code {
        case 502: return .removed
        case 500: return .otherDevice
        case 503: return .ended
        default: return .lost
        }
    }

    var message: String {
        switch self {
        case .removed: return "Bạn đã được mời ra khỏi cuộc họp."
        case .otherDevice: return "Bạn đã vào cuộc họp trên thiết bị khác."
        case .ended: return "Cuộc họp đã kết thúc."
        case .lost: return "Mất kết nối tới cuộc họp."
        }
    }

    /// "Kết nối lại" (and one automatic try) only for a lost connection.
    var canReconnect: Bool { self == .lost }
}

/// The order of the tiles. Stable: tiles never shuffle while everyone is on
/// screen. Pinned and fixed people (you) stay in front; someone speaking
/// off screen (past the visible slots) swaps with the visible person who has
/// been quiet the longest, at most once per `interval`.
enum MeetingStageOrder {
    static func next(
        previous: [String], present: [String], speaking: Set<String>, lastSpoke: [String: Date],
        front: [String], visible: Int, now: Date, lastPromotion: Date?, interval: TimeInterval = 2
    ) -> (order: [String], promoted: Bool) {
        let presentSet = Set(present)
        var order = previous.filter(presentSet.contains)
        var seen = Set(order)
        for id in present where !seen.contains(id) {
            order.append(id)
            seen.insert(id)
        }
        var fixed: [String] = []
        for id in front where presentSet.contains(id) && !fixed.contains(id) { fixed.append(id) }
        order = fixed + order.filter { !fixed.contains($0) }

        guard visible < order.count, visible > fixed.count else { return (order, false) }
        if let lastPromotion, now.timeIntervalSince(lastPromotion) < interval { return (order, false) }
        let hidden = order.indices.filter { $0 >= visible && speaking.contains(order[$0]) }
        guard let incoming = hidden.max(by: {
            (lastSpoke[order[$0]] ?? .distantPast) < (lastSpoke[order[$1]] ?? .distantPast)
        }) else { return (order, false) }
        let slots = (fixed.count..<visible).filter { !speaking.contains(order[$0]) }
        guard let outgoing = slots.min(by: { lhs, rhs in
            let left = lastSpoke[order[lhs]] ?? .distantPast
            let right = lastSpoke[order[rhs]] ?? .distantPast
            return left == right ? lhs > rhs : left < right
        }) else { return (order, false) }
        order.swapAt(incoming, outgoing)
        return (order, true)
    }
}

/// The camera's capture height: 1080p for one or two people, 720p for more,
/// lower when the phone runs hot. `thermal`: ProcessInfo.ThermalState's raw
/// value (0 nominal, 1 fair, 2 serious, 3 critical).
enum MeetingCameraQuality {
    static func height(people: Int, thermal: Int) -> Int {
        if thermal >= 3 { return 360 }
        if thermal >= 2 { return 540 }
        return people <= 2 ? 1080 : 720
    }
}

/// A chat message as the API stores and LiveKit broadcasts it.
struct MeetingChatMessage: Codable, Equatable {
    let id: String
    let employeeId: String
    let senderName: String
    let text: String
    let createdAt: String
    /// Broadcast of a long message: `text` is a preview; the history has it all.
    var truncated: Bool? = nil

    init(id: String, employeeId: String, senderName: String, text: String, createdAt: String, truncated: Bool? = nil) {
        self.id = id
        self.employeeId = employeeId
        self.senderName = senderName
        self.text = text
        self.createdAt = createdAt
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey { case id, employeeId, senderName, text, createdAt, truncated }

    /// Strict where it matters (`id`, `senderName`, `text` strings and a
    /// parsable `createdAt`), lenient elsewhere (guests have no employee id).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        senderName = try values.decode(String.self, forKey: .senderName)
        text = try values.decode(String.self, forKey: .text)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        guard !id.isEmpty, VietnamTime.date(fromISO8601: createdAt) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .createdAt, in: values, debugDescription: "Invalid chat message")
        }
        employeeId = ((try? values.decodeIfPresent(String.self, forKey: .employeeId)) ?? nil) ?? ""
        truncated = (try? values.decodeIfPresent(Bool.self, forKey: .truncated)) ?? nil
    }

    var date: Date? { VietnamTime.date(fromISO8601: createdAt) }
}

enum MeetingChatPackets {
    /// A live chat packet: accepted only from the server (LiveKit delivers
    /// server data with no sender participant) and only when well formed.
    static func message(_ data: Data, fromParticipant: Bool) -> MeetingChatMessage? {
        guard !fromParticipant else { return nil }
        return try? JSONDecoder().decode(MeetingChatMessage.self, from: data)
    }

    /// The history: the well-formed messages; one bad item never hides the rest.
    static func history(_ data: Data) -> [MeetingChatMessage] {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return items.compactMap { item in
            guard JSONSerialization.isValidJSONObject(item),
                  let itemData = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? JSONDecoder().decode(MeetingChatMessage.self, from: itemData)
        }
    }

    /// Oldest first; equal times by id, so the order never jumps.
    static func sorted(_ messages: [MeetingChatMessage]) -> [MeetingChatMessage] {
        messages.sorted { lhs, rhs in
            let left = lhs.date ?? .distantPast, right = rhs.date ?? .distantPast
            return left == right ? lhs.id < rhs.id : left < right
        }
    }

    /// The one-line preview in the "new message" toast.
    static func preview(_ message: MeetingChatMessage, limit: Int = 80) -> String {
        let text = message.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let short = text.count > limit ? String(text.prefix(limit)) + "…" : text
        return "\(message.senderName): \(short)"
    }
}

/// One stay in the meeting ("Điểm danh"), from the booking's details.
struct MeetingAttendanceEntry: Codable, Equatable {
    let identity: String
    let name: String
    let joinedAt: String
    let leftAt: String?
    let seconds: Int

    init(identity: String, name: String, joinedAt: String, leftAt: String?, seconds: Int) {
        self.identity = identity
        self.name = name
        self.joinedAt = joinedAt
        self.leftAt = leftAt
        self.seconds = seconds
    }

    private enum CodingKeys: String, CodingKey { case identity, name, joinedAt, leftAt, seconds }

    /// Never fails: an odd field becomes a default (the row is then left out
    /// by `MeetingAttendanceText.rows`).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        identity = ((try? values.decodeIfPresent(String.self, forKey: .identity)) ?? nil) ?? ""
        name = ((try? values.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? ""
        joinedAt = ((try? values.decodeIfPresent(String.self, forKey: .joinedAt)) ?? nil) ?? ""
        leftAt = (try? values.decodeIfPresent(String.self, forKey: .leftAt)) ?? nil
        if let whole = try? values.decodeIfPresent(Int.self, forKey: .seconds) {
            seconds = max(0, whole)
        } else if let real = try? values.decodeIfPresent(Double.self, forKey: .seconds), real.isFinite {
            seconds = max(0, Int(real))
        } else {
            seconds = 0
        }
    }
}

enum MeetingAttendanceText {
    struct Row: Equatable {
        let name: String
        let detail: String
    }

    /// The readable stays, by join time: "Nguyễn An" / "09:02 – 09:47 · 45 phút".
    static func rows(_ entries: [MeetingAttendanceEntry]) -> [Row] {
        readable(entries)
            .sorted { $0.0 == $1.0 ? $0.1.name < $1.1.name : $0.0 < $1.0 }
            .map { joined, entry in
                let start = VietnamTime.clock.string(from: joined)
                let end = entry.leftAt.flatMap(VietnamTime.date(fromISO8601:)).map { VietnamTime.clock.string(from: $0) }
                let range = end.map { "\(start) – \($0)" } ?? "\(start) – đang trong phòng"
                return Row(name: entry.name, detail: "\(range) · \(duration(entry.seconds))")
            }
    }

    /// "dưới 1 phút", "45 phút", "1 giờ 05 phút".
    static func duration(_ seconds: Int) -> String {
        let minutes = max(0, seconds) / 60
        if minutes < 1 { return "dưới 1 phút" }
        if minutes < 60 { return "\(minutes) phút" }
        return String(format: "%d giờ %02d phút", minutes / 60, minutes % 60)
    }

    /// The section title: "Điểm danh (3 người)" (distinct people).
    static func title(_ entries: [MeetingAttendanceEntry]) -> String {
        let people = Set(readable(entries).map { $0.1.identity.isEmpty ? $0.1.name : $0.1.identity })
        return people.isEmpty ? "Điểm danh" : "Điểm danh (\(people.count) người)"
    }

    /// Stays with a name and a parsable join time.
    private static func readable(_ entries: [MeetingAttendanceEntry]) -> [(Date, MeetingAttendanceEntry)] {
        entries.compactMap { entry -> (Date, MeetingAttendanceEntry)? in
            guard !entry.name.trimmingCharacters(in: .whitespaces).isEmpty,
                  let joined = VietnamTime.date(fromISO8601: entry.joinedAt) else { return nil }
            return (joined, entry)
        }
    }
}

/// Short notes shown over the meeting (and announced by VoiceOver).
enum MeetingCallText {
    static func joined(_ name: String) -> String { "\(name) đã vào cuộc họp" }
    static func left(_ name: String) -> String { "\(name) đã rời cuộc họp" }
    static let callInterrupted = "Đang có cuộc gọi — micro đã tắt"
    static let callEnded = "Cuộc gọi đã kết thúc. Micro vẫn đang tắt."
    static let micDenied = "Sukavina chưa được phép dùng micro. Mọi người sẽ không nghe thấy bạn."
    static let cameraDenied = "Sukavina chưa được phép dùng camera."
}
