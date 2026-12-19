import UIKit
import XCTest

/// App-independent crash crawl. It knows nothing about the app under test:
/// it launches the app by bundle identifier, signs in when it finds a
/// password field (and the workflow passed a test account), then explores
/// on its own: every tab, then the buttons and the first rows of each screen
/// it reaches, a few levels deep, going back after each one. After every tap
/// the app must still be running; a crash is recorded with the path that led
/// to it, the app is relaunched and the crawl goes on, and the test fails at
/// the end if anything crashed.
///
/// Read-only by design: it never taps a control whose label looks like it
/// sends, saves, buys, deletes, approves, joins or signs out (`dangerAnywhere`,
/// `dangerAtStart`, plus the app's own words from CRAWL_FORBIDDEN). Besides
/// buttons and rows it turns picker wheels and types a letter into search
/// fields (nothing is sent: a search only reads). Switches, sliders, other
/// text fields, links and unlabelled controls are left alone.
///
/// It also opens the screens the app shows only with a launch argument
/// (debug previews such as `-UITestOnlineMeetingPreview`, read from the
/// app's source by source_map.py) and crawls each of them.
///
/// Settings come from environment variables; xcodebuild passes
/// TEST_RUNNER_<NAME> to the test as <NAME>:
///   CRAWL_BUNDLE_ID        app to test (required)
///   CRAWL_LOGIN_USER       test account, used only if a sign-in form shows;
///   CRAWL_LOGIN_PASSWORD   a sign-in form with no account fails the test
///                          (the app needs one) unless CRAWL_NO_LOGIN=1
///   CRAWL_VARIANTS         launch arguments to crawl too: variants separated
///                          by |, the arguments of one variant by spaces
///   CRAWL_FORBIDDEN        extra labels never to tap, separated by |
///   CRAWL_MAX_STEPS        taps before stopping (default 250)
///   CRAWL_MAX_DEPTH        screens deep from a tab (default 4)
///   CRAWL_MINUTES          time budget (default 30)
///   CRAWL_TABS             only these tabs, separated by | (empty = every tab,
///                          "-" = none: only the launch variants);
///                          a run that tests only what a change touches
///   CRAWL_ROWS_PER_SCREEN  list rows opened per screen (default 2)
///   CRAWL_SCROLL_PAGES     extra pages scrolled on each screen to find
///                          controls further down (default 2)
///
/// Besides crashes it reports hangs (the app still running but not
/// answering XCTest three times in a row) and sign-outs (the sign-in form
/// coming back after a tap).
///
/// On every new screen (and scrolled page) it also checks the display and
/// prints `CRAWL: DISPLAY …` lines, which do not fail the test:
///   - text or a button cut off at the screen edge, outside anything that
///     scrolls (typical on small screens and with large text);
///   - text drawn over other text;
///   - text that can hardly be read: almost no contrast against what is
///     behind it in the screenshot (typical in dark mode).
final class AutoCrawlTests: XCTestCase {

    // MARK: - Words never tapped

    /// Anywhere in a label: destructive or money/account actions.
    static let dangerAnywhere = [
        "xóa", "xoá", "delete", "remove", "đăng xuất", "sign out", "log out", "logout",
        "thanh toán", "pay", "purchase", "chuyển khoản", "chuyển tiền", "reset", "chặn", "block",
    ]

    /// At the start of a label: the verb of an action that sends or changes
    /// something. ("Cài đặt" and "Tóm tắt" stay allowed: the word is not first.)
    static let dangerAtStart = [
        "gửi", "send", "submit", "nộp", "xác nhận", "confirm", "duyệt", "phê duyệt", "approve",
        "từ chối", "reject", "decline", "hủy", "huỷ", "cancel", "lưu", "save", "mua", "buy",
        "đặt", "order", "book", "hoàn tất", "finish", "complete", "kết thúc", "end", "tham gia",
        "join", "vào họp", "gọi", "call", "chia sẻ", "share", "tải lên", "upload", "đăng", "post",
        "publish", "bình luận", "comment", "mời", "invite", "khóa", "khoá", "lock", "rời", "leave",
        "đồng ý", "agree", "accept", "ok", "có", "yes", "tiếp tục", "continue", "cập nhật", "update",
        "gia hạn", "extend", "nạp", "rút", "bật", "tắt", "turn on", "turn off", "quét", "scan",
        "đổi mật khẩu", "change password", "báo cáo", "report", "giơ tay", "hạ tay", "kết nối lại",
    ]

    /// Buttons that close a sheet or go back (used only to get back).
    static let closeWords = ["Đóng", "Close", "Hủy", "Huỷ", "Cancel", "Quay lại", "Back", "Trở về", "Không", "No", "Not Now", "Để sau"]

    static let signInWords = ["đăng nhập", "sign in", "log in", "login", "tiếp tục", "continue"]

    // MARK: - State

    private var app: XCUIApplication!
    private var bundleID = ""
    private var user = ""
    private var password = ""
    private var forbiddenAnywhere: [[String]] = []
    private var forbiddenAtStart: [[String]] = []
    private var maxSteps = 250
    private var maxDepth = 4
    private var rowsPerScreen = 2
    private var scrollPages = 2
    private var hangs: [String] = []
    private var unanswered = 0
    private var lastStep = "(start)"
    private var deadline = Date()

    private var step = 0
    private var exploredScreens = Set<String>()
    private var triedControls = Set<String>()
    private var crashes: [String] = []
    private var skippedLabels = Set<String>()
    private var openedScreens = 0
    /// Signature of the screen after the last tap (saves a snapshot per control).
    private var currentScreen = ""
    /// Each tab gets an equal share of the remaining time.
    private var tabDeadline = Date.distantFuture
    /// Display problems, each reported once (kind + label).
    private var displayIssues: [String] = []
    private var displaySeen = Set<String>()
    /// Tabs to explore (words of each label); empty = every tab.
    private var onlyTabs: [[String]] = []
    /// Faint text under a fixed bottom bar, by page: a real problem only if
    /// the page cannot scroll it out from under the bar.
    private var underBottomBar: [String: [(label: String, note: String)]] = [:]
    /// "-" in CRAWL_TABS: no tab, only the launch variants.
    private var noTabs = false
    private var noLogin = false
    private var variants: [[String]] = []
    private var signedIn = false
    private var signOuts: [String] = []
    /// Launch arguments of the variant being crawled (a relaunch keeps them).
    private var variantArguments: [String] = []
    /// The first screen after launch and sign-in.
    private var homeScreen = ""

    private struct Control {
        let key: String
        let type: XCUIElement.ElementType
        let identifier: String
        let label: String
        let index: Int
        let shown: String
        let isTab: Bool
    }

    // MARK: - Test

    override func setUpWithError() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        bundleID = env["CRAWL_BUNDLE_ID"] ?? ""
        user = env["CRAWL_LOGIN_USER"] ?? ""
        password = env["CRAWL_LOGIN_PASSWORD"] ?? ""
        maxSteps = Int(env["CRAWL_MAX_STEPS"] ?? "") ?? 250
        maxDepth = Int(env["CRAWL_MAX_DEPTH"] ?? "") ?? 4
        rowsPerScreen = Int(env["CRAWL_ROWS_PER_SCREEN"] ?? "") ?? 2
        scrollPages = Int(env["CRAWL_SCROLL_PAGES"] ?? "") ?? 2
        deadline = Date().addingTimeInterval((Double(env["CRAWL_MINUTES"] ?? "") ?? 30) * 60)
        noTabs = (env["CRAWL_TABS"] ?? "").trimmingCharacters(in: .whitespaces) == "-"
        noLogin = env["CRAWL_NO_LOGIN"] == "1"
        variants = (env["CRAWL_VARIANTS"] ?? "").split(separator: "|")
            .map { $0.split(separator: " ").map(String.init) }.filter { !$0.isEmpty }
        onlyTabs = (env["CRAWL_TABS"] ?? "").split(separator: "|")
            .map { Self.words(String($0)) }.filter { !$0.isEmpty }
        let extra = (env["CRAWL_FORBIDDEN"] ?? "")
            .split(whereSeparator: { $0 == "|" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // The app's own words are matched anywhere in a label.
        forbiddenAnywhere = (Self.dangerAnywhere + extra).map(Self.words).filter { !$0.isEmpty }
        forbiddenAtStart = Self.dangerAtStart.map(Self.words).filter { !$0.isEmpty }

        try XCTSkipIf(bundleID.isEmpty, "CRAWL_BUNDLE_ID is not set.")
        app = XCUIApplication(bundleIdentifier: bundleID)
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for title in ["Allow", "Cho phép", "Allow While Using App", "Cho phép khi dùng ứng dụng", "OK",
                          "Don’t Allow", "Không cho phép", "Not Now", "Để sau"] {
                let button = alert.buttons[title]
                if button.exists { button.tap(); return true }
            }
            return false
        }
    }

    func testCrawlEveryScreenWithoutChangingData() throws {
        print("CRAWL: app \(bundleID), up to \(maxSteps) taps, \(maxDepth) screens deep")
        launch()
        try signInIfNeeded()
        homeScreen = signature()
        let screenSize = XCUIApplication(bundleIdentifier: bundleID).windows.firstMatch.frame.size
        print("CRAWL: screen \(Int(screenSize.width))x\(Int(screenSize.height)) points")

        // Launch variants get up to a third of the time (they are short), the tabs the rest.
        let total = deadline.timeIntervalSinceNow
        let variantTime = variants.isEmpty ? 0 : (noTabs ? total : min(total / 3, Double(variants.count) * 180))
        let finalDeadline = deadline
        deadline = Date().addingTimeInterval(total - variantTime)

        var tabs = noTabs ? [] : tabControls()
        if noTabs {
            print("CRAWL: no tab this change touches; only the launch variants")
        } else if !onlyTabs.isEmpty {
            let chosen = tabs.filter { tab in onlyTabs.contains { Self.words(tab.shown) == $0 } }
            // A tab name that no longer matches must not hide the whole app.
            if chosen.isEmpty {
                print("CRAWL: none of the tabs \(tabs.map(\.shown)) is in CRAWL_TABS; crawling every tab")
            } else {
                print("CRAWL: only the tabs this change touches: \(chosen.map(\.shown).joined(separator: ", "))")
                tabs = chosen
            }
        }
        if noTabs {
            // nothing: the variants below
        } else if tabs.isEmpty {
            explore(path: [], depth: 0)
        } else {
            print("CRAWL: tabs \(tabs.map(\.shown).joined(separator: ", "))")
            for (number, tab) in tabs.enumerated() {
                tabDeadline = .distantFuture
                guard withinBudget else { break }
                let share = deadline.timeIntervalSinceNow / Double(tabs.count - number)
                tabDeadline = Date().addingTimeInterval(share)
                backToTabs(tab)
                guard tap(tab, path: []) else { continue }
                explore(path: [tab], depth: 0)
            }
            tabDeadline = .distantFuture
        }
        deadline = finalDeadline
        crawlVariants()
        rotateAndBackground()

        print("CRAWL: done. \(step) taps, \(openedScreens) screens opened, \(exploredScreens.count) distinct screens, \(crashes.count) crash(es), \(hangs.count) hang(s), \(displayIssues.count) display issue(s).")
        if !skippedLabels.isEmpty {
            print("CRAWL: never tapped (safety words): \(skippedLabels.sorted().prefix(80).joined(separator: " · "))")
        }
        for crash in crashes { print("CRAWL: CRASH \(crash)") }
        for hang in hangs { print("CRAWL: HANG \(hang)") }
        for out in signOuts { print("CRAWL: SIGNED OUT \(out)") }
        XCTAssertTrue(signOuts.isEmpty, "The app signed the test account out \(signOuts.count) time(s):\n" + signOuts.joined(separator: "\n"))
        XCTAssertTrue(hangs.isEmpty, "The app stopped answering \(hangs.count) time(s):\n" + hangs.joined(separator: "\n"))
        XCTAssertTrue(crashes.isEmpty, "The app crashed \(crashes.count) time(s):\n" + crashes.joined(separator: "\n"))
    }

    // MARK: - Exploring

    private var withinBudget: Bool { step < maxSteps && Date() < deadline && Date() < tabDeadline }

    private func explore(path: [Control], depth: Int) {
        dismissPrompts()
        let screen = signature()
        var page = screen
        currentScreen = screen
        guard !exploredScreens.contains(screen) else { return }
        exploredScreens.insert(screen)
        checkDisplay(path, page: 0)
        guard depth < maxDepth else { return }

        // The visible part first, then a few pages further down.
        for pageNumber in 0...max(0, scrollPages) {
            if pageNumber > 0 {
                guard withinBudget else { return }
                guard scrollDown(from: page) else {
                    // The end of the page: what is still under the bottom bar stays hidden.
                    if currentScreen == page { reportUnderBottomBar(path, page: pageNumber - 1, key: page) }
                    return
                }
                page = currentScreen
                guard !exploredScreens.contains(page) else { return }
                exploredScreens.insert(page)
                checkDisplay(path, page: pageNumber)
            }
            let controls = screenControls()
            let scrolled = pageNumber > 0 ? " (cuộn \(pageNumber))" : ""
            print("CRAWL: screen \(describe(path))\(scrolled) – \(controls.count) control(s) to try")
            for control in controls where withinBudget {
                // Keyed by the screen's first page: a control seen on two pages is tried once.
                let tried = screen + "#" + control.key
                guard !triedControls.contains(tried) else { continue }
                triedControls.insert(tried)
                // Still on this page? If not (and it cannot be reached again), stop here.
                if currentScreen != page && !returnTo(page, path: path) { return }
                guard tap(control, path: path) else { continue }
                if currentScreen != page {
                    openedScreens += 1
                    explore(path: path + [control], depth: depth + 1)
                    if !returnTo(page, path: path) { return }
                }
            }
            if pageNumber == 0 && withinBudget {
                if currentScreen != page && !returnTo(page, path: path) { return }
                exerciseInputs(path)
            }
        }
    }

    /// Inputs that change only what the screen shows: turn each picker wheel
    /// one step and type a letter into a search field (then clear it). A
    /// crash or hang here is caught like after a tap.
    private func exerciseInputs(_ path: [Control]) {
        let wheels = app.pickerWheels.allElementsBoundByIndex.prefix(4).filter { $0.exists && $0.isHittable }
        for (number, wheel) in wheels.enumerated() where withinBudget {
            step += 1
            let where_ = describe(path) + " › bánh xe chọn \(number + 1)"
            print("CRAWL: step \(step) \(where_)")
            lastStep = "step \(step): \(where_)"
            wheel.swipeUp(velocity: .slow)
            guard checkAfter(where_, path: path) else { return }
        }
        let search = app.searchFields.firstMatch
        if search.exists, search.isHittable, withinBudget {
            step += 1
            let where_ = describe(path) + " › ô tìm kiếm"
            print("CRAWL: step \(step) \(where_)")
            lastStep = "step \(step): \(where_)"
            guard safeTap(search) else { return }
            pause(0.8)
            if app.keyboards.count > 0 {
                search.typeText("a")
                pause(1.5)
                guard checkAfter(where_, path: path) else { return }
                search.typeText(XCUIKeyboardKey.delete.rawValue)
                pause(0.8)
            }
            guard checkAfter(where_, path: path) else { return }
            checkDisplay(path, page: 0)
        }
    }

    /// After an action that is not a tap: still running, still signed in?
    private func checkAfter(_ where_: String, path: [Control]) -> Bool {
        pause(0.8)
        if app.state == .notRunning || app.state == .unknown {
            pause(1)
            if app.state == .notRunning || app.state == .unknown {
                crashes.append("after step \(step): \(where_)")
                print("CRAWL: !!! the app stopped after step \(step): \(where_)")
                launch()
                try? signInIfNeeded()
                currentScreen = signature()
                return false
            }
        }
        noteSignOut(where_)
        currentScreen = signature()
        return true
    }

    /// The sign-in form back on screen after the crawl had signed in: the app
    /// lost the session (a real bug for users). Signs in again and goes on.
    private func noteSignOut(_ where_: String) {
        guard signedIn, app.secureTextFields.firstMatch.exists, app.tabBars.count == 0 else { return }
        let signIn = app.buttons.allElementsBoundByIndex.contains { button in
            button.exists && Self.signInWords.map(Self.words).contains(Self.words(button.label))
        }
        guard signIn else { return }
        signOuts.append("after step \(step): \(where_)")
        print("CRAWL: !!! signed out after step \(step): \(where_)")
        signedIn = false
        try? signInIfNeeded()
    }

    // MARK: - Launch variants

    /// Opens each screen the app shows only with a launch argument and crawls
    /// it like a tab, with an equal share of the time left.
    private func crawlVariants() {
        guard !variants.isEmpty else { return }
        let home = homeScreen
        for (number, arguments) in variants.enumerated() {
            guard step < maxSteps, Date() < deadline else { break }
            let share = deadline.timeIntervalSinceNow / Double(variants.count - number)
            tabDeadline = Date().addingTimeInterval(share)
            let name = "mở thử " + arguments.joined(separator: " ")
            print("CRAWL: variant \(name)")
            launch(arguments: arguments)
            try? signInIfNeeded()
            pause(2)
            step += 1
            lastStep = "step \(step): \(name)"
            guard checkAfter(name, path: []) else { continue }
            let screen = signature()
            if screen == home || exploredScreens.contains(screen) {
                print("CRAWL: \(name) shows no screen of its own")
                continue
            }
            let marker = Control(key: "variant|\(number)", type: .other, identifier: "", label: name,
                                 index: 0, shown: name, isTab: false)
            variantArguments = arguments
            explore(path: [marker], depth: 1)
            variantArguments = []
        }
        tabDeadline = .distantFuture
        launch()
        try? signInIfNeeded()
    }

    /// Drags the content up by most of a screen. False when nothing moved
    /// (the end of the list, or nothing scrolls).
    private func scrollDown(from page: String) -> Bool {
        if currentScreen != page { return false }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
        from.press(forDuration: 0.05, thenDragTo: to)
        pause(1.2)
        currentScreen = signature()
        return currentScreen != page && currentScreen != "?"
    }

    /// Taps a control and checks the app afterwards. False when it was not
    /// tappable or the app crashed (the app is relaunched then).
    @discardableResult
    private func tap(_ control: Control, path: [Control]) -> Bool {
        dismissPrompts()
        let element = resolve(control)
        guard element.exists, element.isHittable else {
            if control.isTab { print("CRAWL: tab \(control.shown) cannot be tapped (exists: \(element.exists)); on screen: \(visibleButtons())") }
            return false
        }
        step += 1
        let where_ = describe(path + [control])
        print("CRAWL: step \(step) \(where_)")
        lastStep = "step \(step): \(where_)"
        guard safeTap(element) else { return false }
        pause(1.2)
        if app.state == .notRunning || app.state == .unknown {
            pause(1)
            if app.state == .notRunning || app.state == .unknown {
                crashes.append("after step \(step): \(where_)")
                print("CRAWL: !!! the app stopped after step \(step): \(where_)")
                keepScreenshot("crash \(step)")
                launch(arguments: variantArguments)
                try? signInIfNeeded()
                currentScreen = signature()
                return false
            }
        }
        if app.state != .runningForeground {
            // Opened another app (browser, settings, mail): come back.
            app.activate()
            pause(1)
        }
        dismissAlertIfAny()
        noteSignOut(where_)
        keepScreenshot(where_)
        currentScreen = signature()
        return true
    }

    // MARK: - Finding controls

    private func tabControls() -> [Control] {
        guard let root = try? app.snapshot() else { return [] }
        var result: [Control] = []
        var seen: [String: Int] = [:]
        func walk(_ node: XCUIElementSnapshot, inTabBar: Bool) {
            let here = inTabBar || node.elementType == .tabBar
            if here && node.elementType == .button && node.isEnabled {
                let label = node.label
                let base = "tab|\(node.identifier)|\(label)"
                let index = seen[base, default: 0]
                seen[base] = index + 1
                if !label.isEmpty && !isForbidden(label) {
                    result.append(Control(key: base + "|\(index)", type: .button, identifier: node.identifier,
                                          label: label, index: index, shown: label, isTab: true))
                }
                return
            }
            for child in node.children { walk(child, inTabBar: here) }
        }
        walk(root, inTabBar: false)
        return result
    }

    private func screenControls() -> [Control] {
        guard let root = try? app.snapshot() else { return [] }
        let window = root.frame
        var buttons: [Control] = []
        var rows: [Control] = []
        var seen: [String: Int] = [:]

        func firstText(_ node: XCUIElementSnapshot) -> String {
            if node.elementType == .staticText && !node.label.isEmpty { return node.label }
            for child in node.children {
                let text = firstText(child)
                if !text.isEmpty { return text }
            }
            return ""
        }

        func walk(_ node: XCUIElementSnapshot, skip: Bool, inNavBar: Bool) {
            let type = node.elementType
            let skipHere = skip || type == .tabBar || type == .keyboard || type == .statusBar
            let navHere = inNavBar || type == .navigationBar
            if !skipHere && (type == .button || type == .cell || type == .menuItem) {
                let base = "\(type.rawValue)|\(node.identifier)|\(node.label)"
                let index = seen[base, default: 0]
                seen[base] = index + 1
                let shown = node.label.isEmpty ? firstText(node) : node.label
                let frame = node.frame
                let onScreen = frame.width > 4 && frame.height > 4 && window.intersects(frame)
                // Back and close buttons only close: they are how the crawl gets back.
                let isBack = Self.closeWords.contains(where: { $0.caseInsensitiveCompare(node.label) == .orderedSame })
                    || (navHere && node.label.isEmpty == false && index == 0 && node.frame.minX < window.width * 0.25 && node.elementType == .button && Self.isBackLike(node.identifier))
                if node.isEnabled && onScreen && !isBack && !shown.isEmpty {
                    if isForbidden(shown) || isForbidden(node.identifier) {
                        skippedLabels.insert(shown)
                    } else {
                        let control = Control(key: base + "|\(index)", type: type, identifier: node.identifier,
                                              label: node.label, index: index, shown: shown, isTab: false)
                        if type == .cell { rows.append(control) } else { buttons.append(control) }
                    }
                }
                if type == .button { return }
            }
            for child in node.children { walk(child, skip: skipHere, inNavBar: navHere) }
        }
        walk(root, skip: false, inNavBar: false)
        // Buttons first (they switch and open things), then a few rows of each list.
        return Array(buttons.prefix(30)) + Array(rows.prefix(rowsPerScreen))
    }

    private func resolve(_ control: Control) -> XCUIElement {
        if control.isTab {
            // By name only: on iOS 26/27 the tab bar's identifiers and even its
            // element type can change after a relaunch.
            let inBar = app.tabBars.buttons.matching(NSPredicate(format: "label == %@", control.label)).firstMatch
            if inBar.exists { return inBar }
            return app.buttons.matching(NSPredicate(format: "label == %@", control.label)).firstMatch
        }
        return app.descendants(matching: control.type)
            .matching(NSPredicate(format: "identifier == %@ AND label == %@", control.identifier, control.label))
            .element(boundBy: control.index)
    }

    // MARK: - Where am I

    /// What identifies a screen: navigation titles and the first labels on it,
    /// leaving out anything with digits (clocks, counters, dates change).
    private func signature() -> String {
        guard let root = try? app.snapshot() else {
            noteUnanswered()
            return "?"
        }
        unanswered = 0
        let window = root.frame
        var titles: [String] = []
        var texts: [(CGFloat, String)] = []
        var overlays: [String] = []
        func walk(_ node: XCUIElementSnapshot, skip: Bool) {
            let type = node.elementType
            if type == .tabBar || type == .keyboard || type == .statusBar { return }
            if type == .navigationBar { titles.append(node.identifier) }
            if type == .alert || type == .sheet { overlays.append("\(type.rawValue)") }
            // Only what is on screen, so a scrolled page reads as a new page.
            if type == .staticText, !node.label.isEmpty, node.label.count <= 40,
               window.intersects(node.frame),
               node.label.rangeOfCharacter(from: .decimalDigits) == nil {
                texts.append((node.frame.minY, node.label))
            }
            for child in node.children { walk(child, skip: skip) }
        }
        walk(root, skip: false)
        let first = texts.sorted { $0.0 < $1.0 }.prefix(8).map(\.1)
        return (titles + overlays + first).joined(separator: "|")
    }

    /// The app runs but XCTest cannot read its screen: three times in a row
    /// means the main thread is stuck (a hang, as bad as a crash for users).
    private func noteUnanswered() {
        unanswered += 1
        guard unanswered == 3, app.state == .runningForeground else { return }
        hangs.append("after \(lastStep)")
        print("CRAWL: !!! the app does not answer (hang) after \(lastStep)")
    }

    private func returnTo(_ screen: String, path: [Control]) -> Bool {
        defer { currentScreen = signature() }
        for _ in 0..<4 {
            if signature() == screen { return true }
            if dismissAlertIfAny() { continue }
            if closeSomething() { continue }
            break
        }
        if signature() == screen { return true }
        // Lost: start the app again (with the variant's arguments) and replay the path.
        launch(arguments: variantArguments)
        try? signInIfNeeded()
        pause(variantArguments.isEmpty ? 0 : 2)
        for control in path where !control.key.hasPrefix("variant|") {
            let element = resolve(control)
            guard element.waitForExistence(timeout: 6), element.isHittable, safeTap(element) else { return false }
            pause(1.2)
        }
        return signature() == screen
    }

    /// One step back: the navigation back button, a close button, a swipe
    /// down for sheets, a tap outside for menus.
    private func closeSomething() -> Bool {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists, back.isHittable, !isForbidden(back.label) {
            if safeTap(back) { pause(1.2); return true }
        }
        for title in Self.closeWords {
            let button = app.buttons[title].firstMatch
            if button.exists && button.isHittable && safeTap(button) { pause(1.2); return true }
        }
        let before = signature()
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        pause(1.2)
        if signature() != before { return true }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
        pause(1)
        return signature() != before
    }

    @discardableResult
    private func dismissAlertIfAny() -> Bool {
        let alert = app.alerts.firstMatch
        guard alert.exists else { return false }
        print("CRAWL: alert “\(alert.label)”")
        for title in Self.closeWords {
            let button = alert.buttons[title]
            if button.exists { button.tap(); pause(1); return true }
        }
        // A single button only acknowledges.
        if alert.buttons.count == 1 { alert.buttons.element(boundBy: 0).tap(); pause(1); return true }
        return false
    }

    static func isBackLike(_ identifier: String) -> Bool {
        identifier == "BackButton" || identifier.lowercased().contains("back")
    }

    /// Before the next tab: close whatever covers the tab bar, else start again.
    private func backToTabs(_ tab: Control) {
        for _ in 0..<4 {
            let element = resolve(tab)
            if element.exists && element.isHittable { return }
            if !dismissAlertIfAny() && !closeSomething() { break }
        }
        let element = resolve(tab)
        if element.exists && element.isHittable { return }
        print("CRAWL: tab bar covered, starting the app again")
        launch()
        try? signInIfNeeded()
    }

    private static let promptWords = ["Not Now", "Để sau", "Không phải bây giờ", "Lúc khác", "Không bây giờ"]

    private func anyPrompt() -> Bool {
        Self.promptWords.contains { app.buttons[$0].firstMatch.exists }
    }

    /// Labels of the buttons that can be tapped now (for the log).
    private func visibleButtons() -> String {
        app.buttons.allElementsBoundByIndex.prefix(40)
            .filter { $0.exists && $0.isHittable && !$0.label.isEmpty }
            .prefix(15).map(\.label).joined(separator: " · ")
    }

    /// iOS prompts after signing in ("Save Password?") and similar.
    private func dismissPrompts() {
        for _ in 0..<2 {
            var closed = false
            for title in Self.promptWords {
                let button = app.buttons[title].firstMatch
                if button.exists && button.isHittable && safeTap(button) { pause(1.5); closed = true }
            }
            if !closed { return }
        }
    }

    // MARK: - Launch and sign-in

    private func launch(arguments: [String] = []) {
        // A new XCUIApplication each time: the old one may have lost track of
        // the process, and then its launch()/terminate() fail the test with
        // "Failed to terminate <app>:0" (runs 7 and 8) without any crash.
        if step > 0 {
            XCUIDevice.shared.press(.home)
            pause(1)
            app = XCUIApplication(bundleIdentifier: bundleID)
        }
        if !arguments.isEmpty || !app.launchArguments.isEmpty {
            // A variant (or back to normal): the app must start again with them.
            if app.state != .notRunning { XCUIDevice.shared.press(.home); pause(1) }
            app = XCUIApplication(bundleIdentifier: bundleID)
            app.launchArguments = arguments
        }
        app.launch()
        // Wait for the first screen (a fresh simulator can be slow).
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if app.buttons.count + app.staticTexts.count + app.textFields.count > 0 { break }
            pause(1)
        }
        pause(2)
        dismissPrompts()
    }

    private func signInIfNeeded() throws {
        let secure = app.secureTextFields.firstMatch
        guard secure.waitForExistence(timeout: 5) else { return }
        guard !user.isEmpty, !password.isEmpty else {
            if noLogin {
                print("CRAWL: a sign-in form is shown; no test account (CRAWL_NO_LOGIN): crawling the signed-out screens only")
                return
            }
            print("CRAWL: NEEDS LOGIN the app shows a sign-in form and no test account was given")
            XCTFail("App cần đăng nhập: thêm 2 secrets TEST_LOGIN_USER và TEST_LOGIN_PASSWORD (Settings › Secrets and variables › Actions) rồi chạy lại.")
            throw XCTSkip("no test account")
        }
        // The field above the password one takes the user name.
        let fields = app.textFields.allElementsBoundByIndex.filter { $0.exists && $0.frame.minY < secure.frame.minY }
        if let field = fields.last ?? app.textFields.allElementsBoundByIndex.first {
            field.tap(); field.typeText(user)
        }
        secure.tap(); secure.typeText(password)
        let signIn = app.buttons.allElementsBoundByIndex.first { button in
            let label = Self.words(button.label)
            return button.exists && Self.signInWords.map(Self.words).contains(where: { $0 == label })
        }
        if let signIn, signIn.isHittable { signIn.tap() } else { secure.typeText("\n") }
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline && app.secureTextFields.firstMatch.exists { pause(1) }
        if app.secureTextFields.firstMatch.exists {
            app.tap() // a pending system alert
            pause(3)
        }
        XCTAssertFalse(app.secureTextFields.firstMatch.exists, "Still on the sign-in form after signing in (wrong test account?).")
        // iOS may offer to save the password a few seconds later.
        for _ in 0..<8 {
            pause(1)
            if anyPrompt() { dismissPrompts(); break }
        }
        signedIn = true
        print("CRAWL: signed in")
    }

    // MARK: - Display checks

    private struct Box {
        let label: String
        let frame: CGRect
        let type: XCUIElement.ElementType
        /// Child indexes from the root: how close two elements are in the tree.
        let chain: [Int]
        let inScroll: Bool
        /// The nearest scrolling ancestor (its chain), nil when nothing scrolls.
        /// Content scrolling under a fixed bar is normal, not text over text.
        let scroller: [Int]?
        /// The visible part of the scrolling ancestors: text outside it is
        /// scrolled away under a bar, not drawn where its frame says.
        let clip: CGRect
        /// Element types from the root, for the log.
        let ancestry: [XCUIElement.ElementType]
    }

    private static let scrollTypes: Set<XCUIElement.ElementType> = [
        .scrollView, .collectionView, .table, .webView, .picker, .pickerWheel, .tabBar,
    ]

    private func checkDisplay(_ path: [Control], page: Int) {
        guard let root = try? app.snapshot() else { return }
        let window = root.frame
        guard window.width > 0, window.height > 0 else { return }
        var boxes: [Box] = []
        // Fixed bars: content scrolls under them, so text there is not judged.
        var bars: [CGRect] = []
        func walk(_ node: XCUIElementSnapshot, chain: [Int], scroller: [Int]?, clip: CGRect,
                  ancestry: [XCUIElement.ElementType]) {
            let type = node.elementType
            if type == .keyboard || type == .statusBar { return }
            let frame = node.frame
            let hasFrame = frame.width > 0 && frame.height > 0
            if [.navigationBar, .toolbar, .tabBar].contains(type), hasFrame { bars.append(frame) }
            let scroller = Self.scrollTypes.contains(type) ? chain : scroller
            // A scroll view and a list cell show only what is inside them: the
            // pages of a paged view beside the visible one report frames on
            // screen but are not drawn there.
            let clips = (Self.scrollTypes.contains(type) && type != .tabBar) || type == .cell
            let clip = clips && hasFrame ? clip.intersection(frame) : clip
            let label = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if type == .staticText || type == .button, !label.isEmpty,
               frame.width >= 4, frame.height >= 4, window.intersects(frame) {
                boxes.append(Box(label: label, frame: frame, type: type, chain: chain,
                                 inScroll: scroller != nil, scroller: scroller, clip: clip,
                                 ancestry: ancestry))
            }
            for (index, child) in node.children.enumerated() {
                walk(child, chain: chain + [index], scroller: scroller, clip: clip, ancestry: ancestry + [type])
            }
        }
        walk(root, chain: [], scroller: nil, clip: window, ancestry: [])
        // Buttons and text outside every scroll view float over scrolled content.
        let floating = boxes.filter { !$0.inScroll && $0.frame.height < window.height / 2 }.map(\.frame)

        var found: [(kind: String, label: String, note: String)] = []
        let screen = window.insetBy(dx: -2, dy: -2)

        // 1. Cut off at the screen edge where nothing scrolls.
        for box in boxes where !box.inScroll && !screen.contains(box.frame) {
            found.append(("bị cắt ở mép màn hình", box.label, ""))
        }

        // 2. Text over text. Only close relatives in the tree, so a sheet over
        //    the screen behind it does not count.
        let shown = boxes.filter {
            screen.contains($0.frame) && $0.clip.insetBy(dx: -1, dy: -1).contains($0.frame)
        }
        let texts = shown.filter { $0.type == .staticText }
        for a in texts.indices {
            for b in texts.indices where b > a {
                let one = texts[a], two = texts[b]
                guard one.label != two.label, one.scroller == two.scroller else { continue }
                // A row read out as one ("Tăng ca, 8 giờ") holds its own parts.
                let a1 = one.label.lowercased(), a2 = two.label.lowercased()
                guard !a1.contains(a2), !a2.contains(a1) else { continue }
                guard !one.chain.starts(with: two.chain), !two.chain.starts(with: one.chain) else { continue }
                let overlap = one.frame.intersection(two.frame)
                guard !overlap.isNull, overlap.width > 2, overlap.height > 2 else { continue }
                let smaller = min(one.frame.width * one.frame.height, two.frame.width * two.frame.height)
                guard overlap.width * overlap.height > 0.25 * smaller else { continue }
                let shared = zip(one.chain, two.chain).prefix { $0 == $1 }.count
                guard one.chain.count - shared <= 3, two.chain.count - shared <= 3 else { continue }
                found.append(("chữ đè lên chữ", "\(one.label) / \(two.label)", ""))
            }
        }

        // 3. Text that can hardly be read against what is behind it, and
        // 4. text cut short with "…" (XCTest reads the whole text, so only
        //    the pixels show it: three dots at the end of the last line).
        var stuck: [(label: String, note: String)] = []
        defer { underBottomBar[currentScreen] = stuck }
        if let pixels = ScreenPixels(XCUIScreen.main.screenshot().image, points: window.size) {
            for text in texts where text.label.count >= 2 && text.frame.width >= 8 && text.frame.height >= 8 {
                let shade = pixels.contrast(in: text.frame)
                guard shade.ratio < 1.3 else { continue }
                let evidence = String(format: "(tương phản %.2f:1, nền %d, chữ %d)", shade.ratio, shade.background, shade.text)
                // Scrolled under a fixed bar (or the soft edge iOS 26 draws above
                // and below one): fine while the page can scroll it out.
                // A pinned header or footer outside the scroll view (its own
                // buttons and texts mark it) covers its whole row, not only
                // where those controls are: an opaque header has no element.
                let band = floating.map { CGRect(x: window.minX, y: $0.minY, width: window.width, height: $0.height) }
                let cover = (bars + band).first { bar in
                    // (A scroll view that lies inside the bar, like a row of
                    // day chips in a header, is part of the bar: judged.)
                    text.inScroll && bar.insetBy(dx: 0, dy: -24).intersects(text.frame)
                        && !bar.insetBy(dx: -1, dy: -1).contains(text.clip)
                }
                if let cover {
                    print("CRAWL: NOTE faint \"\(text.label.prefix(50))\" \(evidence) under a fixed bar at y \(Int(cover.minY))–\(Int(cover.maxY))")
                    // Stuck only under a bar in the lower half: text scrolled up under
                    // a top header is always there to scroll back to.
                    if cover.midY > window.midY, cover.midY > text.frame.midY { stuck.append((text.label, evidence)) }
                    continue
                }
                guard isUncovered(text) else {
                    print("CRAWL: NOTE faint \"\(text.label.prefix(50))\" \(evidence) is covered (not hittable)")
                    continue
                }
                print("CRAWL: NOTE faint \"\(text.label.prefix(50))\" at \(Self.rect(text.frame)) in \(Self.names(text.ancestry))")
                found.append(("chữ khó đọc", text.label, evidence))
            }
            for box in shown where box.frame.width >= 24 && box.frame.height >= 8 {
                let label = box.label
                guard !label.hasSuffix("…"), !label.hasSuffix("..."), label.count >= 3 else { continue }
                if pixels.endsWithEllipsis(in: box.frame), isUncovered(box) {
                    print("CRAWL: NOTE cut \"\(label.prefix(50))\" at \(Self.rect(box.frame)) in \(Self.names(box.ancestry))")
                    found.append(("chữ bị rút gọn thành …", label, ""))
                }
            }
            // 5. A title drawn beside a control but hidden from XCTest
            //    (VoiceOver reads the control's own name, e.g. "Bắt đầu"
            //    beside its date and time): only the pixels left of the
            //    control show it cut to "…".
            let dotted = shown.filter { $0.label.hasSuffix("…") || $0.label.hasSuffix("...") }
            for box in shown where box.type != .staticText && box.frame.height >= 16 && box.frame.height <= 80 {
                let left = window.minX + 20
                let strip = CGRect(x: left, y: box.frame.minY, width: box.frame.minX - 4 - left, height: box.frame.height)
                guard strip.width >= 40, !dotted.contains(where: { $0.frame.intersects(strip) }) else { continue }
                if pixels.endsWithEllipsis(in: strip) {
                    let label = "chữ bên trái \"\(box.label.prefix(40))\""
                    print("CRAWL: NOTE cut \(label) at \(Self.rect(strip))")
                    found.append(("chữ bị rút gọn thành …", label, ""))
                }
            }
        }

        guard !found.isEmpty else { return }
        let where_ = describe(path) + (page > 0 ? " (cuộn \(page))" : "")
        var any = false
        for issue in found {
            let key = issue.kind + "|" + issue.label
            guard !displaySeen.contains(key) else { continue }
            displaySeen.insert(key)
            any = true
            let line = "\(issue.kind): \"\(issue.label.prefix(70))\" \(issue.note) – \(where_)"
                .replacingOccurrences(of: "\"  –", with: "\" –")
            displayIssues.append(line)
            print("CRAWL: DISPLAY \(line)")
        }
        if any { keepScreenshot("display \(where_)") }
    }

    /// Faint text still under the bottom bar when the page cannot scroll further.
    private func reportUnderBottomBar(_ path: [Control], page: Int, key: String) {
        let where_ = describe(path) + (page > 0 ? " (cuộn \(page))" : "")
        for item in underBottomBar[key] ?? [] {
            let key = "under|" + item.label
            guard !displaySeen.contains(key) else { continue }
            displaySeen.insert(key)
            let line = "bị thanh dưới che, không cuộn ra được: \"\(item.label.prefix(70))\" \(item.note) – \(where_)"
            displayIssues.append(line)
            print("CRAWL: DISPLAY \(line)")
        }
    }

    static func rect(_ frame: CGRect) -> String {
        "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
    }

    /// The element types above an element, for the log ("window › other › cell").
    static func names(_ types: [XCUIElement.ElementType]) -> String {
        let known: [XCUIElement.ElementType: String] = [
            .application: "app", .window: "window", .other: "other", .cell: "cell",
            .collectionView: "collectionView", .scrollView: "scrollView", .table: "table",
            .navigationBar: "navigationBar", .toolbar: "toolbar", .tabBar: "tabBar",
            .button: "button", .staticText: "staticText", .sheet: "sheet", .alert: "alert",
            .textField: "textField", .textView: "textView", .image: "image", .group: "group",
        ]
        return types.suffix(8).map { known[$0] ?? "#\($0.rawValue)" }.joined(separator: " › ")
    }

    /// The text is on top (not under a sheet or another view): XCTest can hit it.
    private func isUncovered(_ box: Box) -> Bool {
        let matches = app.descendants(matching: box.type).matching(NSPredicate(format: "label == %@", box.label))
        for element in matches.allElementsBoundByIndex.prefix(6) {
            let frame = element.frame
            if abs(frame.minX - box.frame.minX) < 1, abs(frame.minY - box.frame.minY) < 1 {
                return element.isHittable
            }
        }
        return false
    }

    // MARK: - Rotation and background

    private func rotateAndBackground() {
        guard app.state == .runningForeground else { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(2)
        XCUIDevice.shared.orientation = .portrait
        pause(2)
        XCUIDevice.shared.press(.home)
        pause(3)
        app.activate()
        pause(3)
        step += 1
        print("CRAWL: step \(step) rotate and background")
        if app.state != .runningForeground {
            crashes.append("after rotating the screen and going to the background")
        }
    }

    // MARK: - Helpers

    private func isForbidden(_ text: String) -> Bool {
        let label = Self.words(text)
        guard !label.isEmpty else { return false }
        for phrase in forbiddenAnywhere where Self.contains(label, phrase) { return true }
        for phrase in forbiddenAtStart where label.starts(with: phrase) { return true }
        return false
    }

    /// Lower case, composed accents, split into words.
    static func words(_ text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        for start in 0...(words.count - phrase.count) where Array(words[start..<start + phrase.count]) == phrase {
            return true
        }
        return false
    }

    private func describe(_ path: [Control]) -> String {
        path.isEmpty ? "(start)" : path.map { String($0.shown.prefix(40)) }.joined(separator: " › ")
    }

    private func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = String(format: "%03d %@", step, name)
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Taps the element's centre by coordinate: if the screen changes between
    /// the check and the tap, this taps empty space instead of failing the test.
    private func safeTap(_ element: XCUIElement) -> Bool {
        let frame = element.frame
        guard frame.width > 0, frame.height > 0 else { return false }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            .tap()
        return true
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}

/// A screenshot's pixels, to measure how well text stands out.
private struct ScreenPixels {
    let width: Int
    let height: Int
    let scale: CGFloat
    let rgba: [UInt8]

    init?(_ image: UIImage, points: CGSize) {
        guard let cg = image.cgImage, points.width > 0 else { return nil }
        let width = cg.width, height = cg.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.scale = CGFloat(width) / points.width
        self.rgba = data
    }

    /// WCAG contrast between the background (the most common shade in the
    /// frame) and the shade furthest from it that covers a few pixels: about 1
    /// when the text has the colour of its background. Thin text in a wide
    /// frame covers well under 1 % of it, so percentiles would miss it.
    struct Shade { let ratio: Double; let background: Int; let text: Int }

    func contrast(in frame: CGRect) -> Shade {
        let x0 = max(0, Int(frame.minX * scale) + 1), x1 = min(width, Int(frame.maxX * scale) - 1)
        let y0 = max(0, Int(frame.minY * scale) + 1), y1 = min(height, Int(frame.maxY * scale) - 1)
        guard x1 > x0, y1 > y0 else { return Shade(ratio: 99, background: 0, text: 0) }
        var histogram = [Int](repeating: 0, count: 256)
        for y in y0..<y1 {
            for x in x0..<x1 { histogram[luma(x, y)] += 1 }
        }
        let count = (x1 - x0) * (y1 - y0)
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 0
        let enough = max(3, count / 1000)
        var text = background
        for value in histogram.indices where histogram[value] >= enough
            && abs(value - background) > abs(text - background) {
            text = value
        }
        func luminance(_ value: Int) -> Double {
            let c = Double(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let lighter = max(luminance(text), luminance(background))
        let darker = min(luminance(text), luminance(background))
        return Shade(ratio: (lighter + 0.05) / (darker + 0.05), background: background, text: text)
    }

    func luma(_ x: Int, _ y: Int) -> Int {
        let i = (y * width + x) * 4
        return (Int(rgba[i]) * 54 + Int(rgba[i + 1]) * 183 + Int(rgba[i + 2]) * 19) >> 8
    }

    /// True when the last line of the text inside the frame ends in "…":
    /// three small, equal, evenly spaced dots on the baseline, after letters.
    func endsWithEllipsis(in frame: CGRect) -> Bool {
        let x0 = max(0, Int(frame.minX * scale)), x1 = min(width, Int(frame.maxX * scale))
        let y0 = max(0, Int(frame.minY * scale)), y1 = min(height, Int(frame.maxY * scale))
        guard x1 - x0 > 12, y1 - y0 > 8 else { return false }
        let shade = contrast(in: frame)
        let threshold = max(24, abs(shade.text - shade.background) / 2)
        guard abs(shade.text - shade.background) >= 24 else { return false }
        let w = x1 - x0, h = y1 - y0
        var ink = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w where abs(luma(x0 + x, y0 + y) - shade.background) >= threshold {
                ink[y * w + x] = true
            }
        }
        // The last line: the lowest run of rows that hold ink.
        var bottom = h - 1
        while bottom >= 0, !(0..<w).contains(where: { ink[bottom * w + $0] }) { bottom -= 1 }
        guard bottom > 0 else { return false }
        var top = bottom
        while top > 0, (0..<w).contains(where: { ink[(top - 1) * w + $0] }) { top -= 1 }
        let line = bottom - top + 1
        guard line >= 6 else { return false }
        // Blobs: runs of columns with ink in that line, with their ink rows.
        var blobs: [(x0: Int, x1: Int, top: Int, bottom: Int)] = []
        var x = 0
        while x < w {
            var low = Int.max, high = Int.min
            for y in top...bottom where ink[y * w + x] { low = min(low, y); high = max(high, y) }
            if low == Int.max { x += 1; continue }
            var end = x, blobLow = low, blobHigh = high
            while end + 1 < w {
                var l = Int.max, hgh = Int.min
                for y in top...bottom where ink[y * w + end + 1] { l = min(l, y); hgh = max(hgh, y) }
                if l == Int.max { break }
                end += 1; blobLow = min(blobLow, l); blobHigh = max(blobHigh, hgh)
            }
            blobs.append((x, end, blobLow, blobHigh))
            x = end + 1
        }
        guard blobs.count >= 4 else { return false }
        let dots = Array(blobs.suffix(3)), before = blobs[blobs.count - 4]
        let size = Double(line)
        for dot in dots {
            let dw = dot.x1 - dot.x0 + 1, dh = dot.bottom - dot.top + 1
            guard Double(dw) <= max(3, size * 0.3), Double(dh) <= max(3, size * 0.3),
                  abs(dw - dh) <= max(2, dw / 2),
                  Double(dot.top - top) >= size * 0.4 else { return false }
        }
        let tops = dots.map(\.top), widths = dots.map { $0.x1 - $0.x0 + 1 }
        guard tops.max()! - tops.min()! <= 2, widths.max()! <= widths.min()! * 2 + 1 else { return false }
        let gap1 = dots[1].x0 - dots[0].x1, gap2 = dots[2].x0 - dots[1].x1
        guard gap1 >= 1, gap2 >= 1, abs(gap1 - gap2) <= 2, gap1 <= widths.max()! * 3 + 2 else { return false }
        // A letter, not another dot, comes before them.
        return before.bottom - before.top + 1 > (dots[0].bottom - dots[0].top + 1) * 2
    }
}
