import Foundation

// Non-UI rules of the request composer, shared by the iOS 18+ SwiftUI
// `RequestComposer` and the iOS 17 UIKit `LegacyRequestComposerController`.
// Both UIs stay (iOS 17 crashed building the SwiftUI composer); the rules are
// one copy here, unit-tested, so the two can no longer drift apart. They had:
// different validation order and rules, overtime durations (47 min became 30
// on iOS 17, 45 on iOS 18) and business fields sent with every request kind.

/// The request kinds as the form rules see them (`EmployeeRequestKind` in the
/// app maps to this; same raw values as the API).
enum RequestFormKind: String, CaseIterable {
    case leave, late, early, overtime, business, attendance, gate, sunday, night

    /// Đi trễ, Về sớm and Làm thêm giờ are entered as a duration.
    var usesDuration: Bool { self == .late || self == .early || self == .overtime }

    /// The kind shown in the app for a request as the API returns it. The
    /// API stores Làm chủ nhật and Làm ca đêm as "overtime" with
    /// `sundayWork` / `nightWork` (so released apps still decode the list);
    /// both flags are optional: older servers and caches have neither.
    static func shownRawValue(storedKind: String, sundayWork: Bool?, nightWork: Bool?) -> String {
        guard storedKind == RequestFormKind.overtime.rawValue else { return storedKind }
        if sundayWork == true { return RequestFormKind.sunday.rawValue }
        if nightWork == true { return RequestFormKind.night.rawValue }
        return storedKind
    }
}

/// "Loại đơn": the composer shows the chosen kind on one card; a tap opens
/// a sheet with every kind in three groups of three (as Android's
/// `RequestKindSelector` and the website on wide screens).
extension RequestFormKind {
    /// One line under the chosen kind's title, so the right one is easy to pick.
    var pickerDescription: String {
        switch self {
        case .leave: return "Nghỉ phép, nghỉ việc riêng theo ngày hoặc giờ"
        case .business: return "Đi công tác, ghi nơi đến và phương tiện"
        case .late: return "Vào ca muộn hơn giờ quy định"
        case .early: return "Về trước giờ kết thúc ca"
        case .overtime: return "Làm thêm trước hoặc sau giờ làm"
        case .sunday: return "Đi làm vào ngày Chủ nhật"
        case .night: return "Ca đêm từ 19:30 đến 07:30 hôm sau"
        case .gate: return "Ra ngoài cổng công ty trong giờ làm"
        case .attendance: return "Bổ sung giờ vào, giờ ra còn thiếu"
        }
    }

    /// The sheet's groups: away from work, the hours of the shift, extra work.
    static let pickerGroups: [RequestKindGroup<RequestFormKind>] = [
        RequestKindGroup(title: "Vắng mặt", kinds: [.leave, .business, .gate]),
        RequestKindGroup(title: "Giờ công", kinds: [.late, .early, .attendance]),
        RequestKindGroup(title: "Làm thêm", kinds: [.overtime, .sunday, .night]),
    ]

    /// `pickerGroups` limited to the kinds the form offers, in the groups'
    /// order; empty groups are dropped and an offered kind in no group gets a
    /// last "Khác" group, so every kind stays reachable.
    static func offeredPickerGroups(_ offered: [RequestFormKind]) -> [RequestKindGroup<RequestFormKind>] {
        var groups = pickerGroups.compactMap { group -> RequestKindGroup<RequestFormKind>? in
            let kinds = group.kinds.filter { offered.contains($0) }
            return kinds.isEmpty ? nil : RequestKindGroup(title: group.title, kinds: kinds)
        }
        let grouped = Set(groups.flatMap { $0.kinds })
        var others: [RequestFormKind] = []
        for kind in offered where !grouped.contains(kind) && !others.contains(kind) { others.append(kind) }
        if !others.isEmpty { groups.append(RequestKindGroup(title: "Khác", kinds: others)) }
        return groups
    }
}

/// A titled group of kinds in the "Loại đơn" sheet.
struct RequestKindGroup<Kind: Hashable>: Identifiable {
    let title: String
    let kinds: [Kind]
    var id: String { title }
}

/// Someone a manager can create the request for (`ManagedRequestEmployee`).
protocol RequestRecipient {
    var id: String { get }
    var fullName: String { get }
    var isSelf: Bool { get }
    var employeeCode: String { get }
    /// "Chức danh" from the employee record (servers from 2026-11-23).
    var jobTitle: String? { get }
    /// Who heads this person's team below the manager (the server's
    /// management chain); nil from servers before 2026-11-23.
    var teamLeadId: String? { get }
    /// 1 for the manager's direct report, 2 below them, ...
    var teamLevel: Int? { get }
    /// Position in the chain read top-down, so a team lists in chain order.
    var teamOrder: Int? { get }
}

extension RequestRecipient {
    var employeeCode: String { "" }
    var jobTitle: String? { nil }
    var teamLeadId: String? { nil }
    var teamLevel: Int? { nil }
    var teamOrder: Int? { nil }
}

/// A team in the "by team" picker: who heads it and everyone below them.
struct RecipientTeam<Person: RequestRecipient> {
    let lead: Person
    /// Everyone below the lead in chain order, with how far below (1, 2, 3).
    let members: [(person: Person, depth: Int)]
    var everyone: [Person] { [lead] + members.map(\.person) }
}

/// How much of a team is chosen (the tick at the head of the team).
enum TeamSelection: Equatable { case none, some, all }

/// Someone in a group and everyone below them (the management chain).
struct RecipientNode<Person: RequestRecipient> {
    let person: Person
    let children: [RecipientNode<Person>]
    var everyone: [Person] { [person] + children.flatMap(\.everyone) }
}

/// One line of the picker by team, as shown:
/// - group: someone with people below them (tick = all of them; tap opens);
/// - onlySelf: first line inside an open group, "Chỉ chọn <tên>";
/// - person: someone with nobody below them.
enum RecipientRowKind: String { case group, onlySelf, person }

struct RecipientRow<Person: RequestRecipient> {
    let kind: RecipientRowKind
    let person: Person
    /// 0 for the groups of the manager's direct reports, +1 per level.
    let depth: Int
    /// Who the tick chooses: the group's everyone, or the person alone.
    let ids: [String]
    var key: String { "\(kind.rawValue)-\(person.id)" }
}

enum RequestFormRules {
    // MARK: Durations

    /// 5 minutes to 23 giờ 55 phút, in 5-minute steps (`DurationClock`).
    static let durationRange = 5...1435
    static let durationStep = 5
    static let defaultDurationMinutes = 30

    /// A typed duration, or nil when it is not a whole number on the step
    /// within the range.
    static func validDuration(_ raw: Double?) -> Int? {
        guard let raw, raw == raw.rounded() else { return nil }
        let minutes = Int(raw)
        guard durationRange.contains(minutes), minutes.isMultiple(of: durationStep) else { return nil }
        return minutes
    }

    /// The overtime length between two picker times, snapped to the step and
    /// kept within the range.
    static func overtimeMinutes(from start: Date, to end: Date) -> Int {
        let raw = Int(end.timeIntervalSince(start) / 60)
        let snapped = Int((Double(raw) / Double(durationStep)).rounded()) * durationStep
        return min(max(snapped, durationRange.lowerBound), durationRange.upperBound)
    }

    /// Overtime after the start picker moved: the end follows so the request
    /// keeps a valid, stepped length. A new start day moves the end with it
    /// and keeps the length (moving the start a day earlier used to stretch
    /// the request to 23 giờ 55 phút and leave the end on the old day); a new
    /// time on the same day keeps the end and adjusts the length.
    static func overtimeAfterStartChange(
        previousStart: Date? = nil, start: Date, end: Date, minutes: Int,
        calendar: Calendar = VietnamTime.calendar
    ) -> (start: Date, end: Date, minutes: Int) {
        let movedDay = previousStart.map { !calendar.isDate($0, inSameDayAs: start) } ?? false
        let minutes = !movedDay && start < end ? overtimeMinutes(from: start, to: end) : minutes
        return (start, start.addingTimeInterval(TimeInterval(minutes * 60)), minutes)
    }

    /// Overtime after the end picker moved; an end before the start moves
    /// the start back by the current length.
    static func overtimeAfterEndChange(start: Date, end: Date, minutes: Int) -> (start: Date, end: Date, minutes: Int) {
        guard end > start else {
            return (end.addingTimeInterval(TimeInterval(-minutes * 60)), end, minutes)
        }
        let minutes = overtimeMinutes(from: start, to: end)
        return (start, start.addingTimeInterval(TimeInterval(minutes * 60)), minutes)
    }

    // MARK: Shift times and dates

    /// The shift's "HH:mm" on `date`, or the fallback time when missing/invalid.
    static func shiftTime(_ value: String?, on date: Date, fallbackHour: Int, fallbackMinute: Int, calendar: Calendar) -> Date {
        let parts = value?.split(separator: ":").compactMap { Int($0) } ?? []
        let hour = parts.count == 2 && (0...23).contains(parts[0]) ? parts[0] : fallbackHour
        let minute = parts.count == 2 && (0...59).contains(parts[1]) ? parts[1] : fallbackMinute
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) ?? date
    }

    static func shiftStart(_ workStart: String?, on date: Date, calendar: Calendar) -> Date {
        shiftTime(workStart, on: date, fallbackHour: 7, fallbackMinute: 30, calendar: calendar)
    }

    static func shiftEnd(_ workEnd: String?, on date: Date, calendar: Calendar) -> Date {
        shiftTime(workEnd, on: date, fallbackHour: 16, fallbackMinute: 30, calendar: calendar)
    }

    /// Today when it is a Sunday, otherwise the next Sunday.
    static func nextSunday(from now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        let daysToSunday = (8 - calendar.component(.weekday, from: today)) % 7
        return calendar.date(byAdding: .day, value: daysToSunday, to: today) ?? today
    }

    // MARK: Làm ca đêm

    /// The night shift starts at 19:30 and ends at 07:30 the next morning.
    static let nightStartHour = 19, nightStartMinute = 30
    static let nightEndHour = 7, nightEndMinute = 30
    /// The server accepts a Làm ca đêm request of at most 24 giờ.
    static let nightMaxMinutes = 24 * 60
    static let nightTooLongMessage = "Đơn làm ca đêm không được quá 24 giờ."
    /// The length kept when the start moves and the current one is not
    /// positive (as on Android).
    static let nightFallbackMinutes = 12 * 60

    /// 19:30 today to 07:30 the next day.
    static func nightDefaults(now: Date, calendar: Calendar) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(24 * 60 * 60)
        let start = calendar.date(bySettingHour: nightStartHour, minute: nightStartMinute, second: 0, of: today) ?? today
        let end = calendar.date(bySettingHour: nightEndHour, minute: nightEndMinute, second: 0, of: tomorrow) ?? tomorrow
        return (start, end)
    }

    /// A new start keeps the request's length, so the end moves with it and
    /// stays on the next morning. A length that is not positive becomes
    /// 12 giờ.
    static func nightEndAfterStartChange(previousStart: Date, previousEnd: Date, start: Date) -> Date {
        let length = previousEnd.timeIntervalSince(previousStart)
        return start.addingTimeInterval(length > 0 ? length : TimeInterval(nightFallbackMinutes * 60))
    }

    /// The times a newly chosen kind starts from, or nil to keep the current
    /// ones. `durationMinutes` is set for the duration kinds.
    static func defaults(
        for kind: RequestFormKind, now: Date, currentStart: Date,
        workStart: String?, workEnd: String?, calendar: Calendar
    ) -> (start: Date, end: Date, durationMinutes: Int?)? {
        switch kind {
        case .business, .gate:
            return (now, now.addingTimeInterval(60 * 60), nil)
        case .sunday:
            let sunday = nextSunday(from: now, calendar: calendar)
            return (shiftStart(workStart, on: sunday, calendar: calendar), shiftEnd(workEnd, on: sunday, calendar: calendar), nil)
        case .night:
            let night = nightDefaults(now: now, calendar: calendar)
            return (night.start, night.end, nil)
        case .leave:
            let day = calendar.startOfDay(for: currentStart)
            return (shiftStart(workStart, on: day, calendar: calendar), shiftEnd(workEnd, on: day, calendar: calendar), nil)
        case .late, .early:
            let day = calendar.startOfDay(for: now)
            return (day, day.addingTimeInterval(TimeInterval(defaultDurationMinutes * 60)), defaultDurationMinutes)
        case .overtime:
            let start = shiftEnd(workEnd, on: now, calendar: calendar)
            return (start, start.addingTimeInterval(TimeInterval(defaultDurationMinutes * 60)), defaultDurationMinutes)
        case .attendance:
            return nil
        }
    }

    /// The times actually sent: Đi trễ starts at the shift start of `day`,
    /// Về sớm ends at its shift end; other kinds use the pickers.
    static func submissionDates(
        kind: RequestFormKind, start: Date, end: Date, day: Date, durationMinutes: Int,
        workStart: String?, workEnd: String?, calendar: Calendar
    ) -> (start: Date, end: Date) {
        let day = calendar.startOfDay(for: day)
        switch kind {
        case .late:
            let shiftStart = shiftStart(workStart, on: day, calendar: calendar)
            return (shiftStart, shiftStart.addingTimeInterval(TimeInterval(durationMinutes * 60)))
        case .early:
            let shiftEnd = shiftEnd(workEnd, on: day, calendar: calendar)
            return (shiftEnd.addingTimeInterval(TimeInterval(-durationMinutes * 60)), shiftEnd)
        default:
            return (start, end)
        }
    }

    // MARK: Text

    /// `.decimalPad` follows the device locale, so Vietnamese keyboards enter ",".
    static func decimal(_ text: String?) -> Double? {
        Double((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }

    /// 12 -> "12", 12.5 -> "12.5" for the numeric text fields.
    static func numberText(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }

    // MARK: Nghỉ giữa ca (Làm chủ nhật, Làm ca đêm)

    /// The mid-shift break of a Làm chủ nhật or (since 2026-12-05) Làm ca
    /// đêm request: 0 ("Không nghỉ") to 23 giờ 55 phút in Thời lượng's
    /// 5-minute steps, on the same wheels (`DurationClock`). The server
    /// takes it off the hours the request's công and overtime come from, and
    /// accepts it only below the request's length.
    static let breakRange = 0...durationRange.upperBound
    static let breakStep = durationStep
    /// Làm chủ nhật starts from 1 giờ.
    static let defaultBreakMinutes = 60
    /// Làm ca đêm starts from "Không nghỉ".
    static let defaultNightBreakMinutes = 0
    static let breakTooLongMessage = "Nghỉ giữa ca phải ngắn hơn thời gian làm chủ nhật."
    static let nightBreakTooLongMessage = "Nghỉ giữa ca phải ngắn hơn thời gian làm ca đêm."

    /// True for the kinds with a Nghỉ giữa ca field.
    static func hasBreak(_ kind: RequestFormKind) -> Bool {
        kind == .sunday || kind == .night
    }

    /// The break a newly chosen kind starts from.
    static func defaultBreakMinutes(for kind: RequestFormKind) -> Int {
        kind == .night ? defaultNightBreakMinutes : defaultBreakMinutes
    }

    /// "Không nghỉ", "30 phút", "1 giờ", "1 giờ 30 phút".
    static func breakTitle(minutes: Int) -> String {
        minutes <= 0 ? "Không nghỉ" : DurationClock.title(minutes: minutes)
    }

    /// The break a resubmitted request starts from: the request's own, or
    /// the kind's default when it has none (older requests, older servers):
    /// 1 giờ for Làm chủ nhật, "Không nghỉ" for Làm ca đêm.
    static func breakMinutes(fromTemplate minutes: Int?, kind: RequestFormKind = .sunday) -> Int {
        guard let minutes, breakRange.contains(minutes) else { return defaultBreakMinutes(for: kind) }
        return minutes
    }

    /// True when the break is a whole number of minutes from 0 and shorter
    /// than start..end, as the server requires.
    static func breakFits(_ minutes: Int, start: Date, end: Date) -> Bool {
        minutes >= 0 && TimeInterval(minutes) * 60 < end.timeIntervalSince(start)
    }

    /// `breakMinutes` as sent: only a Làm chủ nhật or Làm ca đêm request
    /// carries it.
    static func sentBreakMinutes(kind: RequestFormKind, minutes: Int?) -> Int? {
        hasBreak(kind) ? minutes : nil
    }

    /// The value of "Nghỉ giữa ca: 1 giờ" in a Làm chủ nhật or Làm ca đêm
    /// request's details, nil when the request has no break recorded (older
    /// requests, older apps) or is another kind.
    static func breakDetailValue(kind: RequestFormKind, minutes: Int?) -> String? {
        guard hasBreak(kind), let minutes else { return nil }
        return breakTitle(minutes: minutes)
    }

    /// "Đi trễ: 30 phút. <reason>", which `RequestReasonPrefill` reads back.
    static func durationReason(kindTitle: String, minutes: Int, reason: String) -> String {
        "\(kindTitle): \(DurationClock.title(minutes: minutes)). \(reason)"
    }

    // MARK: Validation

    struct Draft {
        var kind: RequestFormKind
        var reason: String
        var destination: String
        var transport: String
        var distanceText: String
        /// The typed or picked duration (duration kinds only).
        var durationMinutesText: Double?
        /// The times as they will be sent (`submissionDates`).
        var start: Date
        var end: Date
        var recipientsLoaded: Bool
        var selectedRecipientCount: Int
        /// The user's own pending or approved requests, for the overlap
        /// warning (only those of the same stored kind are compared).
        var existingRequests: [ExistingRequest] = []
        /// The request is created for the user (alone or with reports).
        var includesSelf = true
        /// Nghỉ giữa ca in minutes (Làm chủ nhật only).
        var breakMinutes: Int? = nil
        /// The current time, for the request deadlines (`deadlineProblem`);
        /// nil skips them.
        var now: Date? = nil
        /// The super administrator is not held by the deadlines.
        var superAdmin = false
    }

    /// A pending or approved request the new one may not overlap.
    struct ExistingRequest: Equatable {
        /// The kind as the API stores it ("sunday" and "night" are stored
        /// as "overtime").
        var kind: String
        var start: Date
        var end: Date
        var approved: Bool
    }

    /// The kind as the API stores it: Làm chủ nhật and Làm ca đêm are
    /// overtime requests (and overlap other overtime requests).
    static func storedKind(_ kind: RequestFormKind) -> String {
        kind == .sunday || kind == .night ? RequestFormKind.overtime.rawValue : kind.rawValue
    }

    /// Lower-case names for "Trùng giờ với đơn …", as on the server.
    static func shortName(storedKind: String) -> String {
        switch storedKind {
        case "leave": return "xin nghỉ"
        case "late": return "đi trễ"
        case "early": return "về sớm"
        case "overtime": return "làm thêm"
        case "business": return "công tác"
        case "attendance": return "xác nhận giờ công"
        case "gate": return "ra cổng"
        default: return "từ"
        }
    }

    /// The first existing request of the same stored kind that shares time
    /// with start..end. Touching intervals (one ends as the next starts) do
    /// not overlap; the same zero-length time does. The server applies the
    /// same rule and rejects the request otherwise.
    static func overlappingRequest(kind: RequestFormKind, start: Date, end: Date, existing: [ExistingRequest]) -> ExistingRequest? {
        let stored = storedKind(kind)
        return existing
            .filter { $0.kind == stored && (($0.start < end && $0.end > start) || ($0.start == start && $0.end == end)) }
            .min { $0.start < $1.start }
    }

    /// Short, as on Android and the server: "Trùng giờ với đơn xin nghỉ
    /// 07:30–16:30 ngày 11/11 (đã duyệt)." An overnight request shows both days.
    static func overlapMessage(_ request: ExistingRequest) -> String {
        let status = request.approved ? "đã duyệt" : "đang chờ duyệt"
        let startDay = VietnamTime.dayMonth.string(from: request.start)
        let endDay = VietnamTime.dayMonth.string(from: request.end)
        let startClock = VietnamTime.clock.string(from: request.start)
        let endClock = VietnamTime.clock.string(from: request.end)
        let time = startDay == endDay
            ? "\(startClock)–\(endClock) ngày \(startDay)"
            : "\(startClock) \(startDay) – \(endClock) \(endDay)"
        return "Trùng giờ với đơn \(shortName(storedKind: request.kind)) \(time) (\(status))."
    }

    /// What still blocks "Gửi đơn", or nil. One order on both iOS versions
    /// (the Android order, plus the iOS 17 duration and overtime checks).
    static func missingRequirement(_ draft: Draft, calendar: Calendar) -> String? {
        // First: the date itself has to change.
        if let now = draft.now, !draft.superAdmin,
           let problem = deadlineProblem(kind: draft.kind, start: draft.start, now: now) {
            return problem
        }
        if draft.kind == .business {
            if draft.destination.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
                return "Nhập nơi công tác để gửi đơn."
            }
            if draft.transport == "personal_vehicle" && !((decimal(draft.distanceText) ?? 0) > 0) {
                return "Nhập quãng đường khi đi bằng xe cá nhân."
            }
        }
        if draft.kind == .sunday && calendar.component(.weekday, from: draft.start) != 1 {
            return "Ngày bắt đầu phải là Chủ nhật."
        }
        if draft.recipientsLoaded && draft.selectedRecipientCount == 0 {
            return "Chọn ít nhất một người tạo đơn."
        }
        if (draft.kind == .sunday || draft.kind == .overtime || draft.kind == .night) && draft.end <= draft.start {
            return "Giờ kết thúc phải sau giờ bắt đầu."
        }
        if draft.kind == .night && draft.end.timeIntervalSince(draft.start) > TimeInterval(nightMaxMinutes * 60) {
            return nightTooLongMessage
        }
        if hasBreak(draft.kind), let minutes = draft.breakMinutes,
           !breakFits(minutes, start: draft.start, end: draft.end) {
            return draft.kind == .night ? nightBreakTooLongMessage : breakTooLongMessage
        }
        if draft.kind.usesDuration && validDuration(draft.durationMinutesText) == nil {
            return "Thời lượng phải từ 5 phút đến 23 giờ 55 phút, theo bước 5 phút."
        }
        // Before the reason check: the time is what has to change. After the
        // duration check: Đi trễ / Về sớm times come from the duration.
        if draft.includesSelf,
           let clash = overlappingRequest(kind: draft.kind, start: draft.start, end: draft.end, existing: draft.existingRequests) {
            return overlapMessage(clash)
        }
        if draft.reason.trimmingCharacters(in: .whitespacesAndNewlines).count < 10 {
            return "Nội dung đơn cần tối thiểu 10 ký tự."
        }
        if draft.end < draft.start { return "Thời gian kết thúc phải sau thời gian bắt đầu." }
        return nil
    }

    // MARK: Deadlines

    /// "Làm thêm giờ" for today must be created before this Vietnam time.
    static let sameDayOvertimeCutoff = (hour: 14, minute: 0)

    /// "Thời hạn bổ sung đơn từ" and the 14:00 cutoff for same-day "Làm thêm
    /// giờ" (decided 2026-12-15), as the server refuses them
    /// (request-deadline.ts): requests dated the 1st–15th are locked from
    /// 00:00 on the 18th, the 16th–end from 00:00 on the 2nd of the next
    /// month. Dates are Vietnam dates of the start. Nil when allowed.
    static func deadlineProblem(kind: RequestFormKind, start: Date, now: Date) -> String? {
        let calendar = VietnamTime.calendar
        let day = calendar.dateComponents([.year, .month, .day], from: start)
        let today = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        guard let y = day.year, let m = day.month, let d = day.day,
              let ty = today.year, let tm = today.month, let td = today.day else { return nil }
        let text = { (year: Int, month: Int, dayOfMonth: Int) in String(format: "%02d/%02d/%04d", dayOfMonth, month, year) }
        if kind == .overtime && (y, m, d) == (ty, tm, td),
           ((today.hour ?? 0), (today.minute ?? 0)) >= (sameDayOvertimeCutoff.hour, sameDayOvertimeCutoff.minute) {
            let cutoff = String(format: "%02d:%02d", sameDayOvertimeCutoff.hour, sameDayOvertimeCutoff.minute)
            return "Đơn làm thêm giờ trong ngày phải tạo trước \(cutoff). Đã quá \(cutoff) ngày \(text(ty, tm, td))."
        }
        let lock = d <= 15 ? (y, m, 18) : (m == 12 ? (y + 1, 1, 2) : (y, m + 1, 2))
        guard (ty, tm, td) >= lock else { return nil }
        guard let lockDate = calendar.date(from: DateComponents(year: lock.0, month: lock.1, day: lock.2, hour: 12)),
              let lastDate = calendar.date(byAdding: .day, value: -1, to: lockDate) else { return nil }
        let last = calendar.dateComponents([.year, .month, .day], from: lastDate)
        return "Đã hết hạn bổ sung đơn cho ngày \(text(y, m, d)) (hạn chót hết ngày \(text(last.year ?? ty, last.month ?? tm, last.day ?? td))). Vui lòng liên hệ quản trị viên."
    }

    // MARK: Payload

    /// The business fields sent with a request: only a Công tác request
    /// carries them (iOS 18 used to send a transport for every kind).
    static func businessFields(
        kind: RequestFormKind, destination: String, transport: String,
        distanceText: String, lunchMeal: Bool, dinnerMeal: Bool
    ) -> (destination: String?, transport: String?, distanceKm: Double?, lunchMeal: Bool?, dinnerMeal: Bool?) {
        guard kind == .business else { return (nil, nil, nil, nil, nil) }
        return (
            destination.trimmingCharacters(in: .whitespacesAndNewlines),
            transport,
            decimal(distanceText),
            lunchMeal,
            dinnerMeal
        )
    }

    // MARK: Recipients

    /// "Tôi", "Tất cả", "Chưa chọn người" or the chosen names. Before the
    /// selection is initialised an empty one still reads "Tôi".
    static func recipientSummary<Person: RequestRecipient>(
        employees: [Person], selected: Set<String>, loaded: Bool, initialized: Bool
    ) -> String {
        guard loaded else { return "Tôi" }
        let chosen = employees.filter { selected.contains($0.id) }
        if chosen.isEmpty { return initialized ? "Chưa chọn người" : "Tôi" }
        if chosen.count == 1 && chosen[0].isSelf { return "Tôi" }
        let all = Set(employees.map(\.id))
        if chosen.count > 1 && !all.isEmpty && selected.isSuperset(of: all) { return "Tất cả" }
        // Many people (a whole team): a count, not a line of names.
        if chosen.count > 3 {
            let others = chosen.filter { !$0.isSelf }.count
            return chosen.contains(where: \.isSelf) ? "Tôi và \(others) người" : "\(others) người"
        }
        return chosen.map { $0.isSelf ? "Tôi" : $0.fullName }.joined(separator: ", ")
    }

    /// Two-column rows of name tiles (group requests, group meals). Names
    /// that need two lines are paired with each other, and so are one-line
    /// names, so a row never pairs a tall tile with a short one. Order stays
    /// alphabetical as far as possible: each row takes the next name and the
    /// nearest later name of the same kind; only when one kind runs out does
    /// a row mix the two.
    static func pairedRows<Item>(_ items: [Item], needsTwoLines: (Item) -> Bool) -> [[Item]] {
        var remaining = items
        var rows: [[Item]] = []
        while !remaining.isEmpty {
            let first = remaining.removeFirst()
            let long = needsTwoLines(first)
            if let partner = remaining.firstIndex(where: { needsTwoLines($0) == long }) ?? (remaining.isEmpty ? nil : 0) {
                rows.append([first, remaining.remove(at: partner)])
            } else {
                rows.append([first])
            }
        }
        return rows
    }

    /// "Tạo đơn cho" is shown only to a user who may create requests for
    /// others ("Quyền tạo đơn nhóm"): the server then lists colleagues besides
    /// the user. Everyone else creates requests for themself only.
    static func offersOtherRecipients<Person: RequestRecipient>(employees: [Person], loaded: Bool) -> Bool {
        loaded && employees.contains { !$0.isSelf }
    }

    /// Shown under "Tạo đơn cho" once anyone besides the user is chosen: the
    /// reports' requests are approved at once (the server tells the user's
    /// own manager); only the user's own request, when chosen, waits for that
    /// manager.
    static func groupRoutingNote<Person: RequestRecipient>(
        employees: [Person], selected: Set<String>, loaded: Bool
    ) -> String? {
        guard loaded else { return nil }
        let chosen = employees.filter { selected.contains($0.id) }
        let others = chosen.filter { !$0.isSelf }.count
        guard others > 0 else { return nil }
        return chosen.contains(where: \.isSelf)
            ? "Đơn của \(others) nhân viên được duyệt ngay · đơn của bạn gửi quản lý cấp trên duyệt."
            : "Đơn của \(others) nhân viên được duyệt ngay và báo cho quản lý cấp trên của bạn."
    }

    // MARK: Picker by team

    /// The pickers show everyone as the grid of names, as the meal order
    /// always did (the user's choice, 2026-11-23). The picker by team stays
    /// here, tested, and comes back by setting this to true.
    static let pickersGroupByTeam = false

    /// The teams a picker shows, or nil for the grid of names.
    static func pickerTeams<Person: RequestRecipient>(_ people: [Person]) -> [RecipientTeam<Person>]? {
        pickersGroupByTeam ? recipientTeams(people) : nil
    }

    /// Above this many people the pickers group them by team; fewer stay a
    /// plain grid of names.
    static let teamPickerThreshold = 12

    /// The teams for the picker, in chain order, or nil to keep the plain
    /// grid: few people, or an older server that sends no teams. A person
    /// whose team head is not in the list heads a team of their own.
    static func recipientTeams<Person: RequestRecipient>(_ people: [Person]) -> [RecipientTeam<Person>]? {
        let others = people.filter { !$0.isSelf }
        guard others.count > teamPickerThreshold, others.contains(where: { $0.teamLeadId != nil }) else { return nil }
        let ids = Set(others.map(\.id))
        func before(_ a: Person, _ b: Person) -> Bool {
            let left = a.teamOrder ?? Int.max, right = b.teamOrder ?? Int.max
            return left != right ? left < right : a.fullName.localizedCompare(b.fullName) == .orderedAscending
        }
        var leads: [Person] = []
        var below: [String: [Person]] = [:]
        for person in others {
            let lead = person.teamLeadId.flatMap { ids.contains($0) ? $0 : nil } ?? person.id
            if lead == person.id { leads.append(person) } else { below[lead, default: []].append(person) }
        }
        return leads.sorted(by: before).map { lead in
            RecipientTeam(lead: lead, members: (below[lead.id] ?? []).sorted(by: before).map { person in
                (person, max(1, (person.teamLevel ?? 0) - (lead.teamLevel ?? 0)))
            })
        }
    }

    static func teamSelection(_ ids: [String], selected: Set<String>) -> TeamSelection {
        let chosen = ids.filter(selected.contains).count
        return chosen == 0 ? .none : chosen == ids.count ? .all : .some
    }

    /// The tick at the head of a team: chooses everyone in it, or, when all
    /// are chosen, nobody. Like the first person tapped, the first team
    /// replaces the default "Tôi".
    static func toggleTeam<Person: RequestRecipient>(
        _ ids: [String], employees: [Person], selected: Set<String>, hasChosenManagedEmployee: Bool
    ) -> (selected: Set<String>, hasChosenManagedEmployee: Bool) {
        guard !ids.isEmpty else { return (selected, hasChosenManagedEmployee) }
        var selected = selected
        if Set(ids).isSubset(of: selected) {
            selected.subtract(ids)
            return (selected, true)
        }
        if let selfID = employees.first(where: \.isSelf)?.id, !hasChosenManagedEmployee, selected == [selfID] {
            return (Set(ids), true)
        }
        selected.formUnion(ids)
        return (selected, true)
    }

    /// Search by name or code, ignoring accents and letter case ("dan"
    /// finds "Dắn", "đ" is "d").
    static func searchRecipients<Person: RequestRecipient>(_ people: [Person], query: String) -> [Person] {
        let key = searchKey(query)
        guard !key.isEmpty else { return people }
        return people.filter { searchKey($0.fullName).contains(key) || searchKey($0.employeeCode).contains(key) }
    }

    static func searchKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "vi_VN"))
    }

    /// "Nhóm Nguyễn Phú Hữu" under a search result, for someone who is not
    /// the head of their group.
    static func teamCaption<Person: RequestRecipient>(of person: Person, in people: [Person]) -> String? {
        guard let lead = person.teamLeadId, lead != person.id,
              let name = people.first(where: { $0.id == lead })?.fullName else { return nil }
        return "Nhóm \(name)"
    }

    /// The person's own job title ("Chức danh"), never a guessed role.
    static func jobTitle<Person: RequestRecipient>(_ person: Person) -> String? {
        guard let title = person.jobTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }

    /// Under a person: their job title, and when searching, their group.
    static func personCaption<Person: RequestRecipient>(_ person: Person, in people: [Person], searching: Bool) -> String? {
        let parts = [jobTitle(person), searching ? teamCaption(of: person, in: people) : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Under a group's head: their job title and how many people.
    static func teamSubtitle<Person: RequestRecipient>(_ team: RecipientTeam<Person>, picked: Int, state: TeamSelection) -> String {
        groupSubtitle(team.lead, count: team.everyone.count, picked: picked, state: state)
    }

    /// Under a group line: the head's job title, how many people, how many chosen.
    static func groupSubtitle<Person: RequestRecipient>(_ head: Person, count: Int, picked: Int, state: TeamSelection) -> String {
        let people = picked > 0 && state != .all ? "\(count) người · đã chọn \(picked)" : "\(count) người"
        return [jobTitle(head), people].compactMap { $0 }.joined(separator: " · ")
    }

    /// A team as a tree: the members come in chain order with how far below
    /// the head they are, so each one's people follow them, deeper.
    static func recipientTree<Person: RequestRecipient>(_ team: RecipientTeam<Person>) -> RecipientNode<Person> {
        var index = 0
        func children(below depth: Int) -> [RecipientNode<Person>] {
            var result: [RecipientNode<Person>] = []
            while index < team.members.count, team.members[index].depth > depth {
                let member = team.members[index]
                index += 1
                result.append(RecipientNode(person: member.person, children: children(below: member.depth)))
            }
            return result
        }
        return RecipientNode(person: team.lead, children: children(below: 0))
    }

    /// The lines to show: every group closed unless in `expanded` (by the
    /// head's id); an open group lists "Chỉ chọn <tên>" and then its people,
    /// who are groups themselves when they have people below them.
    static func recipientRows<Person: RequestRecipient>(
        _ teams: [RecipientTeam<Person>], expanded: Set<String>
    ) -> [RecipientRow<Person>] {
        var rows: [RecipientRow<Person>] = []
        func add(_ node: RecipientNode<Person>, depth: Int) {
            guard !node.children.isEmpty else {
                rows.append(RecipientRow(kind: .person, person: node.person, depth: depth, ids: [node.person.id]))
                return
            }
            rows.append(RecipientRow(kind: .group, person: node.person, depth: depth, ids: node.everyone.map(\.id)))
            guard expanded.contains(node.person.id) else { return }
            rows.append(RecipientRow(kind: .onlySelf, person: node.person, depth: depth + 1, ids: [node.person.id]))
            node.children.forEach { add($0, depth: depth + 1) }
        }
        teams.forEach { add(recipientTree($0), depth: 0) }
        return rows
    }

    /// "Thiện" from "Đinh Lâm Khánh Thiện" (Vietnamese given name last).
    static func givenName(_ fullName: String) -> String {
        fullName.split(separator: " ").last.map(String.init) ?? fullName
    }

    /// Tapping a direct report: the first one replaces the default "Tôi",
    /// later ones join the request; tapping a chosen one removes it.
    static func toggle<Person: RequestRecipient>(
        _ id: String, employees: [Person], selected: Set<String>, hasChosenManagedEmployee: Bool
    ) -> (selected: Set<String>, hasChosenManagedEmployee: Bool) {
        var selected = selected
        guard let selfID = employees.first(where: \.isSelf)?.id else {
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            return (selected, hasChosenManagedEmployee)
        }
        if selected.contains(id) {
            selected.remove(id)
            return (selected, hasChosenManagedEmployee)
        }
        if !hasChosenManagedEmployee && selected == [selfID] {
            return ([id], true)
        }
        selected.insert(id)
        return (selected, true)
    }
}
