import UIKit
import SwiftUI
import Combine
import Security
import UserNotifications
import Network
import LocalAuthentication
import WidgetKit
import AVFoundation
import CoreImage.CIFilterBuiltins
import os

extension Notification.Name {
    static let sukavinaAPNsTokenUpdated = Notification.Name("net.sukavinagroup.apns-token-updated")
    static let sukavinaMeetingChanged = Notification.Name("net.sukavinagroup.meeting-changed")
}

struct APNsNotificationRoute: Equatable {
    let type: String
    let referenceID: String?
}

/// Keeps an APNs tap available while SwiftUI restores a signed-in session.
final class APNsNotificationRouter: ObservableObject {
    @Published private(set) var pendingRoute: APNsNotificationRoute?

    func handle(userInfo: [AnyHashable: Any]) {
        guard let type = userInfo["type"] as? String, !type.isEmpty else { return }
        // Attendance alerts are system-notification-only. Tapping one may open
        // the app, but it must not route the user into the Notifications tab.
        guard type != "attendance_check_in", type != "attendance_check_out" else { return }
        let referenceID =
            (userInfo["requestId"] as? String)
            ?? (userInfo["bookingId"] as? String)
            ?? (userInfo["month"] as? String)
        DispatchQueue.main.async { [weak self] in
            self?.pendingRoute = APNsNotificationRoute(type: type, referenceID: referenceID)
        }
    }

    func consume(_ route: APNsNotificationRoute) {
        guard pendingRoute == route else { return }
        pendingRoute = nil
    }
}

enum APNsRegistration {
    private static let deviceTokenKey = "net.sukavinagroup.apns-device-token"

    static var deviceToken: String? {
        guard let value = UserDefaults.standard.string(forKey: deviceTokenKey), !value.isEmpty else {
            return nil
        }
        return value
    }

    @MainActor
    static func requestAuthorizationAndRegister() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()

        let isAuthorized: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            isAuthorized = true
        case .notDetermined:
            isAuthorized = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        case .denied:
            isAuthorized = false
        @unknown default:
            isAuthorized = false
        }

        guard isAuthorized else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    static func store(deviceToken: Data) {
        let value = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard !value.isEmpty, value != self.deviceToken else { return }
        UserDefaults.standard.set(value, forKey: deviceTokenKey)
        NotificationCenter.default.post(name: .sukavinaAPNsTokenUpdated, object: nil)
    }
}

/// SwiftUI only drives `scenePhase` for apps built on the SwiftUI `App`
/// lifecycle. This app hosts SwiftUI in a UIHostingController, where the value
/// stayed at its default (.background) forever: the AI orb, which pauses
/// unless the scene is active, never moved, and MeetingRoomsView's
/// reload-on-return never ran. This bridge feeds the real application state in.
struct ScenePhaseBridge<Content: View>: View {
    let content: Content
    @State private var phase: ScenePhase

    init(content: Content) {
        self.content = content
        let state = UIApplication.shared.applicationState
        _phase = State(initialValue: state == .active ? .active : (state == .background ? .background : .inactive))
    }

    var body: some View {
        content
            .environment(\.scenePhase, phase)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in phase = .active }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in phase = .inactive }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in phase = .background }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in phase = .inactive }
    }
}

@UIApplicationMain
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var window: UIWindow?
    private let notificationRouter = APNsNotificationRouter()
    private var appContainer: NativeAppContainerViewController?

    /// The one app screen, made the first time a window scene connects
    /// (UIScene lifecycle: required when built with the iOS 27 SDK, where an
    /// app that still makes its window here is stopped at launch).
    func makeAppContainer() -> UIViewController {
        if let appContainer { return appContainer }
        let container = NativeAppContainerViewController(notificationRouter: notificationRouter)
        appContainer = container
        return container
    }

    /// Portrait on iPhone as always; only the shared-screen viewer of an
    /// online meeting turns landscape (`MeetingOrientation`). iPad keeps
    /// every orientation.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MeetingOrientation.mask
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Before anything reads the session: Keychain items outlive an
        // uninstall, so a reinstalled app must not sign the previous user in.
        InstallationGuard.forgetPreviousInstallationIfNeeded()
        // Live Activity actions run in this process: renew through APIClient
        // so they never race the app's own refresh with the same token.
        MeetingLiveActivitySessionRenewal.renewInApp = {
            guard let refreshed = try? await APIClient.shared.refreshSession() else { return nil }
            if !refreshed.widgetToken.isEmpty {
                AttendanceWidgetBridge.scheduleConfigure(token: refreshed.widgetToken)
            }
            NotificationCenter.default.post(name: .sukavinaSessionRefreshed, object: refreshed)
            return refreshed.accessToken
        }
        // Room and news photos (AsyncImage, the iOS 17 room list) load
        // through URLSession.shared. `/api/media` files are immutable for a
        // year; give the shared cache room to keep them across launches
        // instead of the small default, so a photo is downloaded once.
        URLCache.shared = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 96 * 1024 * 1024)
        UIScrollView.appearance().showsVerticalScrollIndicator = false
        UIScrollView.appearance().showsHorizontalScrollIndicator = false
        // SwiftUI may host List in either UIKit class depending on iOS release.
        // Configure both explicitly so no portal page re-enables an indicator.
        UITableView.appearance().showsVerticalScrollIndicator = false
        UITableView.appearance().showsHorizontalScrollIndicator = false
        UICollectionView.appearance().showsVerticalScrollIndicator = false
        UICollectionView.appearance().showsHorizontalScrollIndicator = false
        let tabBarAppearance = UITabBarAppearance()
        tabBarAppearance.configureWithTransparentBackground()
        tabBarAppearance.backgroundColor = .clear
        // iOS 17–18 do not reliably apply SwiftUI's tab-bar material after a
        // screen has extended below the safe area. Keep the material on the
        // native bar itself; unlike an opaque background, this does not add a
        // bottom panel or reserve extra content height.
        if #available(iOS 26.0, *) {
            tabBarAppearance.backgroundEffect = nil
        } else {
            tabBarAppearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
        }
        tabBarAppearance.shadowColor = .clear
        UITabBar.appearance().standardAppearance = tabBarAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabBarAppearance
        UITabBar.appearance().isTranslucent = true
        UNUserNotificationCenter.current().delegate = self
        // The window is made by SceneDelegate when the scene connects.

        // Start ActivityKit observers as early as possible. A push-to-start
        // event may wake the process in the background without ever calling
        // applicationDidBecomeActive, so waiting for the active lifecycle
        // would miss the remotely started activity's update token.
        MeetingLiveActivityManager.restorePushTokenObservers()
        if #available(iOS 17.2, *) {
            MeetingLiveActivityStartRegistration.observe()
        }

        return true
    }

    /// Called by SceneDelegate when the scene becomes active (with scenes,
    /// UIKit no longer calls applicationDidBecomeActive).
    func sceneBecameActive() {
        applicationDidBecomeActive(UIApplication.shared)
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Covers activities that expired while iOS had suspended or
        // terminated the app-side timer.
        MeetingLiveActivityExpiry.removeExpiredActivities()
        MeetingLiveActivityManager.restorePushTokenObservers()
        if #available(iOS 17.2, *) {
            MeetingLiveActivityStartRegistration.observe()
        }
        appContainer?.appBecameActive()
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let activityWork = MeetingLiveActivityManager.start(from: userInfo)
        publishMeetingChangeIfNeeded(userInfo)
        reloadAttendanceWidgetIfNeeded(userInfo)
        let type = userInfo["type"] as? String ?? ""
        let changedSomething = activityWork != nil || type.hasPrefix("meeting_")
            || type == "attendance_check_in" || type == "attendance_check_out"
        // Report only once the Live Activity work is done: iOS may suspend
        // the app right after this handler. Always answering .newData at once
        // also misled iOS's background budget for pushes that changed nothing.
        Task {
            await activityWork?.value
            completionHandler(changedSomething ? .newData : .noData)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        publishMeetingChangeIfNeeded(notification.request.content.userInfo)
        reloadAttendanceWidgetIfNeeded(notification.request.content.userInfo)
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        notificationRouter.handle(userInfo: response.notification.request.content.userInfo)
        publishMeetingChangeIfNeeded(response.notification.request.content.userInfo)
        completionHandler()
    }

    /// "Đã chấm công" push (content-available, so it also arrives with the
    /// app in the background): the widget fetches the new punch right away
    /// instead of waiting for a periodic refresh.
    private func reloadAttendanceWidgetIfNeeded(_ userInfo: [AnyHashable: Any]) {
        guard let type = userInfo["type"] as? String,
              type == "attendance_check_in" || type == "attendance_check_out" else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: AttendanceWidgetBridge.kind)
    }

    private func publishMeetingChangeIfNeeded(_ userInfo: [AnyHashable: Any]) {
        guard let type = userInfo["type"] as? String, type.hasPrefix("meeting_") else { return }
        NotificationCenter.default.post(name: .sukavinaMeetingChanged, object: nil)
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        APNsRegistration.store(deviceToken: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        ConnectionDiagnostics.record("APNs registration failed: \(error.localizedDescription)")
    }
}

/// Keep the lifecycle in UIKit and host one concrete SwiftUI screen at a time.
/// This avoids constructing a large conditional SwiftUI root during the first
/// layout pass on iOS 17 while preserving the native SwiftUI screens.
@MainActor
private final class NativeAppContainerViewController: UIViewController {
    private enum ScreenKind: Equatable {
        case restoring
        case signedOut
        case employee
        case canteen
    }

    private let session = SessionStore()
    private let notificationRouter: APNsNotificationRouter

    #if DEBUG
    /// Screenshots only: "Tạo đơn mới" over whatever is showing (signed out).
    func presentRequestFormPreviewForUITests(kindName: String) {
        RequestFormPreview.present(kindName: kindName, session: session, presenter: OnlineMeetingLauncher.topViewController() ?? self)
    }

    /// Screenshots only: the meeting booking form over whatever is showing (signed out).
    func presentMeetingBookingPreviewForUITests(kindName: String) {
        MeetingBookingPreview.present(kindName: kindName, session: session, presenter: OnlineMeetingLauncher.topViewController() ?? self)
    }

    /// Screenshots only: a meeting-rooms screen with made-up data (signed out).
    func presentMeetingRoomsPreviewForUITests(kindName: String) {
        MeetingRoomsPreview.present(kindName: kindName, session: session, presenter: OnlineMeetingLauncher.topViewController() ?? self)
    }
    #endif
    private let launchLogger = Logger(subsystem: "net.sukavinagroup.user", category: "launch")
    private var stateObservation: AnyCancellable?
    private var profileObservation: AnyCancellable?
    private var errorObservation: AnyCancellable?
    private var offlineNoticeObservation: AnyCancellable?
    private var appearanceObservation: AnyCancellable?
    private var hasStartedRestore = false
    private var host: UIHostingController<AnyView>?
    /// Full-screen "change the default password" step; see updateForcedPasswordChange.
    private var forcedPasswordController: UIViewController?
    /// The session error alert while it is on screen.
    private weak var errorAlert: UIAlertController?
    private var renderedScreenKind: ScreenKind?
    private let launchView = UIView()
    private let launchSpinner = UIActivityIndicatorView(style: .large)
    private let launchTitle = UILabel()
    private let offlineNotice = UILabel()

    init(notificationRouter: APNsNotificationRouter) {
        self.notificationRouter = notificationRouter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureLaunchView()
        // Keep an authentication host ready behind the launch layer. When no
        // saved session exists, dismissing loading therefore needs no SwiftUI
        // host replacement and is immediate on iOS 17 and newer.
        mountRootView(AnyView(
            AuthenticationView()
                .sessionEnvironment(session)
                .environmentObject(notificationRouter)
        ))
        renderedScreenKind = .signedOut
        showLaunchView()
        // A state publication can arrive while UIKit is still finishing the
        // launch-view layout. Deferring host replacement to the next main
        // run-loop turn avoids leaving that launch view above the new host.
        stateObservation = session.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                guard let self else { return }
                self.launchLogger.notice("Observed authentication state: \(self.description(of: state), privacy: .public)")

                // A user can sign in while the app is already active, so
                // applicationDidBecomeActive won't run again. Re-sync the
                // current Push-to-Start token as soon as the authenticated
                // Keychain session exists.
                if state == .signedIn {
                    MeetingLiveActivityManager.restorePushTokenObservers()
                    if #available(iOS 17.2, *) {
                        MeetingLiveActivityStartRegistration.observe()
                    }
                }

                self.installRootView()
                self.updateForcedPasswordChange()
            }
        profileObservation = session.$profile
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.session.state == .signedIn { self.installRootView() }
                self.updateForcedPasswordChange()
            }
        errorObservation = session.$errorMessage.sink { [weak self] message in
            self?.showErrorIfNeeded(message)
        }
        configureOfflineNotice()
        offlineNoticeObservation = session.$connectivityNotice.sink { [weak self] notice in
            guard let self else { return }
            self.renderConnectivityNotice(notice)
            if notice != nil {
                // Root SwiftUI hosts are replaced after session transitions.
                // Keep this UIKit notice above the newly inserted host instead
                // of letting it become visually hidden behind that host.
                self.view.bringSubviewToFront(self.offlineNotice)
            }
        }
        // UserDefaults posts this for every write in the app (several per
        // dashboard refresh). Re-apply only when the appearance key changed.
        appearanceObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in UserDefaults.standard.string(forKey: "sukavina.appearanceMode") }
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyAppearance() }
        applyAppearance()
        // Resolve the first screen synchronously once UIKit has mounted the
        // initial host.  Neither viewDidAppear nor a dispatched first task is
        // allowed to gate the login screen on iOS 17 or iOS 18+.
        beginAsyncRestoreAfterHostMount()
    }

    func appBecameActive() {
        session.appBecameActive()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyAppearance()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateLaunchAppearance()
    }

    private func beginAsyncRestoreAfterHostMount() {
        guard !hasStartedRestore else { return }
        hasStartedRestore = true
        launchLogger.notice("Beginning nonblocking launch restoration")
        session.beginRestore()
    }

    private func installRootView() {
        guard session.state != .restoring else {
            launchLogger.notice("Rendering launch screen")
            showLaunchView()
            return
        }
        // A UIHostingController can keep its first erased AnyView when its
        // root is reassigned during application launch.  Replace the concrete
        // host only when the destination screen changes; this is stable on
        // iOS 17 and iOS 18+ and leaves the in-screen navigation untouched.
        let nextKind = currentScreenKind
        if renderedScreenKind != nextKind {
            launchLogger.notice("Replacing host with \(self.description(of: self.session.state), privacy: .public)")
            renderedScreenKind = nextKind
            if let host {
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
                self.host = nil
            }
            mountRootView(screenForCurrentSession())
        }
        hideLaunchView()
    }

    private func mountRootView(_ rootView: AnyView) {
        // This is the native SwiftUI default for any child scroll container.
        // Screens with their own scroll host also declare this directly.
        let host = UIHostingController(rootView: AnyView(ScenePhaseBridge(content: rootView.scrollIndicators(.hidden))))
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        self.host = host
        if offlineNotice.superview != nil {
            view.bringSubviewToFront(offlineNotice)
        }
    }

    private func configureLaunchView() {
        launchView.translatesAutoresizingMaskIntoConstraints = false
        launchView.backgroundColor = .systemBackground
        launchSpinner.translatesAutoresizingMaskIntoConstraints = false
        launchSpinner.color = .systemRed
        launchTitle.translatesAutoresizingMaskIntoConstraints = false
        launchTitle.text = "S U K A V I N A"
        launchTitle.textColor = .label
        launchTitle.font = .systemFont(ofSize: 13, weight: .medium)
        launchTitle.textAlignment = .center
        view.addSubview(launchView)
        launchView.addSubview(launchSpinner)
        launchView.addSubview(launchTitle)
        NSLayoutConstraint.activate([
            launchView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            launchView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            launchView.topAnchor.constraint(equalTo: view.topAnchor),
            launchView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            launchSpinner.centerXAnchor.constraint(equalTo: launchView.centerXAnchor),
            launchSpinner.centerYAnchor.constraint(equalTo: launchView.centerYAnchor, constant: -22),
            launchTitle.topAnchor.constraint(equalTo: launchSpinner.bottomAnchor, constant: 20),
            launchTitle.centerXAnchor.constraint(equalTo: launchView.centerXAnchor)
        ])
    }

    private func showLaunchView() {
        updateLaunchAppearance()
        launchView.isHidden = false
        view.bringSubviewToFront(launchView)
        launchSpinner.startAnimating()
    }

    private func hideLaunchView() {
        guard !launchView.isHidden else { return }
        launchSpinner.stopAnimating()
        launchView.isHidden = true
    }

    private var currentScreenKind: ScreenKind {
        switch session.state {
        case .restoring:
            return .restoring
        case .signedOut:
            return .signedOut
        case .signedIn:
            return session.profile?.accountType == "CANTEEN" && session.profile?.employeeCode != "DEMO"
                ? .canteen
                : .employee
        }
    }

    private func description(of state: SessionStore.State) -> String {
        switch state {
        case .restoring: return "restoring"
        case .signedOut: return "signedOut"
        case .signedIn: return "signedIn"
        }
    }

    private func screenForCurrentSession() -> AnyView {
        switch session.state {
        case .restoring:
            return AnyView(NativeLaunchView())
        case .signedOut:
            return AnyView(AuthenticationView().sessionEnvironment(session).environmentObject(notificationRouter))
        case .signedIn:
            if session.profile?.accountType == "CANTEEN" && session.profile?.employeeCode != "DEMO" {
                return AnyView(CanteenScannerView().sessionEnvironment(session).environmentObject(notificationRouter))
            }
            // `EmployeePortalView` itself can abort while iOS 17 constructs
            // SwiftUI type metadata, before its in-view fallback is reached.
            // Route iOS 17 through a UIKit tab host so the portal view is not
            // instantiated at launch. iOS 18+ keeps the modern SwiftUI shell.
            if #available(iOS 18.0, *) {
                return AnyView(EmployeePortalView().sessionEnvironment(session).environmentObject(notificationRouter))
            }
            return AnyView(LegacyEmployeePortalUIKitView(session: session, notificationRouter: notificationRouter))
        }
    }

    private func applyAppearance() {
        let rawValue = UserDefaults.standard.string(forKey: "sukavina.appearanceMode")
        let mode = AppAppearanceMode(rawValue: rawValue ?? AppAppearanceMode.system.rawValue) ?? .system
        switch mode {
        case .system:
            view.window?.overrideUserInterfaceStyle = .unspecified
        case .light:
            view.window?.overrideUserInterfaceStyle = .light
        case .dark:
            view.window?.overrideUserInterfaceStyle = .dark
        }
        updateLaunchAppearance(mode: mode)
    }

    private func updateLaunchAppearance(mode: AppAppearanceMode? = nil) {
        let activeMode = mode ?? (AppAppearanceMode(
            rawValue: UserDefaults.standard.string(forKey: "sukavina.appearanceMode") ?? AppAppearanceMode.system.rawValue
        ) ?? .system)
        let isDark: Bool
        switch activeMode {
        case .dark:
            isDark = true
        case .light:
            isDark = false
        case .system:
            isDark = traitCollection.userInterfaceStyle == .dark
        }
        launchView.backgroundColor = isDark
            ? UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
            : .systemBackground
        launchTitle.textColor = isDark ? UIColor(white: 0.82, alpha: 1) : .label
    }

    /// "Mất kết nối internet" on dark grey, "Đã kết nối internet" on
    /// green, announced to VoiceOver; nil hides the banner.
    private func renderConnectivityNotice(_ notice: SessionStore.ConnectivityNotice?) {
        guard let notice else {
            offlineNotice.isHidden = true
            return
        }
        let text: String
        switch notice {
        case .offline:
            text = "Mất kết nối internet"
            offlineNotice.backgroundColor = UIColor(white: 0.11, alpha: 0.96)
        case .restored:
            text = "Đã kết nối internet"
            offlineNotice.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.96)
        }
        offlineNotice.text = "  \(text)  "
        offlineNotice.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func configureOfflineNotice() {
        offlineNotice.translatesAutoresizingMaskIntoConstraints = false
        offlineNotice.text = "  Mất kết nối internet  "
        offlineNotice.textColor = .white
        offlineNotice.font = .systemFont(ofSize: 14, weight: .semibold)
        offlineNotice.backgroundColor = UIColor(white: 0.11, alpha: 0.96)
        offlineNotice.layer.cornerRadius = 18
        offlineNotice.layer.masksToBounds = true
        offlineNotice.isHidden = true
        view.addSubview(offlineNotice)
        NSLayoutConstraint.activate([
            offlineNotice.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            offlineNotice.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            offlineNotice.heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    /// While the account still uses the company default password the server
    /// refuses everything except changing it, so the change form covers the
    /// app (UIKit-presented, outside the large SwiftUI portal bodies) and
    /// closes itself once the refreshed profile no longer requires it.
    private func updateForcedPasswordChange() {
        let required = session.state == .signedIn && session.profile?.mustChangePassword == true
        if required, forcedPasswordController == nil {
            let controller = UIHostingController(rootView: AnyView(
                PasswordChangeView(isForced: true).sessionEnvironment(session)
            ))
            controller.modalPresentationStyle = .fullScreen
            controller.isModalInPresentation = true
            forcedPasswordController = controller
            if let presented = presentedViewController {
                presented.dismiss(animated: false) { [weak self] in self?.present(controller, animated: true) }
            } else {
                present(controller, animated: true)
            }
        } else if !required, let controller = forcedPasswordController {
            forcedPasswordController = nil
            controller.dismiss(animated: true)
        }
    }

    private func showErrorIfNeeded(_ message: String?) {
        guard let message else { return }
        if let errorAlert, errorAlert.presentingViewController != nil {
            // Already on screen: show the latest error in it.
            errorAlert.title = session.errorTitle
            errorAlert.message = message
            return
        }
        // Present over whatever is on screen (a sheet, the forced password
        // form). Skipping the alert while anything was presented lost the
        // error for good.
        var presenter: UIViewController = self
        while let next = presenter.presentedViewController {
            if next.isBeingDismissed || next.isBeingPresented, let coordinator = next.transitionCoordinator {
                // Presenting during a transition fails: wait until the screen
                // has finished appearing or is gone, then present.
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    guard let self else { return }
                    self.showErrorIfNeeded(self.session.errorMessage)
                }
                return
            }
            presenter = next
        }
        // Another alert (from a screen) is up; this error is shown with the
        // next one, as errorMessage stays set until dismissed.
        if presenter is UIAlertController { return }
        let alert = UIAlertController(title: session.errorTitle, message: message, preferredStyle: .alert)
        if session.errorOffersSettings {
            alert.addAction(UIAlertAction(title: "Mở Cài đặt", style: .default) { _ in
                guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(settingsURL)
            })
        }
        alert.addAction(UIAlertAction(title: "Đã hiểu", style: .cancel) { [weak self] _ in
            self?.session.dismissError()
        })
        errorAlert = alert
        presenter.present(alert, animated: true)
    }
}

/// UIScene lifecycle (one window). It only hosts the screen the app
/// delegate owns and forwards "became active"; everything else stays in
/// AppDelegate, so iOS 17 to 27 behave the same.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene,
              let appDelegate = UIApplication.shared.delegate as? AppDelegate else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = appDelegate.makeAppContainer()
        window.makeKeyAndVisible()
        self.window = window
        appDelegate.window = window
        #if DEBUG
        // UI crash walk: open the online meeting screen in preview mode.
        if ProcessInfo.processInfo.arguments.contains("-UITestOnlineMeetingPreview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { OnlineMeetingLauncher.presentPreviewForUITests() }
        }
        // UI tests: the room cards with a made-up online meeting running now.
        if ProcessInfo.processInfo.arguments.contains("-UITestRoomCardPreview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { OnlineMeetingLauncher.presentRoomCardPreviewForUITests() }
        }
        // UI tests: "Điểm danh" and "Mời khách ngoài công ty" with made-up data.
        if ProcessInfo.processInfo.arguments.contains("-UITestAttendancePreview") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { OnlineMeetingLauncher.presentAttendancePreviewForUITests() }
        }
        // Screenshots: "Tạo đơn mới" with one request type (ios-request-forms.yml).
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-UITestRequestFormPreview"), index + 1 < arguments.count {
            let kindName = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                (window.rootViewController as? NativeAppContainerViewController)?.presentRequestFormPreviewForUITests(kindName: kindName)
            }
        }
        // Screenshots: the meeting booking form (ios-request-forms.yml, screens: booking).
        if let index = arguments.firstIndex(of: "-UITestMeetingBookingPreview"), index + 1 < arguments.count {
            let kindName = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                (window.rootViewController as? NativeAppContainerViewController)?.presentMeetingBookingPreviewForUITests(kindName: kindName)
            }
        }
        // Screenshots: the meeting-rooms screens (ios-request-forms.yml, screens: rooms).
        if let index = arguments.firstIndex(of: "-UITestMeetingRoomsPreview"), index + 1 < arguments.count {
            let kindName = arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                (window.rootViewController as? NativeAppContainerViewController)?.presentMeetingRoomsPreviewForUITests(kindName: kindName)
            }
        }
        #endif
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        (UIApplication.shared.delegate as? AppDelegate)?.sceneBecameActive()
    }
}
