import XCTest

/// "Họp trực tuyến" on iOS 17 to 27 (workflow ios-meeting-test.yml).
///
/// Simulated tests (`testSimulated…`, no sign-in, no network): the meeting
/// screen in its DEBUG preview (-UITestOnlineMeetingPreview) with made-up
/// colleagues (-UITestMeetingPeople n, -UITestMeetingShare), one test per
/// layout, every screen and control.
///
/// Live test (`testLiveMeeting`, only with SUKAVINA_MEETING_LIVE=1): signs in
/// with the test account, books a real online meeting titled
/// "[Kiểm thử tự động] iOS <version> …" (the server sends its test participant
/// "Người thử (máy)" into such meetings), joins, uses the controls, leaves and
/// ends the meeting so it does not hold one of the allowed concurrent online
/// meetings. HR gets the usual notice and the meeting keeps its minutes and
/// history, as in real use.
///
/// The log names steps and short labels only (public repository); the
/// screenshots stay in the local result bundle.
final class OnlineMeetingTests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0
    /// The live test shows the test account's data: no screen labels in the log.
    private var live = false

    /// Never tapped by these tests: the system screen-share picker would
    /// block, organiser actions are not part of the flow, and nothing outside
    /// the meeting flow may change.
    private let forbidden = [
        "Chia sẻ màn hình", "Dừng chia sẻ màn hình", "Tắt mic tất cả", "Tắt mic", "Mời ra",
        "Hủy lịch", "Bỏ lịch", "Xóa", "Đăng xuất", "Gửi đơn", "Duyệt", "Đặt món", "Đổi mật khẩu", "Gia hạn",
        // "Mời thêm người" is only opened and closed, never sent.
        "Gửi lời mời",
    ]

    private static let liveTitlePrefix = "[Kiểm thử tự động]"
    private static let participantName = "Người thử (máy)"

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for title in ["Allow", "Cho phép", "OK", "Allow While Using App", "Don’t Allow", "Không cho phép", "Not Now", "Để sau"] {
                let button = alert.buttons[title]
                if button.exists { button.tap(); return true }
            }
            return false
        }
    }

    // MARK: - Simulated meeting (no network)

    /// Alone: the pre-join choices, then every control of the meeting.
    func testSimulatedAlone() throws {
        openSimulated(people: 1)
        prejoinToggles()
        joinFromPrejoin()
        expectPeople(1)
        // As production: recording is silent, so no notice on screen.
        expectGone(app.descendants(matching: .any)["Cuộc họp đang được ghi âm"], "recording pill", timeout: 2)
        microAndCamera()
        chat(closeBySwipe: true)
        hand()
        reactions(all: true)
        sameRoom()
        peopleSheet(fromHeader: true)
        invitePicker(fromPeopleSheet: true)
        shareLink(fromPeopleSheet: false)
        devices()
        rotateAndBackground()
        leaveMeeting()
    }

    /// The pre-join screen's close button leaves without joining.
    /// The online room card with your meeting running now: status and
    /// "Tham gia ngay" sit next to the photo, above "Đặt lịch họp" (never
    /// tapped: made-up meeting).
    func testRoomCardLiveMeeting() throws {
        app.launchArguments += ["-UITestRoomCardPreview"]
        app.launch()
        let join = app.buttons["Tham gia ngay"].firstMatch
        expect(join, "Tham gia ngay on the card", timeout: 30)
        let schedule = app.buttons["Đặt lịch họp"].firstMatch
        expect(schedule, "Đặt lịch họp on the card")
        expect(staticText(containing: "Đang diễn ra"), "live status on the card")
        XCTAssertLessThan(join.frame.maxY, schedule.frame.minY, "Join must sit above Đặt lịch họp.")
        XCTAssertGreaterThan(join.frame.minX, schedule.frame.minX + 40, "Join must sit beside the photo, not under it.")
        check("room card live meeting")
    }

    func testSimulatedPrejoinClose() throws {
        openSimulated(people: 1)
        prejoinToggles()
        tap(app.buttons["Đóng"].firstMatch, "Đóng (pre-join)")
        expectGone(app.buttons["Vào họp"], "pre-join closed")
        check("pre-join closed")
    }

    /// Two people: the other person fills the screen, your picture sits in a
    /// corner and can be dragged to another one.
    func testSimulatedTwoPeople() throws {
        openSimulated(people: 2)
        joinFromPrejoin()
        expectPeople(2)
        dragOwnPicture()
        microAndCamera()
        chat(closeBySwipe: false)
        hand()
        reactions(all: false)
        sameRoom()
        peopleSheet(fromHeader: false)
        invitePicker(fromPeopleSheet: false)
        shareLink(fromPeopleSheet: true)
        devices()
        rotateAndBackground()
        leaveMeeting()
    }

    /// Four people: a two-column grid.
    func testSimulatedFourPeopleGrid() throws {
        openSimulated(people: 4)
        joinFromPrejoin()
        expectPeople(4)
        expectTiles(others: 3)
        microAndCamera()
        chat(closeBySwipe: true)
        hand()
        reactions(all: false)
        peopleSheet(fromHeader: true)
        devices()
        rotateAndBackground()
        leaveMeeting()
    }

    /// Seven people: a three-column grid that scrolls.
    func testSimulatedSevenPeopleGrid() throws {
        openSimulated(people: 7)
        joinFromPrejoin()
        expectPeople(7)
        expectTiles(others: 6)
        app.swipeUp(); check("grid scrolled up")
        app.swipeDown(); check("grid scrolled down")
        microAndCamera()
        hand()
        sameRoom()
        peopleSheet(fromHeader: false)
        rotateAndBackground()
        leaveMeeting()
    }

    /// Someone shares their screen: the screen on top, people in a strip.
    func testSimulatedScreenShare() throws {
        openSimulated(people: 3, share: true)
        joinFromPrejoin()
        expectPeople(3)
        expect(staticText(containing: "đang chia sẻ màn hình"), "screen-share name")
        check("screen share")
        microAndCamera()
        chat(closeBySwipe: false)
        hand()
        reactions(all: false)
        peopleSheet(fromHeader: true)
        invitePicker(fromPeopleSheet: false)
        devices()
        rotateAndBackground()
        expect(staticText(containing: "đang chia sẻ màn hình"), "screen share after rotation")
        leaveMeeting()
    }

    // MARK: - Live meeting (real server)

    func testLiveMeeting() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SUKAVINA_MEETING_LIVE"] == "1" else {
            throw XCTSkip("The live meeting test runs only in the meeting workflow.")
        }
        live = true
        // The server books meetings only from 06:00 to 22:00 Vietnam time;
        // leave a margin at the end of the day.
        var vietnam = Calendar(identifier: .gregorian)
        vietnam.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        let now = vietnam.dateComponents([.hour, .minute], from: Date())
        let minutes = (now.hour ?? 0) * 60 + (now.minute ?? 0)
        guard minutes >= 6 * 60 && minutes < 21 * 60 + 45 else {
            print("MEETING: skipped: outside booking hours 06:00–22:00 Vietnam time")
            throw XCTSkip("Outside the server's booking hours (06:00–21:45 Vietnam time for this test).")
        }
        let version = env["SUKAVINA_MEETING_IOS"].flatMap { $0.isEmpty ? nil : $0 }
            ?? String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        let clock = DateFormatter()
        clock.dateFormat = "HHmm"
        clock.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")
        let title = "\(Self.liveTitlePrefix) iOS \(version) \(clock.string(from: Date()))"
        var startBound: Date?
        var ended = false
        // Whatever happens, end the meeting: it would hold one of the online
        // meetings the server allows at the same time.
        addTeardownBlock { [weak self] in
            guard let self, !ended else { return }
            print("MEETING: ending the meeting after a failure")
            self.app.terminate()
            self.app.launch()
            self.signIn()
            if let startBound { self.waitUntil(startBound) }
            _ = self.endMeeting(titled: title)
        }

        app.launch()
        signIn()
        check("signed in")
        openTab("Phòng họp")
        expect(button(containing: "Lịch của tôi"), "rooms tab", timeout: 20)

        // A meeting left over from an earlier run (open now) is joined and
        // ended instead of booking another.
        var meetingTitle = title
        if findOnScreen(button(containing: "Tham gia ngay"), swipes: 3) == nil {
            startBound = book(title: title)
        } else {
            print("MEETING: an earlier test meeting is still open; joining it")
            meetingTitle = Self.liveTitlePrefix
        }

        guard let join = findOnScreen(button(containing: "Tham gia ngay"), swipes: 6, timeout: 30) else {
            return fail("Tham gia ngay not found after booking")
        }
        tap(join, "Tham gia ngay")
        if !app.buttons["Vào họp"].waitForExistence(timeout: 40) {
            // The join was refused: the app says why in an alert or below the button.
            let reason = app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).last ?? "no pre-join screen"
            return fail("could not open the meeting: \(reason.prefix(120))")
        }
        joinFromPrejoin(timeout: 5)
        // Connected: the controls are enabled and the status text is gone.
        expectGone(staticText(containing: "Đang vào cuộc họp"), "connecting", timeout: 40)
        if staticText(containing: "Không vào được cuộc họp").exists { return fail("could not connect to the meeting") }
        check("connected")

        // The server's test participant.
        let people = app.buttons["Người tham gia"]
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline && (people.value as? String) != "2 người" { pause(2) }
        if (people.value as? String) != "2 người" {
            return fail("the test participant did not join within 60 s (people: \(shortValue(people)))")
        }
        expect(app.otherElements[Self.participantName], "test participant tile")
        check("test participant joined")

        microAndCamera(live: true)
        liveChat("Xin chào từ iOS \(version)")
        hand(timeout: 15)
        reactions(all: false)
        sameRoom()
        peopleSheet(fromHeader: true, expectName: Self.participantName)
        devices(live: true)
        leaveMeeting()

        if let startBound { waitUntil(startBound) }
        ended = endMeeting(titled: meetingTitle)
        XCTAssertTrue(ended, "Could not end the meeting from its details.")
    }

    // MARK: - Meeting steps

    private func openSimulated(people: Int, share: Bool = false) {
        app.launchArguments += ["-UITestOnlineMeetingPreview", "-UITestMeetingPeople", String(people)]
        if share { app.launchArguments.append("-UITestMeetingShare") }
        app.launch()
        expect(app.buttons["Vào họp"], "pre-join screen", timeout: 30)
        check("pre-join")
    }

    private func prejoinToggles() {
        for name in ["Micro", "Camera"] {
            let button = app.buttons["\(name) trước khi vào họp"].firstMatch
            tap(button, "\(name) (pre-join) off")
            expectValue(button, "đang tắt", name)
            tap(button, "\(name) (pre-join) on")
            expectValue(button, "đang bật", name)
        }
    }

    private func joinFromPrejoin(timeout: TimeInterval = 15) {
        let join = app.buttons["Vào họp"]
        expect(join, "Vào họp", timeout: timeout)
        tap(join, "Vào họp")
        expect(app.buttons["Rời họp"], "meeting controls", timeout: 30)
        expectGone(join, "pre-join", timeout: 10)
        check("in the meeting")
    }

    private func expectPeople(_ count: Int) {
        let people = app.buttons["Người tham gia"]
        expect(people, "people button")
        XCTAssertEqual(people.value as? String, "\(count) người", "People count")
    }

    private func expectTiles(others: Int) {
        expect(app.otherElements["Hình của bạn"], "own tile")
        let tiles = app.otherElements.matching(identifier: "Hình người tham gia")
        XCTAssertEqual(tiles.count, others, "Tiles of the others")
        check("\(others + 1) tiles")
    }

    /// Micro and camera off and on again. Live, a simulator without camera
    /// or micro input may refuse: its alert is closed and noted.
    private func microAndCamera(live: Bool = false) {
        for name in ["Micro", "Camera"] {
            let button = app.buttons[name].firstMatch
            expect(button, name)
            let before = button.value as? String
            tap(button, "\(name) toggle")
            if closeAlertIfShown("Đã hiểu") {
                print("MEETING: \(name) could not change on this simulator (no input device)")
                check("\(name) unavailable")
                continue
            }
            let flipped = before == "đang bật" ? "đang tắt" : "đang bật"
            expectValue(button, flipped, name, timeout: live ? 10 : 3)
            tap(button, "\(name) toggle back")
            _ = closeAlertIfShown("Đã hiểu")
            expectValue(button, before ?? "", name, timeout: live ? 10 : 3)
        }
    }

    private func chat(closeBySwipe: Bool) {
        let text = "Tin nhắn thử \(step)"
        openChat()
        send(text)
        expect(app.staticTexts[text], "own chat bubble")
        expect(staticText(containing: "Đã nhận: \(text)"), "reply bubble", timeout: 6)
        check("chat reply")
        tap(app.buttons["Đóng"].firstMatch, "Đóng (chat)")
        expectGone(app.navigationBars["Trò chuyện"], "chat closed by Đóng")
        check("chat closed")
        if closeBySwipe {
            openChat()
            // Drag the sheet down by its grabber, above the title bar.
            for _ in 0..<2 where app.navigationBars["Trò chuyện"].exists {
                let bar = app.navigationBars["Trò chuyện"]
                let grabber = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -8))
                grabber.press(forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
                pause(1.5)
            }
            expectGone(app.navigationBars["Trò chuyện"], "chat closed by swipe")
            check("chat closed by swipe")
        }
    }

    private func liveChat(_ text: String) {
        openChat()
        send(text)
        expect(app.staticTexts[text], "sent chat message", timeout: 15)
        check("chat message sent")
        tap(app.buttons["Đóng"].firstMatch, "Đóng (chat)")
        expectGone(app.navigationBars["Trò chuyện"], "chat closed")
    }

    private func openChat() {
        tap(app.buttons["Chat"].firstMatch, "Chat")
        expect(app.navigationBars["Trò chuyện"], "chat sheet")
        check("chat open")
    }

    private static func anyLabel(in snapshot: XCUIElementSnapshot?, _ match: (String) -> Bool) -> Bool {
        guard let snapshot else { return false }
        if match(snapshot.label) { return true }
        return snapshot.children.contains { anyLabel(in: $0, match) }
    }

    private func send(_ text: String) {
        let input = app.textViews["Nội dung tin nhắn"]
        expect(input, "chat input")
        input.tap()
        input.typeText(text)
        tap(app.buttons["Gửi"].firstMatch, "Gửi")
    }

    private func hand(timeout: TimeInterval = 4) {
        tap(app.buttons["Giơ tay"].firstMatch, "Giơ tay")
        expect(app.buttons["Hạ tay"], "hand raised", timeout: timeout)
        check("hand raised")
        tap(app.buttons["Hạ tay"].firstMatch, "Hạ tay")
        expectGone(app.buttons.matching(NSPredicate(format: "label == %@", "Hạ tay")).firstMatch, "hand lowered", timeout: timeout)
        check("hand lowered")
    }

    private func reactions(all: Bool) {
        let emojis = all ? ["👍", "👏", "❤️", "😂", "😮", "🎉"] : ["👍"]
        for emoji in emojis {
            openMore()
            tap(menuItem("Cảm xúc"), "Cảm xúc")
            tap(menuItem(emoji), "reaction")
            // An NSPredicate CONTAINS with an emoji finds nothing on iOS 26+:
            // compare the labels here.
            let deadline = Date().addingTimeInterval(4)
            var shown = false
            while !shown && Date() < deadline {
                // One snapshot of the screen: reading elements one by one
                // raced the bubble fading out ("No matches found for Element").
                shown = Self.anyLabel(in: try? app.snapshot()) { $0.contains(emoji) }
                if !shown { pause(0.4) }
            }
            if !shown { fail("missing: reaction bubble") }
            check("reaction \(emojis.firstIndex(of: emoji)! + 1)")
        }
    }

    /// "Ngồi cùng phòng" on; the micro button then asks, and "Tắt chế độ và
    /// bật micro" turns the mode off and the micro on.
    private func sameRoom() {
        openMore()
        tap(menuItem("Ngồi cùng phòng"), "Ngồi cùng phòng")
        expect(staticText(containing: "Ngồi cùng phòng: micro và loa đang tắt"), "same-room note")
        expectValue(app.buttons["Micro"].firstMatch, "đang tắt", "Micro (same room)", timeout: 10)
        check("same room on")
        tap(app.buttons["Micro"].firstMatch, "Micro (same room)")
        let turnOff = app.alerts.buttons["Tắt chế độ và bật micro"]
        expect(turnOff, "same-room alert")
        check("same-room alert")
        tap(turnOff, "Tắt chế độ và bật micro")
        // Live, a simulator without micro input cannot turn it on: its note.
        _ = closeAlertIfShown("Đã hiểu")
        expectGone(staticText(containing: "Ngồi cùng phòng: micro và loa đang tắt"), "same-room note")
        check("same room off")
    }

    private func peopleSheet(fromHeader: Bool, expectName: String? = nil) {
        if fromHeader {
            tap(app.buttons["Người tham gia"].firstMatch, "Người tham gia")
        } else {
            openMore()
            tap(menuItem("Mọi người"), "Mọi người")
        }
        let sheet = app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH %@", "Người tham gia")).firstMatch
        expect(sheet, "people sheet")
        if let expectName { expect(staticText(containing: expectName), "\(expectName) in the list") }
        check("people sheet")
        tap(app.buttons["Đóng"].firstMatch, "Đóng (people)")
        expectGone(sheet, "people sheet")
    }

    /// "Mời thêm người" (everyone may invite): the picker lists made-up
    /// colleagues, searches, ticks one, then closes. "Gửi lời mời" is never
    /// tapped (in the simulation it would not reach the server anyway).
    private func invitePicker(fromPeopleSheet: Bool) {
        let people = app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH %@", "Người tham gia")).firstMatch
        if fromPeopleSheet {
            tap(app.buttons["Người tham gia"].firstMatch, "Người tham gia")
            expect(people, "people sheet")
            check("people sheet with invite and share")
            tap(app.buttons["Mời thêm người"].firstMatch, "Mời thêm người (people sheet)")
        } else {
            openMore()
            tap(menuItem("Mời thêm người"), "Mời thêm người")
        }
        let picker = app.navigationBars["Mời thêm người"]
        expect(picker, "invite picker")
        expect(app.staticTexts["Lý Gia Bảo"], "made-up colleague in the picker", timeout: 10)
        check("invite picker")
        let search = app.searchFields.firstMatch
        tap(search, "invite search")
        search.typeText("Kỹ thuật")
        expect(app.staticTexts["Mai Xuân Hải"], "search result")
        expectGone(app.staticTexts["Lý Gia Bảo"], "filtered out by the search")
        check("invite search")
        tap(app.staticTexts["Mai Xuân Hải"], "tick a colleague")
        expect(staticText(containing: "Đã chọn 1 người"), "selection count")
        let send = app.buttons["Gửi lời mời"].firstMatch
        expect(send, "Gửi lời mời")
        XCTAssertTrue(send.isEnabled, "Gửi lời mời stays disabled after choosing someone")
        check("invite chosen (not sent)")
        tap(picker.buttons["Đóng"].firstMatch, "Đóng (invite)")
        expectGone(picker, "invite picker")
        if fromPeopleSheet {
            tap(people.buttons["Đóng"].firstMatch, "Đóng (people)")
            expectGone(people, "people sheet")
        }
        check("invite picker closed")
    }

    /// "Chia sẻ link": the system share sheet opens (nothing chosen in it)
    /// and is closed again.
    private func shareLink(fromPeopleSheet: Bool) {
        let people = app.navigationBars.matching(NSPredicate(format: "identifier BEGINSWITH %@", "Người tham gia")).firstMatch
        if fromPeopleSheet {
            tap(app.buttons["Người tham gia"].firstMatch, "Người tham gia")
            expect(people, "people sheet")
            expect(staticText(containing: "Chỉ người được mời"), "share hint")
            tap(app.buttons["Chia sẻ link"].firstMatch, "Chia sẻ link (people sheet)")
        } else {
            openMore()
            tap(menuItem("Chia sẻ link"), "Chia sẻ link")
        }
        guard let sheet = shareSheet() else { return fail("missing: share sheet") }
        check("share sheet")
        closeShareSheet()
        expectGone(sheet, "share sheet", timeout: 10)
        if fromPeopleSheet {
            tap(people.buttons["Đóng"].firstMatch, "Đóng (people)")
            expectGone(people, "people sheet")
        }
        expect(app.buttons["Rời họp"], "meeting after sharing")
        check("share sheet closed")
    }

    /// The system share sheet, which names its parts differently across iOS versions.
    private func shareSheet() -> XCUIElement? {
        let candidates = [
            app.otherElements["ActivityListView"],
            app.navigationBars["UIActivityContentView"],
            app.cells["Copy"], app.buttons["Copy"], app.cells["Sao chép"], app.buttons["Sao chép"],
        ]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let found = candidates.first(where: { $0.firstMatch.exists }) { return found.firstMatch }
            pause(0.5)
        }
        return nil
    }

    private func closeShareSheet() {
        for label in ["Close", "Đóng"] {
            let inSheet = app.otherElements["ActivityListView"].buttons[label].firstMatch
            if inSheet.exists { inSheet.tap(); pause(1.5); return }
            let header = app.navigationBars["UIActivityContentView"].buttons[label].firstMatch
            if header.exists { header.tap(); pause(1.5); return }
        }
        // No close button found: tap above the sheet.
        print("MEETING: closing the share sheet by tapping above it")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        pause(1.5)
    }

    private func devices(live: Bool = false) {
        openMore()
        tap(menuItem("Thiết bị"), "Thiết bị")
        expect(app.navigationBars["Thiết bị"], "devices sheet")
        check("devices")
        let blur = app.switches.firstMatch
        expect(blur, "blur switch")
        let before = blur.value as? String
        tap(blur, "Làm mờ nền")
        pause(1)
        XCTAssertNotEqual(blur.value as? String, before, "Blur switch did not change")
        check("blur changed")
        tap(blur, "Làm mờ nền back")
        pause(1)
        XCTAssertEqual(blur.value as? String, before, "Blur switch did not change back")
        tap(app.buttons["Đổi camera trước / sau"].firstMatch, "Đổi camera")
        // Live, a simulator has no camera to switch: its note is closed.
        if live { _ = closeAlertIfShown("Đã hiểu") }
        check("switch camera")
        tap(app.buttons["Đóng"].firstMatch, "Đóng (devices)")
        expectGone(app.navigationBars["Thiết bị"], "devices sheet")
    }

    private func dragOwnPicture() {
        let own = app.otherElements["Hình của bạn"]
        expect(own, "own picture")
        let screen = app.frame
        let before = own.frame
        let target = app.coordinate(withNormalizedOffset: CGVector(dx: before.midX < screen.midX ? 0.8 : 0.2, dy: 0.3))
        own.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.3, thenDragTo: target)
        pause(1.5)
        let after = own.frame
        XCTAssertNotEqual(after.midX < screen.midX, before.midX < screen.midX, "Own picture did not move to the other side")
        XCTAssertTrue(after.midY < screen.midY, "Own picture did not move to the top")
        check("own picture dragged")
    }

    private func rotateAndBackground() {
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(2)
        expect(app.buttons["Rời họp"], "controls in landscape")
        check("landscape")
        XCUIDevice.shared.orientation = .portrait
        pause(2)
        check("portrait")
        XCUIDevice.shared.press(.home)
        pause(2)
        app.activate()
        pause(2)
        expect(app.buttons["Rời họp"], "controls after background")
        check("back from background")
    }

    private func leaveMeeting() {
        tap(app.buttons["Rời họp"].firstMatch, "Rời họp")
        expectGone(app.buttons["Rời họp"], "meeting screen", timeout: 10)
        check("left the meeting")
    }

    private func openMore() {
        tap(app.buttons["Thêm"].firstMatch, "Thêm")
        expect(menuItem("Mọi người"), "Thêm menu")
    }

    // MARK: - Live: booking and ending

    /// Books the online room now; returns the latest possible start (the
    /// meeting can be ended only once it has started).
    private func book(title: String) -> Date? {
        guard let book = findOnScreen(button(containing: "Đặt lịch họp"), swipes: 6, timeout: 15) else {
            // The rooms tab's buttons only (room names and actions, no
            // personal data), to see what the tab shows instead.
            let labels = app.buttons.allElementsBoundByIndex.prefix(60).map(\.label)
                .filter { !$0.isEmpty && $0.count <= 40 && $0.rangeOfCharacter(from: .decimalDigits) == nil }
            print("MEETING: rooms tab buttons: \(labels.joined(separator: " | "))")
            fail("Đặt lịch họp not found (no online room?)")
            return nil
        }
        // The form's default start is the next 5-minute mark: on a mark it is
        // this minute, which passes while typing. Wait past it.
        while Calendar.current.component(.minute, from: Date()) % 5 == 0 { pause(5) }
        let opened = Date()
        tap(book, "Đặt lịch họp")
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", "Ví dụ: Họp kế hoạch tuần", "Ví dụ: Họp kế hoạch tuần")).firstMatch
        expect(field, "title field", timeout: 15)
        check("booking form")
        field.tap()
        field.typeText(title)
        if staticText(containing: "Giờ bắt đầu đã qua").exists { fail("the default start time is already past") }
        let confirm = button(containing: "Xác nhận đặt phòng")
        expect(confirm, "Xác nhận đặt phòng")
        // The keyboard may cover the button.
        if !confirm.isHittable { app.swipeDown() }
        tap(confirm, "Xác nhận đặt phòng")
        let refused = app.alerts.matching(NSPredicate(format: "label CONTAINS %@", "Không thể đặt")).firstMatch
        if refused.waitForExistence(timeout: 5) {
            let reason = refused.staticTexts.allElementsBoundByIndex.map(\.label).last ?? ""
            fail("booking refused: \(reason.prefix(120))")
        }
        expectGone(confirm, "booking form", timeout: 30)
        check("booked")
        // Latest start: the next 5-minute mark after the form opened.
        let minute = Calendar.current.component(.minute, from: opened)
        let minuteStart = Calendar.current.dateInterval(of: .minute, for: opened)?.start ?? opened
        return minuteStart.addingTimeInterval(Double((5 - minute % 5) % 5) * 60 + 10)
    }

    /// "Lịch của tôi" → the meeting → "Kết thúc cuộc họp" → "Kết thúc".
    private func endMeeting(titled title: String) -> Bool {
        openTab("Phòng họp")
        guard let mine = findOnScreen(button(containing: "Lịch của tôi"), swipes: 0, timeout: 10) else {
            print("MEETING: Lịch của tôi not found")
            return false
        }
        tap(mine, "Lịch của tôi")
        pause(2)
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        guard let card = findOnScreen(match, swipes: 4, timeout: 15) else {
            print("MEETING: the test meeting is not in Lịch của tôi")
            return false
        }
        tap(card, "the test meeting")
        guard let end = findOnScreen(button(containing: "Kết thúc cuộc họp"), swipes: 4, timeout: 20) else {
            print("MEETING: Kết thúc cuộc họp not found")
            return false
        }
        check("meeting details")
        tap(end, "Kết thúc cuộc họp")
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Kết thúc")).firstMatch
        guard confirm.waitForExistence(timeout: 8) else {
            print("MEETING: no end confirmation")
            return false
        }
        tap(confirm, "Kết thúc")
        let done = staticText(containing: "Cuộc họp đã kết thúc").waitForExistence(timeout: 20)
        check(done ? "meeting ended" : "meeting not ended")
        return done
    }

    private func signIn() {
        let code = app.textFields["MSNV"]
        let tabs = app.tabBars.firstMatch
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline && !code.exists && !tabs.exists { pause(1) }
        guard code.exists else {
            XCTAssertTrue(tabs.exists, "Neither the sign-in form nor the tabs appeared within 90 s.")
            return
        }
        let env = ProcessInfo.processInfo.environment
        guard let employee = env["SUKAVINA_TEST_EMPLOYEE_CODE"], !employee.isEmpty,
              let password = env["SUKAVINA_TEST_PASSWORD"], !password.isEmpty else {
            XCTFail("Test account secrets are missing.")
            return
        }
        code.tap(); code.typeText(employee)
        let secure = app.secureTextFields["Mật khẩu"]
        let field = secure.exists ? secure : app.textFields["Mật khẩu"]
        field.tap(); field.typeText(password)
        app.buttons["Đăng nhập"].firstMatch.tap()
        let home = app.tabBars.buttons["Trang chủ"]
        if !home.waitForExistence(timeout: 30) { app.tap() }
        XCTAssertTrue(home.waitForExistence(timeout: 30), "Did not reach the home screen after signing in.")
        pause(3)
    }

    private func openTab(_ name: String) {
        for _ in 0..<3 {
            let closer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Đóng")).firstMatch
            guard closer.exists, closer.isHittable else { break }
            closer.tap()
            pause(1.2)
        }
        let tab = app.tabBars.buttons[name].firstMatch
        expect(tab, "tab \(name)", timeout: 20)
        // Right after signing in the first tap can be lost: tap until selected.
        for _ in 0..<6 where !tab.isSelected {
            tab.tap()
            pause(2)
        }
        if !tab.isSelected { print("MEETING: tab \(name) does not report selected") }
        check("tab \(name)")
    }

    private func waitUntil(_ date: Date) {
        let seconds = date.timeIntervalSinceNow
        guard seconds > 0 else { return }
        print("MEETING: waiting \(Int(seconds)) s for the meeting's start time")
        pause(seconds)
    }

    // MARK: - Helpers

    private func menuItem(_ label: String) -> XCUIElement {
        let candidates = [app.buttons[label], app.menuItems[label], app.cells.buttons[label], app.staticTexts[label], app.otherElements[label]]
        for _ in 0..<10 {
            if let found = candidates.first(where: { $0.firstMatch.exists }) { return found.firstMatch }
            pause(0.5)
        }
        return app.buttons[label].firstMatch
    }

    /// SwiftUI joins an icon's name and the text into one button label.
    private func button(containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func staticText(containing text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// The element once it is on screen: scrolls down up to `swipes` times,
    /// then back up as far.
    private func findOnScreen(_ element: XCUIElement, swipes: Int, timeout: TimeInterval = 5) -> XCUIElement? {
        _ = element.waitForExistence(timeout: timeout)
        if onScreen(element) { return element }
        for _ in 0..<swipes {
            app.swipeUp(velocity: .slow)
            pause(1)
            if onScreen(element) { return element }
        }
        for _ in 0..<(swipes * 2) {
            app.swipeDown(velocity: .slow)
            pause(1)
            if onScreen(element) { return element }
        }
        return nil
    }

    /// Visible (its centre on screen, clear of the tab bar). `isHittable`
    /// is false for some SwiftUI buttons in scroll views although they work.
    private func onScreen(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        guard !frame.isEmpty, frame.minX.isFinite else { return false }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists, tabBar.frame.contains(centre) { return false }
        return app.frame.insetBy(dx: 0, dy: 40).contains(centre)
    }

    private func tap(_ element: XCUIElement, _ name: String) {
        precondition(!forbidden.contains(name), "Refusing to tap \(name)")
        guard element.waitForExistence(timeout: 10) else {
            return fail("\(name) not found")
        }
        precondition(!forbidden.contains(element.label), "Refusing to tap \(name)")
        print("MEETING: tap \(name)")
        if element.isHittable {
            element.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        pause(1)
    }

    private func expect(_ element: XCUIElement, _ name: String, timeout: TimeInterval = 8) {
        if !element.waitForExistence(timeout: timeout) { fail("missing: \(name)") }
    }

    private func expectGone(_ element: XCUIElement, _ name: String, timeout: TimeInterval = 8) {
        let deadline = Date().addingTimeInterval(timeout)
        while element.exists && Date() < deadline { pause(0.5) }
        if element.exists { fail("still shown: \(name)") }
    }

    private func expectValue(_ element: XCUIElement, _ value: String, _ name: String, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        while (element.value as? String) != value && Date() < deadline { pause(0.5) }
        if (element.value as? String) != value { fail("\(name) is '\(shortValue(element))', expected '\(value)'") }
    }

    @discardableResult
    private func closeAlertIfShown(_ button: String) -> Bool {
        let alertButton = app.alerts.buttons[button]
        guard alertButton.waitForExistence(timeout: 2) else { return false }
        alertButton.tap()
        pause(1)
        return true
    }

    private func shortValue(_ element: XCUIElement) -> String {
        String((element.value as? String ?? "").prefix(20))
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func fail(_ reason: String) {
        print("MEETING: FAILED at step \(step): \(reason)")
        // What is on screen (simulated tests only: made-up data), short
        // labels without digits.
        guard !live else { check("failure"); return XCTFail(reason) }
        let labels = (app.buttons.allElementsBoundByIndex.prefix(40) + app.staticTexts.allElementsBoundByIndex.prefix(40))
            .map(\.label)
            .filter { !$0.isEmpty && $0.count <= 40 && $0.rangeOfCharacter(from: .decimalDigits) == nil }
        print("MEETING: on screen: \(Array(Set(labels)).sorted().joined(separator: " | "))")
        check("failure")
        XCTFail(reason)
    }

    private func check(_ name: String) {
        step += 1
        print("MEETING: step \(step) \(name)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = String(format: "%02d %@", step, name)
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(app.state, .runningForeground, "App is not running after step \(step): \(name)")
    }
}
