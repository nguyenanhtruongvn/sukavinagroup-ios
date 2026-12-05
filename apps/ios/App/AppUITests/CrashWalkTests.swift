import XCTest

/// Read-only crash walk: signs in with the test account from the CI secrets,
/// opens every tab, sheet, form and picker, taps the buttons that only switch
/// or open something, and closes again. It never taps a control that sends or
/// changes data (send, confirm, approve, cancel a request, order a meal,
/// change password, sign out, delete). After every step the app must still
/// be running; each step keeps a screenshot.
final class CrashWalkTests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0

    /// Labels this walk must never tap, even if a lookup would match them.
    private let forbidden = [
        "Gửi đơn", "Gửi", "Xác nhận", "Duyệt", "Hủy đơn", "Hủy lịch", "Bỏ lịch", "Kết thúc", "Tiếp tục họp",
        "Đổi mật khẩu", "Đăng xuất", "Yêu cầu xóa tài khoản", "Xóa vĩnh viễn", "Xóa tất cả", "Xóa",
        "Món nước", "Món chay", "Món thường", "Tăng ca", "Đặt món", "Quét mã nhận món", "Hoàn tất", "Tiếp tục đặt",
        // Joining an online meeting connects and turns on camera and micro.
        "Tham gia họp trực tuyến", "Tham gia ngay", "Rời họp", "Chia sẻ màn hình", "Giơ tay", "Hạ tay", "Tắt mic tất cả", "Tắt mic", "Mời ra",
        // "Mời thêm người" opens a picker; its send button is never tapped.
        "Gửi lời mời",
        // A real guest link is created on the server (tapped only in the
        // made-up previews below); moderation and reconnecting change things.
        // (The lobby's "Cho vào" / "Từ chối" only exist inside a meeting, which
        // the signed-in walk never joins; "Từ chối" is also a request filter.)
        "Mời khách ngoài công ty", "Kết thúc cho mọi người",
        "Giao quyền đồng chủ trì", "Thu hồi quyền đồng chủ trì", "Kết nối lại",
    ]

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // System permission prompts (notifications, Face ID) must not block the walk.
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for title in ["Allow", "Cho phép", "OK", "Don’t Allow", "Không cho phép", "Not Now", "Để sau"] {
                let button = alert.buttons[title]
                if button.exists { button.tap(); return true }
            }
            return false
        }
    }

    func testOpenEveryScreenWithoutSending() throws {
        app.launch()
        signInIfNeeded()
        pause(4) // let the sign-in transition finish before touching the tabs
        check("signed in")

        home()
        requests()
        meetings()
        notifications()
        account()
        rotationAndBackground()
    }

    /// "Họp trực tuyến" meeting screen in its debug-only preview (no
    /// connection, no camera or micro, no sign-in): opens chat, the "Thêm"
    /// menu, people, devices and reactions, then closes them.
    func testOnlineMeetingScreenPreview() throws {
        app.launchArguments += ["-UITestOnlineMeetingPreview"]
        app.launch()
        pause(5)
        // The pre-join screen first (the preview never opens the camera).
        check("Họp trực tuyến: trước khi vào họp")
        if tapIfPresent("Micro", exactButtonOnly: true) { check("Họp trực tuyến: micro tắt") }
        if tapIfPresent("Camera", exactButtonOnly: true) { check("Họp trực tuyến: camera tắt") }
        _ = tapIfPresent("Vào họp", exactButtonOnly: true)
        pause(1)
        check("Họp trực tuyến: preview")
        if tapIfPresent("Chat") {
            check("Họp trực tuyến: chat")
            close()
            check("Họp trực tuyến: chat closed")
        }
        if tapIfPresent("Người tham gia") {
            check("Họp trực tuyến: Người tham gia")
            close()
        }
        if tapIfPresent("Thêm") {
            check("Họp trực tuyến: Thêm")
            if tapIfPresent("Mọi người") {
                check("Họp trực tuyến: Mọi người")
                close()
            }
        }
        // "Ngồi cùng phòng" only mutes this device (no meeting in the
        // preview): on, then off again.
        if tapIfPresent("Thêm"), tapIfPresent("Ngồi cùng phòng") {
            check("Họp trực tuyến: Ngồi cùng phòng bật")
            if tapIfPresent("Thêm"), tapIfPresent("Ngồi cùng phòng") {
                check("Họp trực tuyến: Ngồi cùng phòng tắt")
            }
        }
        // Everyone may invite and share the link (made-up data in the preview).
        if tapIfPresent("Thêm"), tapIfPresent("Mời thêm người") {
            check("Họp trực tuyến: Mời thêm người")
            closeInvitePicker()
            check("Họp trực tuyến: Mời thêm người closed")
        }
        if tapIfPresent("Thêm"), tapIfPresent("Chia sẻ link") {
            check("Họp trực tuyến: Chia sẻ link")
            closeShareSheet()
            check("Họp trực tuyến: Chia sẻ link closed")
        }
        if tapIfPresent("Thêm"), tapIfPresent("Thiết bị") {
            check("Họp trực tuyến: Thiết bị")
            close()
        }
        if tapIfPresent("Thêm"), tapIfPresent("Cảm xúc") {
            check("Họp trực tuyến: Cảm xúc")
            if tapIfPresent("👍") { check("Họp trực tuyến: 👍") }
        }
        // The made-up guest link (no server in the preview).
        if tapIfPresent("Thêm"), tapIfPresent("Mời khách ngoài công ty", allowForbiddenPrefix: true) {
            check("Họp trực tuyến: Mời khách ngoài công ty")
            closeShareSheet()
            check("Họp trực tuyến: Mời khách ngoài công ty closed")
        }
        // A person's actions in the list (opened, then "Hủy").
        if tapIfPresent("Người tham gia") {
            check("Họp trực tuyến: Người tham gia (hành động)")
            let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "Người tham gia: ")).firstMatch
            if tapSafely(row) {
                pause(1.5)
                check("Họp trực tuyến: hành động của một người")
                _ = tapIfPresent("Hủy", exactButtonOnly: true)
            }
            close()
        }
        // Chat open, then its micro switch (the sheet covers the buttons).
        if tapIfPresent("Chat") {
            if tapSafely(app.buttons["Micro trong trò chuyện"].firstMatch) { pause(1); check("Họp trực tuyến: micro trong chat") }
            close()
        }
        check("Họp trực tuyến: done")
    }

    /// Made-up guests knocking, a pinned tile, the shared screen full screen
    /// and a lost connection, in the meeting preview (no sign-in, no server).
    func testOnlineMeetingProPreview() throws {
        app.launchArguments += [
            "-UITestOnlineMeetingPreview", "-UITestMeetingAutoJoin", "-UITestMeetingPeople", "4",
            "-UITestMeetingShare", "-UITestMeetingLobby", "-UITestMeetingDisconnect",
        ]
        app.launch()
        pause(6)
        check("Họp trực tuyến: khách gõ cửa")
        // The disconnect comes after 3 s: the reason and "Kết nối lại".
        check("Họp trực tuyến: mất kết nối")
        if tapIfPresent("Kết nối lại", exactButtonOnly: true, allowForbiddenPrefix: true) {
            pause(2)
            check("Họp trực tuyến: kết nối lại")
        }
        if tapIfPresent("Xem", exactButtonOnly: true) {
            check("Họp trực tuyến: Phòng chờ")
            close()
        }
        if tapIfPresent("Xem toàn màn hình", exactButtonOnly: true) {
            check("Họp trực tuyến: màn hình chia sẻ toàn màn hình")
            if tapIfPresent("Xoay màn hình", exactButtonOnly: true) { pause(1.5); check("Họp trực tuyến: xoay ngang") }
            if tapIfPresent("Xoay màn hình", exactButtonOnly: true) { pause(1.5) }
            close()
            check("Họp trực tuyến: màn hình chia sẻ closed")
        }
        check("Họp trực tuyến: pro done")
    }

    /// "Điểm danh" and "Mời khách ngoài công ty" of meeting details with
    /// made-up data (no sign-in, no server).
    func testMeetingAttendancePreview() throws {
        app.launchArguments += ["-UITestAttendancePreview"]
        app.launch()
        pause(5)
        check("Điểm danh: preview")
        if tapIfPresent("Mời khách ngoài công ty", allowForbiddenPrefix: true) {
            check("Điểm danh: Mời khách ngoài công ty")
            closeShareSheet()
        }
        app.swipeUp()
        check("Điểm danh: done")
    }

    // MARK: - Screens

    private func home() {
        openTab("Trang chủ")
        if tapIfPresent("Bảng công") {
            check("Bảng công")
            if let month = firstStaticText(containing: "Tháng "), tapSafely(month) { pause(2.5); check("Bảng công: a month"); goBack() }
            goBack()
        }
        openTab("Trang chủ")
        if tapIfPresent("Chấm công hôm nay") {
            check("Chấm công hôm nay")
            _ = tapIfPresent("Tháng trước"); check("Chấm công: previous month")
            _ = tapIfPresent("Tháng sau"); check("Chấm công: next month")
            goBack()
        }
        openTab("Trang chủ")
        if tapIfPresent("Thực đơn hôm nay") {
            check("Thực đơn hôm nay")
            app.swipeUp(); check("Thực đơn: scroll")
            close()
        }
        openTab("Trang chủ")
        if tapIfPresent("Trợ lý AI") {
            check("Trợ lý AI: open (nothing sent)")
            close()
        }
        check("Trang chủ: back")
    }

    private func requests() {
        openTab("Đơn từ")
        for filter in ["Chờ duyệt", "Đã duyệt", "Từ chối", "Đã hủy", "Tất cả"] {
            if tapIfPresent(filter, exactButtonOnly: true) { check("Đơn từ: filter \(filter)") }
        }
        app.swipeUp(); check("Đơn từ: scroll")
        app.swipeDown()
        if tapIfPresent("Tạo đơn mới") {
            check("Tạo đơn mới: open")
            for kind in ["Xin nghỉ", "Công tác", "Đi trễ", "Về sớm", "Làm thêm giờ", "Làm chủ nhật", "Làm ca đêm", "Ra cổng", "Xác nhận giờ công"] {
                if chooseKind(kind) {
                    check("Tạo đơn mới: \(kind)")
                    if kind == "Công tác" {
                        for vehicle in ["Grab", "Xe công ty", "Xe cá nhân"] where tapIfPresent(vehicle) { check("Công tác: \(vehicle)") }
                    }
                }
            }
            breakWheels("Làm chủ nhật")
            nightStart()
            breakWheels("Làm ca đêm")
            if tapIfPresent("Tạo đơn cho") {
                check("Tạo đơn cho: picker")
                // Picker by team (many people): search, open a team; nothing chosen or sent.
                if tapSafely(app.textFields["Tìm tên hoặc mã nhân viên"].firstMatch) { pause(1); check("Tạo đơn cho: search") }
                if tapSafely(app.buttons["team-header"].firstMatch) { pause(1); check("Tạo đơn cho: team opened") }
                close()
            }
            app.swipeUp(); check("Tạo đơn mới: scroll")
            close()
            check("Tạo đơn mới: closed")
        }
    }

    /// Làm chủ nhật and (since 2026-12-05) Làm ca đêm: "Nghỉ giữa ca" opens
    /// its wheels (as Thời lượng) and closes again; nothing is chosen or sent.
    private func breakWheels(_ kind: String) {
        guard chooseKind(kind) else { return }
        let field = app.buttons["Nghỉ giữa ca"].firstMatch
        guard field.waitForExistence(timeout: 3) else {
            print("WALK: no Nghỉ giữa ca field on \(kind)")
            return
        }
        let scrolled = !onScreen(field)
        if scrolled {
            app.swipeUp(); pause(1.5)
        }
        guard onScreen(field) else { print("WALK: Nghỉ giữa ca not on screen on \(kind)"); return }
        let point = CGPoint(x: field.frame.midX, y: field.frame.midY)
        check("\(kind): Nghỉ giữa ca")
        guard tapSafely(field) else { return }
        pause(1.5)
        check("\(kind): Nghỉ giữa ca wheels open")
        // Close the popover with a tap on the field again: the popover sits
        // beside it, and a tap outside a popover only closes it.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        pause(1.5)
        check("\(kind): Nghỉ giữa ca wheels closed")
        // Back to the top for "Tạo đơn cho" (only if scrolled: a swipe down
        // at the top would pull the sheet).
        if scrolled { app.swipeDown(); pause(1) }
    }

    /// Làm ca đêm: Bắt đầu's time opens its wheels and closes again; nothing
    /// is chosen or sent ("Kết thúc" is never tapped: it is on the
    /// forbidden list).
    private func nightStart() {
        guard chooseKind("Làm ca đêm") else { return }
        check("Làm ca đêm: form")
        let field = app.buttons["Bắt đầu, giờ"].firstMatch
        guard field.waitForExistence(timeout: 3) else {
            print("WALK: no Bắt đầu time on Làm ca đêm")
            return
        }
        let scrolled = !onScreen(field)
        if scrolled {
            app.swipeUp(); pause(1.5)
        }
        guard onScreen(field) else { print("WALK: Làm ca đêm Bắt đầu not on screen"); return }
        let point = CGPoint(x: field.frame.midX, y: field.frame.midY)
        guard tapSafely(field) else { return }
        pause(1.5)
        check("Làm ca đêm: Bắt đầu wheels open")
        // Closed with a tap on the field again, as Nghỉ giữa ca.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        pause(1.5)
        check("Làm ca đêm: Bắt đầu wheels closed")
        if scrolled { app.swipeDown(); pause(1) }
    }

    /// "Loại đơn": the card ("Loại đơn: <kind>. Chạm để đổi loại đơn") opens
    /// "Chọn loại đơn"; a tile picks the kind and closes the sheet (the chosen
    /// one, "<kind>, đang chọn", only closes it). Then the card must show it.
    /// Only switches the form: nothing is sent.
    private func chooseKind(_ title: String) -> Bool {
        precondition(title == "Xác nhận giờ công" || !forbidden.contains(where: { title == $0 || title.hasPrefix($0 + " ") }), "Refusing to tap \(title)")
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Loại đơn:")).firstMatch
        guard card.waitForExistence(timeout: 3), tapSafely(card) else {
            print("WALK: no Loại đơn card")
            return false
        }
        pause(1.5)
        guard app.staticTexts["Chọn loại đơn"].waitForExistence(timeout: 3) else {
            print("WALK: Chọn loại đơn sheet did not open")
            return false
        }
        check("Chọn loại đơn: open (for \(title))")
        guard tapSafely(app.buttons[title].firstMatch) || tapSafely(app.buttons["\(title), đang chọn"].firstMatch) else {
            print("WALK: not found kind tile '\(title)'")
            app.swipeDown(); pause(1.5)
            return false
        }
        pause(1.5)
        let shown = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Loại đơn: \(title).")).firstMatch
        guard shown.waitForExistence(timeout: 3), !app.staticTexts["Chọn loại đơn"].exists else {
            print("WALK: Loại đơn card does not show '\(title)' or the sheet stayed open")
            return false
        }
        return true
    }

    /// The element's centre is inside the app's frame now.
    private func onScreen(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        guard !frame.isEmpty, frame.minX.isFinite, frame.minY.isFinite else { return false }
        return app.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func meetings() {
        openTab("Phòng họp")
        for day in ["Ngày mai", "Hôm nay"] where tapIfPresent(day) { check("Phòng họp: \(day)") }
        if tapIfPresent("Lịch của tôi") {
            check("Phòng họp: Lịch của tôi")
            meetingDetail()
            dismissOverlays(); check("Lịch của tôi: closed")
        }
        if tapIfPresent("Xem lịch") { check("Phòng họp: timeline"); close() }
        if tapIfPresent("Đặt phòng") {
            check("Đặt phòng: form")
            for duration in ["15 phút", "45 phút", "1 giờ", "30 phút"] where tapIfPresent(duration) { check("Đặt phòng: \(duration)") }
            app.swipeUp(); check("Đặt phòng: scroll")
            close()
            check("Đặt phòng: closed")
        }
        // "Họp trực tuyến": its booking form opens and closes like a room's.
        if tapIfPresent("Đặt lịch họp") {
            check("Họp trực tuyến: form")
            app.swipeUp(); check("Họp trực tuyến: scroll")
            close()
            check("Họp trực tuyến: closed")
        }
    }

    /// The first meeting in "Lịch của tôi": its details, and for an online
    /// meeting "Mời thêm người" (picker opened and closed, nobody invited)
    /// and "Chia sẻ link" (share sheet opened and closed). Nothing is sent.
    private func meetingDetail() {
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Xem chi tiết cuộc họp")).firstMatch
        guard tapSafely(card) else { print("WALK: no meeting in Lịch của tôi"); return }
        pause(3)
        check("Lịch của tôi: chi tiết cuộc họp")
        app.swipeUp(); pause(1)
        check("Chi tiết cuộc họp: scroll")
        if tapIfPresent("Mời thêm người", exactButtonOnly: true) {
            check("Chi tiết cuộc họp: Mời thêm người")
            closeInvitePicker()
            check("Chi tiết cuộc họp: Mời thêm người closed")
        }
        if tapIfPresent("Chia sẻ link", exactButtonOnly: true) {
            check("Chi tiết cuộc họp: Chia sẻ link")
            closeShareSheet()
            check("Chi tiết cuộc họp: Chia sẻ link closed")
        }
        // Back to "Lịch của tôi" (the details' own "Đóng").
        close()
        check("Chi tiết cuộc họp: closed")
    }

    private func notifications() {
        openTab("Thông báo")
        for title in ["Chúc mừng năm mới", "Chúc mừng Giáng sinh", "Chúc mừng sinh nhật"] {
            guard let row = firstStaticText(containing: title), tapSafely(row) else { continue }
            pause(3)
            check("Thẻ chúc: \(title)")
            // Close by tapping outside the card.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap(); pause(1.5)
            check("Thẻ chúc: closed")
        }
        app.swipeUp(); check("Thông báo: scroll")
    }

    private func account() {
        openTab("Tài khoản")
        for mode in ["Tối", "Sáng", "Hệ thống"] where tapIfPresent(mode, exactButtonOnly: true) { check("Giao diện: \(mode)") }
        app.swipeUp()
        for page in ["Chính sách quyền riêng tư", "Hỗ trợ người dùng", "Hướng dẫn xóa tài khoản"] {
            if tapIfPresent(page, allowForbiddenPrefix: true) {
                check("Tài khoản: \(page)")
                goBack()
                openTab("Tài khoản"); app.swipeUp()
            }
        }
        check("Tài khoản: done")
    }

    private func rotationAndBackground() {
        XCUIDevice.shared.orientation = .landscapeLeft; pause(2); check("landscape")
        for tab in ["Trang chủ", "Đơn từ", "Phòng họp", "Thông báo", "Tài khoản"] { openTab(tab) }
        XCUIDevice.shared.orientation = .portrait; pause(2); check("portrait")
        XCUIDevice.shared.press(.home); pause(2)
        app.activate(); pause(3); check("back from background")
    }

    // MARK: - Helpers

    private func signInIfNeeded() {
        let code = app.textFields["MSNV"]
        let tabs = app.tabBars.firstMatch
        // The first launch on a fresh simulator can take a while: wait for
        // either the sign-in form or the signed-in tabs.
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline && !code.exists && !tabs.exists { pause(1) }
        guard code.exists else {
            XCTAssertTrue(tabs.exists, "Neither the sign-in form nor the tabs appeared within 90 s.")
            return
        }
        let env = ProcessInfo.processInfo.environment
        guard let employee = env["SUKAVINA_TEST_EMPLOYEE_CODE"], !employee.isEmpty,
              let password = env["SUKAVINA_TEST_PASSWORD"], !password.isEmpty else {
            XCTFail("Test account secrets are missing (SUKAVINA_TEST_EMPLOYEE_CODE / SUKAVINA_TEST_PASSWORD).")
            return
        }
        code.tap(); code.typeText(employee)
        let secure = app.secureTextFields["Mật khẩu"]
        let field = secure.exists ? secure : app.textFields["Mật khẩu"]
        field.tap(); field.typeText(password)
        app.buttons["Đăng nhập"].firstMatch.tap()
        let home = app.tabBars.buttons["Trang chủ"]
        if !home.waitForExistence(timeout: 30) {
            app.tap() // let an interruption monitor handle a pending system alert
        }
        XCTAssertTrue(home.waitForExistence(timeout: 30), "Did not reach the home screen after signing in (wrong password or a forced password change?).")
    }

    private func openTab(_ name: String) {
        dismissOverlays()
        for _ in 0..<15 {
            if tapSafely(app.tabBars.buttons[name].firstMatch) || tapSafely(app.buttons[name].firstMatch) { break }
            pause(1)
        }
        pause(2)
        check("tab \(name)")
    }

    @discardableResult
    private func tapIfPresent(_ label: String, exactButtonOnly: Bool = false, allowForbiddenPrefix: Bool = false) -> Bool {
        if !allowForbiddenPrefix {
            precondition(!forbidden.contains(where: { label == $0 || label.hasPrefix($0 + " ") }), "Refusing to tap \(label)")
        }
        let candidates: [XCUIElement] = exactButtonOnly
            ? [app.buttons[label], app.segmentedControls.buttons[label]]
            : [app.buttons[label], app.staticTexts[label], app.cells.staticTexts[label], app.otherElements[label]]
        for element in candidates where tapSafely(element.firstMatch) {
            pause(2)
            return true
        }
        // Not found: name what is on screen (short button labels only, no
        // digits, so no personal data reaches the public CI log).
        let visible = app.buttons.allElementsBoundByIndex.prefix(60)
            .map(\.label)
            .filter { !$0.isEmpty && $0.count <= 28 && $0.rangeOfCharacter(from: .decimalDigits) == nil }
        print("WALK: not found '\(label)'; buttons: \(Array(Set(visible)).sorted().joined(separator: ", "))")
        return false
    }

    private func firstStaticText(containing text: String) -> XCUIElement? {
        let match = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        if match.exists { return match }
        let direct = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        return direct.exists ? direct : nil
    }

    /// Closes sheets such as "Lịch của tôi" that would cover the tabs.
    private func dismissOverlays() {
        for _ in 0..<3 {
            let closer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Đóng")).firstMatch
            guard tapSafely(closer) else { return }
            pause(1.2)
        }
    }

    /// Closes a sheet, dialog or pushed screen without sending anything.
    private func close() {
        let closer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Đóng")).firstMatch
        if tapSafely(closer) { pause(1.5); return }
        for title in ["Đóng", "Hủy", "Quay lại", "Close", "Cancel", "Xong"] {
            if tapSafely(app.buttons[title].firstMatch) { pause(1.5); return }
        }
        goBack()
    }

    /// "Mời thêm người": its own "Đóng", not the screen behind it.
    private func closeInvitePicker() {
        let picker = app.navigationBars["Mời thêm người"]
        if tapSafely(picker.buttons["Đóng"].firstMatch) { pause(1.5); return }
        close()
    }

    /// The system share sheet: its close button, else a tap above it.
    private func closeShareSheet() {
        for label in ["Close", "Đóng"] {
            if tapSafely(app.otherElements["ActivityListView"].buttons[label].firstMatch)
                || tapSafely(app.navigationBars["UIActivityContentView"].buttons[label].firstMatch) {
                pause(1.5)
                return
            }
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        pause(1.5)
    }

    private func goBack() {
        if tapSafely(app.navigationBars.buttons.element(boundBy: 0)) || tapSafely(app.buttons["Quay lại"].firstMatch) {
            // went back
        } else {
            app.swipeDown(velocity: .fast)
        }
        pause(1.5)
    }

    /// Taps an element by the centre of its frame if it is on screen now.
    /// Unlike element.tap(), this never fails the test when the element moves
    /// or disappears during a transition, and never scrolls on its own.
    @discardableResult
    private func tapSafely(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        let screen = app.frame
        guard !frame.isEmpty, frame.minX.isFinite, frame.minY.isFinite, screen.intersects(frame) else { return false }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard screen.contains(point) else { return false }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
        return true
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func check(_ name: String) {
        step += 1
        print("WALK: step \(step) \(name)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = String(format: "%02d %@", step, name)
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(app.state, .runningForeground, "App is not running after step \(step): \(name)")
        // Signed out mid-walk (e.g. the same account signed in elsewhere):
        // later steps would only see the sign-in form, so stop here.
        if step > 1 && app.textFields["MSNV"].exists {
            XCTFail("Signed out during the walk at step \(step): \(name). Is the test account used on another device at the same time?")
        }
    }
}
