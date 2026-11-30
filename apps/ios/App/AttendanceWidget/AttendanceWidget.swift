import SwiftUI
import UIKit
import WidgetKit
import ActivityKit

private enum WidgetStorage {
    private static let originalAppGroup = "group.net.sukavinagroup.user"
    static let stateKey = "attendance-widget-state"
    /// When the state was last written (by the app or by this widget).
    private static let savedAtKey = "attendance-widget-state-saved-at"
    /// The app writes fresh state and then reloads this widget; within this
    /// window the timeline uses that state instead of fetching it again.
    private static let freshness: TimeInterval = 120
    private static let tokenKey = "attendance-widget-token"
    private static let endpoint = SukavinaServer.api.absoluteString + "public/widget/attendance"

    private static var appGroup: String {
        let resignedGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]
        return resignedGroups?.first(where: { $0.contains(originalAppGroup) }) ?? originalAppGroup
    }

    struct State: Codable {
        let checkIn: String?
        let checkOut: String?

        /// Only the punches made on `day` (Vietnam time).
        func punches(on day: Date, calendar: Calendar) -> State {
            let sameDay = { (value: String?) -> String? in
                guard let value, let date = VietnamTime.date(fromISO8601: value),
                      calendar.isDate(date, inSameDayAs: day) else { return nil }
                return value
            }
            return State(checkIn: sameDay(checkIn), checkOut: sameDay(checkOut))
        }
    }

    static func load() -> State? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: stateKey) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    // One session for every timeline request instead of a new URLSession
    // (and its connection pool) per refresh.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    /// The shared Keychain group first; the App Group copy only for a build
    /// signed without that group, or until the app has moved it there.
    private static func currentToken(_ defaults: UserDefaults?) -> String? {
        WidgetTokenKeychain.load() ?? defaults?.string(forKey: tokenKey)?.nilIfEmptyToken
    }

    static func fetchLatest() async -> State? {
        let defaults = UserDefaults(suiteName: appGroup)
        guard let token = currentToken(defaults) else {
            // Signed out: never keep showing the previous account's punches.
            defaults?.removeObject(forKey: stateKey)
            return nil
        }
        if let savedAt = defaults?.object(forKey: savedAtKey) as? Date,
           Date().timeIntervalSince(savedAt) < freshness,
           let state = load() {
            return state
        }
        guard var components = URLComponents(string: Self.endpoint) else { return load() }
        components.queryItems = [URLQueryItem(name: "refresh", value: String(Int(Date().timeIntervalSince1970)))]
        guard let endpoint = components.url else { return load() }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try? JSONEncoder().encode(TokenBody(widgetToken: token))
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                // The session behind this widget token was signed out or
                // revoked. Stop showing its data.
                if currentToken(defaults) == token {
                    defaults?.removeObject(forKey: stateKey)
                }
                return nil
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let payload = try? JSONDecoder().decode(AttendancePayload.self, from: data) else {
                return load()
            }
            // The user may have signed out while the request was in flight.
            guard currentToken(defaults) == token else { return nil }
            let records = payload.attendanceRecords.sorted { $0.punchedAt < $1.punchedAt }
            let state: State
            if payload.attendanceClassification != nil {
                // The API classifies one-punch days against the employee shift.
                // Use those server-confirmed values so a lone afternoon punch is
                // not incorrectly displayed as a check-in by the widget.
                state = State(
                    checkIn: payload.attendanceCheckIn,
                    checkOut: payload.attendanceCheckOut
                )
            } else {
                // Backward compatibility with older API responses that only
                // returned the raw attendance record list.
                state = State(
                    checkIn: records.first?.punchedAt,
                    checkOut: records.count > 1 ? records.last?.punchedAt : nil
                )
            }
            if let encoded = try? JSONEncoder().encode(state) {
                defaults?.set(encoded, forKey: stateKey)
                defaults?.set(Date(), forKey: savedAtKey)
            }
            return state
        } catch {
            return load()
        }
    }

    private struct TokenBody: Encodable {
        let widgetToken: String
    }

    private struct AttendancePayload: Decodable {
        let attendanceRecords: [AttendanceRecord]
        let attendanceCheckIn: String?
        let attendanceCheckOut: String?
        let attendanceClassification: String?
    }

    private struct AttendanceRecord: Decodable {
        let punchedAt: String
    }
}

private struct AttendanceEntry: TimelineEntry {
    let date: Date
    let state: WidgetStorage.State?
}

private struct AttendanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> AttendanceEntry {
        AttendanceEntry(
            date: Date(),
            state: .init(
                checkIn: "2026-07-23T08:00:00+07:00",
                checkOut: "2026-07-23T17:00:00+07:00"
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (AttendanceEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : AttendanceEntry(date: Date(), state: WidgetStorage.load()))
    }

    /// Punches change only when the employee clocks in or out. The server's
    /// punch push wakes the app, which reloads this widget at once (as do
    /// the app's own attendance updates); the day change is a ready-made
    /// midnight entry needing no network. The hourly reload is only a safety
    /// net for pushes iOS does not deliver (e.g. after the app was force-quit).
    /// Previously the widget fetched from the network every 15 minutes.
    func getTimeline(in context: Context, completion: @escaping (Timeline<AttendanceEntry>) -> Void) {
        Task {
            let now = Date()
            let calendar = VietnamTime.calendar
            let state = await WidgetStorage.fetchLatest()
            let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
                ?? now.addingTimeInterval(86_400)
            let entries = [
                AttendanceEntry(date: now, state: state),
                // New day: the calendar moves on and yesterday's times clear.
                AttendanceEntry(date: midnight, state: state?.punches(on: midnight, calendar: calendar)),
            ]
            let safetyNet = now.addingTimeInterval(60 * 60)
            completion(Timeline(entries: entries, policy: .after(min(safetyNet, midnight))))
        }
    }
}

private struct AttendanceWidgetView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.showsWidgetContainerBackground) private var showsWidgetContainerBackground

    let entry: AttendanceEntry

    private struct WeekDay: Identifiable {
        let id: Date
        let label: String
        let number: String
        let isToday: Bool
    }

    private struct MonthDay: Identifiable {
        let id: Int
        let number: String
        let isInMonth: Bool
        let isToday: Bool
    }

    private var usesGlassSurfaces: Bool {
        showsWidgetContainerBackground && renderingMode == .fullColor
    }

    var body: some View {
        ZStack {
            if widgetFamily == .systemLarge {
                largeLayout
            } else {
                mediumLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .containerBackground(for: .widget) {
            if usesGlassSurfaces {
                stripedWhiteBackground
            } else {
                Color.clear
            }
        }
    }

    private var mediumLayout: some View {
        VStack(spacing: 6) {
            weekStrip
            attendanceTimes
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var largeLayout: some View {
        VStack(spacing: 8) {
            monthCalendar
                .frame(maxHeight: .infinity)
            attendanceTimes
                .frame(height: 58)
        }
        .padding(12)
    }

    private var attendanceTimes: some View {
        HStack(spacing: 8) {
            timeValue(
                title: "GIỜ VÀO",
                value: timeLabel(entry.state?.checkIn),
                symbol: "arrow.right.to.line",
                tint: Color(red: 0.55, green: 0.90, blue: 0.70)
            )
            Rectangle()
                .fill(Color(red: 0.18, green: 0.25, blue: 0.30).opacity(0.22))
                .frame(width: 1, height: 48)
            timeValue(
                title: "GIỜ RA",
                value: timeLabel(entry.state?.checkOut),
                symbol: "arrow.left.to.line",
                tint: Color(red: 1.00, green: 0.52, blue: 0.55)
            )
        }
    }


    private var stripedWhiteBackground: some View {
        ZStack {
            Color(red: 0.97, green: 0.985, blue: 0.99)
            Canvas { context, size in
                var x: CGFloat = 4
                while x < size.width {
                    var stripe = Path()
                    stripe.move(to: CGPoint(x: x, y: 0))
                    stripe.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(
                        stripe,
                        with: .color(Color(red: 0.18, green: 0.25, blue: 0.30).opacity(0.09)),
                        lineWidth: 1
                    )
                    x += 8
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var weekStrip: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7),
            alignment: .center,
            spacing: 2
        ) {
            ForEach(weekDays) { day in
                VStack(spacing: 2) {
                    Text(day.label)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.45))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity)
                    Text(day.number)
                        .font(.system(size: 16, weight: .semibold).monospacedDigit())
                        .foregroundStyle(day.isToday && renderingMode == .fullColor ? Color.white : Color(red: 0.12, green: 0.16, blue: 0.20))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: 28, height: 28)
                        .background {
                            if day.isToday {
                                if renderingMode == .fullColor {
                                    Circle()
                                        .fill(Color(red: 0.92, green: 0.12, blue: 0.18))
                                        .overlay {
                                            Circle()
                                                .stroke(Color.white.opacity(0.95), lineWidth: 2)
                                        }
                                        .shadow(color: .black.opacity(0.26), radius: 6, y: 2)
                                } else {
                                    tintedTodayRing(lineWidth: 2)
                                }
                            }
                        }
                }
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(height: 58)
        .clipped()
        .background {
            ZStack {
                if usesGlassSurfaces {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.96),
                                    Color(red: 0.88, green: 0.93, blue: 0.95).opacity(0.92),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.92), lineWidth: 1)
                }
            }
        }
    }

    private var monthCalendar: some View {
        VStack(spacing: 6) {
            Text(monthTitle)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color(red: 0.12, green: 0.16, blue: 0.20))
                .frame(maxWidth: .infinity, alignment: .leading)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7),
                spacing: 4
            ) {
                ForEach(["T2", "T3", "T4", "T5", "T6", "T7", "CN"], id: \.self) { label in
                    Text(label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.45))
                        .frame(maxWidth: .infinity, minHeight: 18)
                }
                ForEach(monthDays) { day in
                    Text(day.number)
                        .font(.system(size: 13, weight: day.isToday ? .bold : .medium).monospacedDigit())
                        .foregroundStyle(
                            day.isToday && renderingMode == .fullColor
                                ? Color.white
                                : Color(red: 0.12, green: 0.16, blue: 0.20).opacity(day.isInMonth ? 1 : 0.28)
                        )
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if day.isToday {
                                if renderingMode == .fullColor {
                                    Circle()
                                        .fill(Color(red: 0.92, green: 0.12, blue: 0.18))
                                        .frame(width: 28, height: 28)
                                        .overlay {
                                            Circle().stroke(Color.white.opacity(0.95), lineWidth: 1.5)
                                        }
                                } else {
                                    tintedTodayRing(lineWidth: 1.5)
                                        .frame(width: 28, height: 28)
                                }
                            }
                        }
                }
            }
        }
        .padding(12)
        .background {
            if usesGlassSurfaces {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.82))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.white.opacity(0.96), lineWidth: 1)
                    }
            }
        }
    }

    /// Today's marker on a tinted or clear Home Screen. The system draws the
    /// whole widget in one tint there, so the full-colour treatment (white
    /// number on a filled circle) became tint on tint and the number vanished.
    /// An accented ring keeps the number in the content tint, legible in
    /// every rendering mode.
    private func tintedTodayRing(lineWidth: CGFloat) -> some View {
        Circle()
            .strokeBorder(Color.white, lineWidth: lineWidth)
            .widgetAccentable()
    }

    private var monthTitle: String {
        VietnamTime.monthTitleBullet.string(from: entry.date)
    }

    private var monthDays: [MonthDay] {
        let calendar = VietnamTime.calendar
        let today = calendar.startOfDay(for: entry.date)
        let components = calendar.dateComponents([.year, .month], from: today)
        guard let firstDay = calendar.date(from: components) else { return [] }
        let mondayOffset = (calendar.component(.weekday, from: firstDay) + 5) % 7
        guard let gridStart = calendar.date(byAdding: .day, value: -mondayOffset, to: firstDay) else { return [] }
        return (0..<42).compactMap { index in
            guard let date = calendar.date(byAdding: .day, value: index, to: gridStart) else { return nil }
            return MonthDay(
                id: index,
                number: String(calendar.component(.day, from: date)),
                isInMonth: calendar.isDate(date, equalTo: firstDay, toGranularity: .month),
                isToday: calendar.isDate(date, inSameDayAs: today)
            )
        }
    }

    private var weekDays: [WeekDay] {
        // ISO weeks start on Monday, like the T2…CN labels below.
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = VietnamTime.timeZone
        let today = calendar.startOfDay(for: entry.date)
        let interval = calendar.dateInterval(of: .weekOfYear, for: today)
        let monday = interval?.start ?? today
        let labels = ["T2", "T3", "T4", "T5", "T6", "T7", "CN"]
        return labels.enumerated().compactMap { index, label in
            guard let date = calendar.date(byAdding: .day, value: index, to: monday) else { return nil }
            return WeekDay(
                id: date,
                label: label,
                number: String(calendar.component(.day, from: date)),
                isToday: calendar.isDate(date, inSameDayAs: today)
            )
        }
    }

    private func timeValue(title: String, value: String, symbol: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 26, height: 26)
                    .background(tint.opacity(0.42), in: Circle())
                Text(title)
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(Color(red: 0.35, green: 0.40, blue: 0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(red: 0.12, green: 0.16, blue: 0.20))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    private func timeLabel(_ value: String?) -> String {
        // Punch times are company (Vietnam) time, whatever the device time zone is.
        guard let value, let date = VietnamTime.date(fromISO8601: value) else { return "--:--" }
        return VietnamTime.clock.string(from: date)
    }
}

private struct SukavinaAttendanceWidget: Widget {
    let kind = "SukavinaAttendanceWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AttendanceProvider()) { entry in
            AttendanceWidgetView(entry: entry)
        }
        .configurationDisplayName("Chấm công hôm nay")
        .description("Xem nhanh giờ vào và giờ ra hôm nay.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}

private struct MeetingLiveActivityWidget: Widget {
    private let accent = Color(red: 1.0, green: 0.25, blue: 0.25)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MeetingLiveActivityAttributes.self) { context in
            MeetingLiveActivityView(context: context)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // Reserve the upper regions only to make WidgetKit allocate a
                // stable expanded layout. All visible meeting UI lives in the
                // full-width bottom region, safely below the TrueDepth hardware
                // and away from both curved outer edges.
                DynamicIslandExpandedRegion(.leading) {
                    Color.clear
                        .frame(width: 1, height: 1)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Color.clear
                        .frame(width: 1, height: 1)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 7) {
                        HStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(accent.opacity(0.22))
                                Image(systemName: "person.3.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(accent)
                            }
                            .frame(width: 26, height: 26)
                            .fixedSize()

                            Text("\(context.attributes.title) · \(context.attributes.roomName)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(1)

                            if context.attributes.online {
                                // No planned end online: no countdown.
                                Image(systemName: "video.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(accent)
                                    .frame(width: 46, alignment: .trailing)
                                    .layoutPriority(2)
                            } else {
                                Text(timerInterval: meetingCountdown(context), countsDown: true)
                                    .font(.system(size: 13, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(accent)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.78)
                                    .frame(width: 46, alignment: .trailing)
                                    .layoutPriority(2)
                            }
                        }

                        HStack(spacing: 8) {
                            Text(VietnamTime.clock.string(from: context.attributes.startsAt))
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(accent)
                                .lineLimit(1)
                                .frame(width: 40, alignment: .leading)

                            if context.attributes.online {
                                Text("Họp trực tuyến")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.7))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                ProgressView(
                                    timerInterval: meetingCountdown(context),
                                    countsDown: false
                                )
                                .progressViewStyle(.linear)
                                .labelsHidden()
                                .tint(accent)
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .frame(maxWidth: 270)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 12)
                    .padding(.top, 1)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: "person.3.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(accent)
                    .frame(width: 10, height: 10, alignment: .center)
                    .padding(.leading, 2)
            } compactTrailing: {
                if context.attributes.online {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(accent)
                        .frame(width: 30, alignment: .trailing)
                } else {
                    // Keep the countdown complete while avoiding unnecessary width.
                    Text(timerInterval: meetingCountdown(context), countsDown: true)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .monospacedDigit()
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .frame(width: 30, alignment: .trailing)
                }
            } minimal: {
                Image(systemName: "person.3.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(accent)
            }
            .contentMargins(.leading, 3, for: .compactLeading)
            .contentMargins(.trailing, 0, for: .compactTrailing)
            .keylineTint(accent.opacity(0.9))
        }
    }
}

private struct MeetingLiveActivityView: View {
    let context: ActivityViewContext<MeetingLiveActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SukavinaLiveActivityLogo(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(context.attributes.title).font(.subheadline.weight(.bold)).lineLimit(1)
                    Text(context.attributes.roomName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if context.attributes.online {
                    // Online meetings have no planned end: only the start.
                    Text("Bắt đầu \(VietnamTime.clock.string(from: context.attributes.startsAt))")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.red)
                } else {
                    Text(context.state.endsAt, style: .time)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.red)
                }
            }
            if !context.attributes.online {
                MeetingLiveActivityTimeline(context: context)
            }
            MeetingLiveActivityControls(context: context)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.black)
        }
    }
}

/// Counts down to the meeting end and stops at 0:00. `Text(date, style: .timer)`
/// counted up again once the end time had passed.
private func meetingCountdown(_ context: ActivityViewContext<MeetingLiveActivityAttributes>) -> ClosedRange<Date> {
    let end = context.state.endsAt
    return min(context.attributes.startsAt, end)...end
}

private struct MeetingLiveActivityControls: View {
    let context: ActivityViewContext<MeetingLiveActivityAttributes>

    var body: some View {
        if context.state.isConfirmingEnd {
            EndConfirmationControls(context: context)
        } else if context.state.isChoosingExtension && !context.attributes.online {
            ExtensionConfirmationControls(context: context)
        } else {
            InitialMeetingControls(context: context)
        }
    }
}

private struct InitialMeetingControls: View {
    let context: ActivityViewContext<MeetingLiveActivityAttributes>

    var body: some View {
        HStack(spacing: 10) {
            Button(intent: RequestEndMeetingConfirmationIntent(bookingID: context.attributes.bookingID)) {
                Label("Kết thúc", systemImage: "stop.fill")
                    .liveActivityActionStyle(fill: Color(red: 0.93, green: 0.17, blue: 0.23), foreground: .white)
            }
            .buttonStyle(.plain)
            if !context.attributes.online && context.attributes.maximumExtensionMinutes >= 5 {
                Button(intent: StartMeetingExtensionIntent(bookingID: context.attributes.bookingID)) {
                    Label("Gia hạn", systemImage: "clock.badge.plus")
                        .liveActivityActionStyle(fill: Color(red: 0.10, green: 0.39, blue: 0.64), foreground: .white)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Shown after the first "Kết thúc" tap; only this "Kết thúc" ends the meeting.
private struct EndConfirmationControls: View {
    let context: ActivityViewContext<MeetingLiveActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Kết thúc cuộc họp? Phòng sẽ được giải phóng ngay.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.orange)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            HStack(spacing: 10) {
                Button(intent: CancelEndMeetingConfirmationIntent(bookingID: context.attributes.bookingID)) {
                    Text("Hủy").liveActivityActionStyle(fill: Color.white.opacity(0.14), foreground: .white)
                }
                .buttonStyle(.plain)
                Button(intent: EndMeetingLiveActivityIntent(bookingID: context.attributes.bookingID)) {
                    Label("Kết thúc", systemImage: "stop.fill")
                        .liveActivityActionStyle(fill: Color(red: 0.93, green: 0.17, blue: 0.23), foreground: .white)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct ExtensionConfirmationControls: View {
    let context: ActivityViewContext<MeetingLiveActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Label("Gia hạn thêm \(context.state.extensionMinutes) phút", systemImage: "clock.badge.plus")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let error = context.state.extensionError, !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
            }
            // Live Activities have a constrained lock-screen height. Keep all
            // confirmation controls on one row so their labels are never
            // clipped below the activity's bottom edge.
            HStack(spacing: 6) {
                Button(intent: RequestEndMeetingConfirmationIntent(bookingID: context.attributes.bookingID)) {
                    Text("Kết thúc").liveActivityActionStyle(fill: .red, foreground: .white, compact: true)
                }
                .buttonStyle(.plain)
                Button(intent: AdjustMeetingExtensionIntent(bookingID: context.attributes.bookingID, delta: -5)) {
                    Text("− 5 phút").liveActivityActionStyle(fill: Color.white.opacity(0.12), foreground: .white, compact: true)
                }
                .buttonStyle(.plain)
                Button(intent: AdjustMeetingExtensionIntent(bookingID: context.attributes.bookingID, delta: 5)) {
                    Text("+ 5 phút").liveActivityActionStyle(fill: Color.white.opacity(0.12), foreground: .white, compact: true)
                }
                .buttonStyle(.plain)
                Button(intent: ExtendMeetingLiveActivityIntent(bookingID: context.attributes.bookingID, minutes: context.state.extensionMinutes)) {
                    Text("Xác nhận").liveActivityActionStyle(fill: Color(red: 0.10, green: 0.68, blue: 0.40), foreground: .white, compact: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private extension View {
    func liveActivityActionStyle(fill: Color, foreground: Color, compact: Bool = false) -> some View {
        font(compact ? .caption2.weight(.bold) : .caption.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 9 : 10)
            .foregroundStyle(foreground)
            .background(fill, in: RoundedRectangle(cornerRadius: compact ? 10 : 12, style: .continuous))
    }
}

private struct MeetingLiveActivityTimeline: View {
    let context: ActivityViewContext<MeetingLiveActivityAttributes>

    var body: some View {
        VStack(spacing: 6) {
            // Same guarded range as the countdown: a meeting ended early can
            // have endsAt before startsAt, and an inverted ClosedRange traps.
            ProgressView(timerInterval: meetingCountdown(context), countsDown: false)
                // The timer label generated by ProgressView (for example
                // "10:00") costs a full extra line in the Lock Screen view.
                // The explicit remaining-time label below is the only time
                // text needed here.
                .labelsHidden()
                .tint(.red)
                .scaleEffect(x: 1, y: 1.45, anchor: .center)
                .padding(.vertical, 3)
            (Text("Còn ") + Text(timerInterval: meetingCountdown(context), countsDown: true))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .foregroundStyle(.red)
                .monospacedDigit()
            .font(.caption2.weight(.medium))
        }
    }
}

private struct SukavinaLiveActivityLogo: View {
    let size: CGFloat

    var body: some View {
        Image("LiveActivityLogo")
            .resizable()
            .renderingMode(.original)
            .scaledToFit()
            .frame(width: size, height: size)
            .fixedSize()
    }
}

@main
struct SukavinaAttendanceWidgetBundle: WidgetBundle {
    var body: some Widget {
        SukavinaAttendanceWidget()
        MeetingLiveActivityWidget()
    }
}

private extension String {
    var nilIfEmptyToken: String? { isEmpty ? nil : self }
}
