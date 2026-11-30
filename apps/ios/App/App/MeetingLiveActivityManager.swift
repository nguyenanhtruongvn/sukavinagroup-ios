import ActivityKit
import Foundation

enum MeetingLiveActivityManager {
    private static var activityUpdatesTask: Task<Void, Never>?
    /// The returned task finishes when the activity work is done, so a
    /// background push can wait for it before reporting to iOS.
    @discardableResult
    static func start(from userInfo: [AnyHashable: Any]) -> Task<Void, Never>? {
        // Live Activities are shown by the iOS 17 widget extension.
        guard #available(iOS 17.0, *) else { return nil }
        guard userInfo["type"] as? String == "meeting_ending_soon",
              userInfo["is_owner"] as? String == "true",
              let bookingID = userInfo["booking_id"] as? String,
              let endsAt = date(userInfo["ends_at"] as? String),
              let startsAt = date(userInfo["starts_at"] as? String),
              endsAt > Date() else { return nil }
        // An online meeting has no planned end: no "ending soon" card for it.
        if flag(userInfo["online"]) || flag(userInfo["is_online"]) { return nil }

        // iOS 17.2+ receives the same warning through ActivityKit
        // Push-to-Start. Creating another Activity from the ordinary APNs
        // reminder races that remote start and produces two lock-screen cards
        // for the same booking. On these systems the ordinary notification is
        // data/UI refresh only; ActivityKit owns creation.
        if #available(iOS 17.2, *) {
            return Task {
                await removeDuplicateActivities(for: bookingID)
            }
        }

        let attributes = MeetingLiveActivityAttributes(
            bookingID: bookingID,
            title: nonEmpty(userInfo["meeting_title"] as? String) ?? "Cuộc họp",
            roomName: nonEmpty(userInfo["room_name"] as? String) ?? "Phòng họp",
            startsAt: startsAt,
            maximumExtensionMinutes: Int(userInfo["maximum_extension_minutes"] as? String ?? "") ?? 0,
            extensionLimitReason: userInfo["extension_limit_reason"] as? String ?? ""
        )
        let state = MeetingLiveActivityAttributes.ContentState(
            endsAt: endsAt,
            extensionMinutes: 0,
            isChoosingExtension: false
        )

        return Task {
            for activity in Activity<MeetingLiveActivityAttributes>.activities where activity.attributes.bookingID == bookingID {
                await activity.update(ActivityContent(state: state, staleDate: endsAt))
                MeetingLiveActivityPushRegistration.observe(activity)
                MeetingLiveActivityExpiry.schedule(bookingID: bookingID, endsAt: endsAt)
                return
            }
            do {
                // A device-specific ActivityKit token lets the server end the
                // activity even while this app process is suspended or killed.
                let activity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: endsAt),
                    pushType: .token
                )
                MeetingLiveActivityPushRegistration.observe(activity)
                MeetingLiveActivityExpiry.schedule(bookingID: bookingID, endsAt: endsAt)
            } catch {
                ConnectionDiagnostics.record("Meeting Live Activity failed: \(error.localizedDescription)")
            }
        }
    }

    /// "true"/"1" strings (APNs custom keys) or a JSON boolean.
    private static func flag(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let text = value as? String { return text == "true" || text == "1" }
        return false
    }

    static func update(bookingID: String, endsAt: Date) {
        guard #available(iOS 17.0, *) else { return }
        Task {
            for activity in Activity<MeetingLiveActivityAttributes>.activities where activity.attributes.bookingID == bookingID {
                let current = activity.content.state
                let state = MeetingLiveActivityAttributes.ContentState(
                    endsAt: endsAt,
                    extensionMinutes: current.extensionMinutes,
                    isChoosingExtension: false
                )
                await activity.update(
                    ActivityContent(state: state, staleDate: endsAt)
                )
                MeetingLiveActivityExpiry.schedule(
                    bookingID: bookingID,
                    endsAt: endsAt
                )
            }
        }
    }

    static func end(bookingID: String) {
        guard #available(iOS 17.0, *) else { return }
        Task {
            for activity in Activity<MeetingLiveActivityAttributes>.activities where activity.attributes.bookingID == bookingID {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    static func restorePushTokenObservers() {
        guard #available(iOS 17.0, *) else { return }
        Task {
            await removeAllDuplicateActivities()
        }

        for activity in Activity<MeetingLiveActivityAttributes>.activities {
            MeetingLiveActivityPushRegistration.observe(activity)
        }

        // A push-to-start notification can launch the process in the
        // background without making the app active. Observe ActivityKit's
        // activity stream from launch so remotely started activities can
        // immediately upload their per-activity update/end token.
        guard activityUpdatesTask == nil else { return }
        activityUpdatesTask = Task {
            for await activity in Activity<MeetingLiveActivityAttributes>.activityUpdates {
                await removeDuplicateActivities(
                    for: activity.attributes.bookingID,
                    keeping: activity.id
                )
                MeetingLiveActivityPushRegistration.observe(activity)
                MeetingLiveActivityExpiry.schedule(
                    bookingID: activity.attributes.bookingID,
                    endsAt: activity.content.state.endsAt
                )
            }
        }
    }

    @available(iOS 17.0, *)
    private static func removeAllDuplicateActivities() async {
        let activities = Activity<MeetingLiveActivityAttributes>.activities
        let grouped = Dictionary(grouping: activities) { $0.attributes.bookingID }
        for (bookingID, matches) in grouped where matches.count > 1 {
            let keepID = matches.first?.id
            await removeDuplicateActivities(for: bookingID, keeping: keepID)
        }
    }

    @available(iOS 17.0, *)
    private static func removeDuplicateActivities(
        for bookingID: String,
        keeping keepID: String? = nil
    ) async {
        let matches = Activity<MeetingLiveActivityAttributes>.activities.filter {
            $0.attributes.bookingID == bookingID
        }
        guard matches.count > 1 else { return }

        let canonicalID = keepID ?? matches.first?.id
        for activity in matches where activity.id != canonicalID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private static func date(_ value: String?) -> Date? {
        value.flatMap(VietnamTime.date(fromISO8601:))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// Sends a Live Activity token registration with the stored access token.
/// The upload often runs on activation, before the app renewed an access
/// token that expired hours ago: on 401 it renews the session once through
/// APIClient (shared with every other refresh) and retries, instead of
/// leaving the token unregistered until the next launch.
enum LiveActivityTokenUpload {
    static func send(_ request: URLRequest) async throws -> HTTPURLResponse? {
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        guard http.statusCode == 401, KeychainStore.loadRefreshToken() != nil,
              let refreshed = try? await APIClient.shared.refreshSession() else { return http }
        if !refreshed.widgetToken.isEmpty {
            AttendanceWidgetBridge.scheduleConfigure(token: refreshed.widgetToken)
        }
        NotificationCenter.default.post(name: .sukavinaSessionRefreshed, object: refreshed)
        var retry = request
        retry.setValue("Bearer \(refreshed.accessToken)", forHTTPHeaderField: "Authorization")
        let (_, retried) = try await URLSession.shared.data(for: retry)
        return retried as? HTTPURLResponse
    }
}

/// Remembers which Live Activity tokens the server already accepted for the
/// signed-in account, so lifecycle reconciliation does not POST the same
/// token again on every activation. Entries older than a day are re-sent.
enum LiveActivityTokenLedger {
    private static let storageKey = "net.sukavinagroup.live-activity-uploaded-tokens"
    private static let lock = NSLock()
    private static let reassertInterval: TimeInterval = 24 * 60 * 60

    /// `scope` is "start" for push-to-start or the booking id.
    static func key(token: String, scope: String) -> String {
        let account = SessionCache.loadProfile()?.employeeCode ?? ""
        return "\(account)|\(scope)|\(token)"
    }

    /// Uploads in flight: `observe()` and the push-token stream could both
    /// pass a check-then-mark for the same token and POST it twice.
    private static var inFlight = Set<String>()

    /// True when the token must be sent; it is then reserved until
    /// `finishUpload` so a concurrent caller skips it.
    static func beginUpload(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !inFlight.contains(key) else { return false }
        if let uploadedAt = entries()[key],
           Date().timeIntervalSince1970 - uploadedAt <= reassertInterval {
            return false
        }
        inFlight.insert(key)
        return true
    }

    static func finishUpload(_ key: String, succeeded: Bool) {
        lock.lock(); defer { lock.unlock() }
        inFlight.remove(key)
        guard succeeded else { return }
        var values = entries()
        let cutoff = Date().timeIntervalSince1970 - 7 * reassertInterval
        values = values.filter { $0.value > cutoff }
        values[key] = Date().timeIntervalSince1970
        UserDefaults.standard.set(values, forKey: storageKey)
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        inFlight.removeAll()
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    private static func entries() -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: storageKey) as? [String: Double] ?? [:]
    }
}

/// ActivityKit tokens are distinct from ordinary APNs device tokens and are
/// scoped to one Live Activity.  The stream can provide a rotated token, so it
/// remains observed for the lifetime of each active activity.
@available(iOS 17.0, *)
private enum MeetingLiveActivityPushRegistration {
    private static let baseURL = SukavinaServer.api
    private static var observedActivityIDs = Set<String>()
    /// observe(_:) runs from the main thread and from ActivityKit's update
    /// stream; the set is shared.
    private static let observedLock = NSLock()

    static func observe(_ activity: Activity<MeetingLiveActivityAttributes>) {
        // Re-upload the current token whenever lifecycle/session restoration
        // asks us to reconcile. A previous attempt may have happened before
        // the authenticated Keychain session was available.
        if let token = activity.pushToken {
            Task {
                await upload(token: token, bookingID: activity.attributes.bookingID)
            }
        }

        // Only the long-lived async stream needs de-duplication.
        observedLock.lock()
        let isNew = observedActivityIDs.insert(activity.id).inserted
        observedLock.unlock()
        guard isNew else { return }
        Task {
            for await token in activity.pushTokenUpdates {
                await upload(token: token, bookingID: activity.attributes.bookingID)
            }
        }
    }

    private static func upload(token: Data, bookingID: String) async {
        guard !bookingID.isEmpty, let accessToken = KeychainStore.loadToken() else { return }
        let tokenValue = token.map { String(format: "%02x", $0) }.joined()
        guard !tokenValue.isEmpty else { return }
        let registration = LiveActivityTokenLedger.key(token: tokenValue, scope: bookingID)
        guard LiveActivityTokenLedger.beginUpload(registration) else { return }
        var succeeded = false
        defer { LiveActivityTokenLedger.finishUpload(registration, succeeded: succeeded) }

        guard let url = URL(string: "me/meeting-bookings/\(bookingID)/live-activity-token", relativeTo: baseURL) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": tokenValue])
        do {
            let http = try await LiveActivityTokenUpload.send(request)
            guard let http, (200..<300).contains(http.statusCode) else {
                ConnectionDiagnostics.record("Live Activity push token upload was rejected")
                return
            }
            succeeded = true
        } catch {
            ConnectionDiagnostics.record("Live Activity push token upload failed: \(error.localizedDescription)")
        }
    }
}
