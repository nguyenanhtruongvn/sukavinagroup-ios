import AVFoundation
import AVKit
import LiveKit
import Network
import SwiftUI
import UIKit

// "Họp trực tuyến": joining an online meeting booked in the meeting-room
// menu. The API issues a LiveKit token for one booking (organiser and invited
// people, from 15 minutes before the start until the end); the meeting screen
// is UIKit so it runs the same on iOS 16 to 26.

/// POST me/meeting-bookings/{id}/join.
struct OnlineMeetingJoin: Decodable {
    let url: String
    let token: String
    let roomName: String?
    let bookingId: String?
    let title: String?
    let startsAt: String?
    let endsAt: String?
    let isOrganizer: Bool?
    /// The meeting is audio-recorded for automatic minutes (false on older servers).
    let recording: Bool
    /// Full names of others in this meeting who joined from the same network
    /// (empty on older servers): they may be in the same room.
    let nearby: [String]
    /// "host", "cohost" or "member" (nil on older servers: no co-hosts,
    /// lobby, guest links or "Kết thúc cho mọi người" there).
    var role: String? = nil
    /// Host or co-host (nil on older servers: the organiser moderates).
    var canModerate: Bool? = nil

    private enum CodingKeys: String, CodingKey {
        case url, token, roomName, bookingId, title, startsAt, endsAt, isOrganizer, recording, nearby, role, canModerate
    }
}

extension OnlineMeetingJoin {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        url = try values.decode(String.self, forKey: .url)
        token = try values.decode(String.self, forKey: .token)
        roomName = try values.decodeIfPresent(String.self, forKey: .roomName)
        bookingId = try values.decodeIfPresent(String.self, forKey: .bookingId)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        startsAt = try values.decodeIfPresent(String.self, forKey: .startsAt)
        endsAt = try values.decodeIfPresent(String.self, forKey: .endsAt)
        isOrganizer = try values.decodeIfPresent(Bool.self, forKey: .isOrganizer)
        // New, optional fields: a missing or odd value must never block joining.
        recording = (try? values.decodeIfPresent(Bool.self, forKey: .recording)) ?? false
        nearby = (try? values.decodeIfPresent([String].self, forKey: .nearby)) ?? []
        role = (try? values.decodeIfPresent(String.self, forKey: .role)) ?? nil
        canModerate = (try? values.decodeIfPresent(Bool.self, forKey: .canModerate)) ?? nil
    }
}

enum OnlineMeetingRules {
    /// Same rule as the API: the meeting opens 15 minutes before it starts.
    static let joinEarly: TimeInterval = 15 * 60

    /// Online meetings have no fixed end: open until ended, at most this long.
    static let maxDuration: TimeInterval = OnlineMeetingTime.maxDuration

    /// nil when "Tham gia" works now, otherwise why not. The booked end is
    /// only planned: the meeting runs until ended (`endedAt`), as the API.
    static func blockReason(start: Date, endedAt: String?, now: Date = Date()) -> String? {
        if endedAt != nil || now >= start.addingTimeInterval(maxDuration) { return "Cuộc họp đã kết thúc." }
        let opens = start.addingTimeInterval(-joinEarly)
        if now < opens { return "Phòng họp trực tuyến mở lúc \(MeetingPresentation.clock.string(from: opens))." }
        return nil
    }
}

@MainActor
enum OnlineMeetingLauncher {
    /// Asks the API for a join token and opens the meeting screen. Returns
    /// an error message to show, or nil when the meeting screen opened.
    static func join(session: SessionStore, bookingID: String, title: String) async -> String? {
        // One meeting at a time: a second tap while the first join is on its
        // way (or a meeting is open) does nothing.
        guard !isJoining else { return nil }
        if let current, current.isOpen { return "Bạn đang ở trong một cuộc họp trực tuyến." }
        isJoining = true
        defer { isJoining = false }
        do {
            let join = try await session.joinOnlineMeeting(bookingID: bookingID)
            if let current, current.isOpen { return nil }
            guard let presenter = topViewController() else { return "Không mở được màn hình họp." }
            let controller = OnlineMeetingViewController(join: join, fallbackTitle: title, session: session, bookingID: bookingID)
            controller.modalPresentationStyle = .fullScreen
            self.current = controller
            presenter.present(controller, animated: true)
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// A join request is on its way (buttons show "Đang vào…").
    private(set) static var isJoining = false
    /// The meeting screen on screen now, if any.
    static weak var current: OnlineMeetingViewController?

    #if DEBUG
    /// UI crash walk only (launch argument -UITestOnlineMeetingPreview): the
    /// meeting screen without a meeting. Not in Release builds.
    static func presentPreviewForUITests() {
        let join = OnlineMeetingJoin(
            url: "", token: "", roomName: nil, bookingId: nil,
            title: "Xem trước họp trực tuyến", startsAt: nil, endsAt: nil, isOrganizer: true,
            // As production: the server sends no recording notice.
            recording: false, nearby: [],
            // The new server: you are the host (co-hosts, lobby, guest link).
            role: "host", canModerate: true
        )
        // Every test starts with micro and camera on before joining.
        UserDefaults.standard.removeObject(forKey: MeetingPrejoinView.micKey)
        UserDefaults.standard.removeObject(forKey: MeetingPrejoinView.cameraKey)
        let controller = OnlineMeetingViewController(join: join, fallbackTitle: "Xem trước", preview: true)
        controller.modalPresentationStyle = .fullScreen
        current = controller
        topViewController()?.present(controller, animated: false)
    }

    /// UI tests only (launch argument -UITestAttendancePreview): "Điểm danh"
    /// and "Mời khách ngoài công ty" of a meeting's details with made-up
    /// data (iOS 18+ in SwiftUI, iOS 16/17 in UIKit, as the real details).
    /// Nothing reaches the server: the guest link is made up too.
    static func presentAttendancePreviewForUITests() {
        let now = Date()
        let iso = ISO8601DateFormatter()
        let entries = [
            MeetingAttendanceEntry(identity: "sim-1", name: "Nguyễn Văn An", joinedAt: iso.string(from: now.addingTimeInterval(-3_000)), leftAt: iso.string(from: now.addingTimeInterval(-600)), seconds: 2_400),
            MeetingAttendanceEntry(identity: "sim-2", name: "Trần Thị Bình", joinedAt: iso.string(from: now.addingTimeInterval(-2_900)), leftAt: nil, seconds: 2_900),
            MeetingAttendanceEntry(identity: "guest-1", name: "Phạm Hải (Khách)", joinedAt: iso.string(from: now.addingTimeInterval(-1_200)), leftAt: iso.string(from: now.addingTimeInterval(-1_150)), seconds: 50),
        ]
        let guestLink = { (presenter: UIViewController, source: UIView?) in
            MeetingInviteUI.shareGuest(url: "https://sukavinagroup.net/khach/xem-truoc", from: presenter, source: source, dark: false)
        }
        let controller: UIViewController
        if #available(iOS 18.0, *) {
            let page = ScrollView {
                VStack(spacing: 16) {
                    MeetingGuestInviteButton(accent: AppTheme.red) { source in
                        guard let top = OnlineMeetingLauncher.topViewController() else { return }
                        guestLink(top, source)
                    }
                    MeetingAttendanceSection(entries: entries, accent: AppTheme.red)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .accessibilityIdentifier("Xem trước điểm danh")
            controller = UIHostingController(rootView: page)
        } else {
            controller = MeetingAttendancePreviewController(entries: entries, guestLink: guestLink)
        }
        controller.modalPresentationStyle = .fullScreen
        topViewController()?.present(controller, animated: false)
    }

    /// UI tests only (launch argument -UITestRoomCardPreview): a physical room
    /// card and the online room card with your meeting running now (made-up
    /// data, the join button is never tapped). Not in Release builds.
    static func presentRoomCardPreviewForUITests() {
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
            try? JSONDecoder().decode(type, from: Data(json.utf8))
        }
        guard
            let office = decode(MeetingRoom.self, #"{"id":"preview-office","name":"Trụ sở chính","location":"","imageUrl":"","capacity":12,"equipment":[],"active":true,"online":false}"#),
            let online = decode(MeetingRoom.self, #"{"id":"preview-online","name":"Họp trực tuyến","location":"","imageUrl":"","capacity":50,"equipment":[],"active":true,"online":true}"#),
            let live = decode(MeetingBooking.self, """
                {"id":"preview-live","roomId":"preview-online","startsAt":"\(iso.string(from: now.addingTimeInterval(-240)))","endsAt":"\(iso.string(from: now.addingTimeInterval(3_360)))","title":"Nội bộ · Giao ban","attendeeCount":3,"status":"confirmed","isMine":true,"isOwner":true,"canJoin":true}
                """)
        else { return }
        let cards = ScrollView {
            VStack(spacing: 14) {
                MeetingRoomCard(room: office, bookings: [], day: now, now: now, onBook: {}, onSchedule: {})
                MeetingRoomCard(room: online, bookings: [live], day: now, now: now, onBook: {}, onSchedule: {})
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("Xem trước thẻ phòng họp")
        let controller = UIHostingController(rootView: cards)
        controller.modalPresentationStyle = .fullScreen
        topViewController()?.present(controller, animated: false)
    }
    #endif

    static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// "Tham gia họp trực tuyến" in the SwiftUI meeting and notification details.
struct JoinOnlineMeetingButton: View {
    @Environment(\.sessionActions) private var sessionActions
    let bookingID: String
    let title: String
    let startDate: Date
    let endedAt: String?
    @State private var joining = false
    @State private var errorMessage: String?

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { context in
            let reason = OnlineMeetingRules.blockReason(start: startDate, endedAt: endedAt, now: context.date)
            if endedAt == nil && context.date < startDate.addingTimeInterval(OnlineMeetingRules.maxDuration) {
                VStack(spacing: 6) {
                    Button {
                        if let reason {
                            errorMessage = reason
                            return
                        }
                        joining = true
                        Task { @MainActor in
                            errorMessage = await OnlineMeetingLauncher.join(session: sessionActions.store, bookingID: bookingID, title: title)
                            joining = false
                        }
                    } label: {
                        Label(joining ? "Đang vào cuộc họp…" : "Tham gia họp trực tuyến", systemImage: "video.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.09, green: 0.66, blue: 0.34))
                    .disabled(joining)
                    if let reason {
                        Text(reason).font(.caption).foregroundStyle(.secondary)
                    }
                    if let errorMessage, errorMessage != reason {
                        Text(errorMessage).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                }
                #if DEBUG
                .onAppear {
                    // Screenshots (MeetingRoomsPreview): the button as tapped.
                    guard MeetingRoomsPreview.isActive else { return }
                    MeetingRoomsPreview.join = {
                        joining = true
                        Task { @MainActor in
                            errorMessage = await OnlineMeetingLauncher.join(session: sessionActions.store, bookingID: bookingID, title: title)
                            joining = false
                        }
                    }
                }
                #endif
            }
        }
    }
}

/// The same button for the iOS 16/17 UIKit meeting detail.
@MainActor
enum OnlineMeetingJoinUI {
    static func button(session: SessionStore, bookingID: String, title: String, start: Date, endedAt: String?, from controller: UIViewController) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = UIColor(red: 0.09, green: 0.66, blue: 0.34, alpha: 1)
        configuration.image = UIImage(systemName: "video.fill")
        configuration.imagePadding = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 12, bottom: 14, trailing: 12)
        var text = AttributedString("Tham gia họp trực tuyến")
        text.font = .preferredFont(forTextStyle: .headline)
        configuration.attributedTitle = text
        let button = UIButton(configuration: configuration)
        button.addAction(UIAction { [weak controller, weak button] _ in
            if let reason = OnlineMeetingRules.blockReason(start: start, endedAt: endedAt) {
                controller?.present(alert(reason), animated: true)
                return
            }
            button?.isEnabled = false
            Task { @MainActor in
                let failure = await OnlineMeetingLauncher.join(session: session, bookingID: bookingID, title: title)
                button?.isEnabled = true
                if let failure { controller?.present(alert(failure), animated: true) }
            }
        }, for: .touchUpInside)
        return button
    }

    static func alert(_ message: String) -> UIAlertController {
        let alert = UIAlertController(title: "Họp trực tuyến", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Đã hiểu", style: .default))
        return alert
    }
}

/// "Mời thêm người" and "Chia sẻ link" for an online meeting, one copy for
/// the SwiftUI detail (iOS 18+), the UIKit detail (iOS 16/17) and the meeting
/// screen. Rules and texts: `MeetingInviteRules`.
@MainActor
enum MeetingInviteUI {
    /// The organiser and everyone already invited (employee ids): not offered again.
    static func excludedIDs(_ details: MeetingBookingDetails) -> Set<String> {
        Set([details.employee.id] + details.participants.map(\.employee.id))
    }

    /// The system share sheet with "Mời bạn vào cuộc họp trực tuyến: <link>".
    /// `source`: the tapped view, for the iPad popover (centred without one).
    /// `dark`: inside the meeting (otherwise the app's appearance).
    static func share(url: String, from presenter: UIViewController, source: UIView? = nil, dark: Bool = false) {
        let activity = UIActivityViewController(
            activityItems: [MeetingInviteRules.shareText(url: url)], applicationActivities: nil
        )
        // A light share sheet over the dark meeting looked out of place.
        if dark { activity.overrideUserInterfaceStyle = .dark }
        if let popover = activity.popoverPresentationController {
            if let source, source.window != nil {
                popover.sourceView = source
                popover.sourceRect = source.bounds
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(activity, animated: true)
    }

    /// "Mời khách ngoài công ty": the system share sheet with the guest link.
    static func shareGuest(url: String, from presenter: UIViewController, source: UIView? = nil, dark: Bool = false) {
        let activity = UIActivityViewController(
            activityItems: [MeetingInviteRules.guestShareText(url: url)], applicationActivities: nil
        )
        if dark { activity.overrideUserInterfaceStyle = .dark }
        if let popover = activity.popoverPresentationController {
            if let source, source.window != nil {
                popover.sourceView = source
                popover.sourceRect = source.bounds
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(activity, animated: true)
    }

    /// Asks the server for a guest link (`POST …/guest-link`) and shares it;
    /// the server's message when it refuses. `busy` is told while it runs.
    static func inviteGuest(
        session: SessionStore, bookingID: String, from presenter: UIViewController,
        source: UIView?, dark: Bool, busy: ((Bool) -> Void)? = nil
    ) {
        guard !guestLinkLoading else { return }
        guestLinkLoading = true
        busy?(true)
        Task { @MainActor [weak presenter, weak source] in
            let result = await session.meetingGuestLink(bookingID: bookingID)
            guestLinkLoading = false
            busy?(false)
            guard let presenter else { return }
            var top = presenter
            while let presented = top.presentedViewController { top = presented }
            switch result {
            case .success(let url):
                shareGuest(url: url, from: top, source: source, dark: dark)
            case .failure(let error):
                let alert = OnlineMeetingJoinUI.alert(error.message)
                if dark { alert.overrideUserInterfaceStyle = .dark }
                top.present(alert, animated: true)
            }
        }
    }

    private static var guestLinkLoading = false

    /// The picker for a real meeting: the booking form's invitee list
    /// (`GET me/meeting-rooms/invitees`) and `POST …/invite`. After sending,
    /// "Đã mời n người." and `onInvited` (refresh the details).
    static func presentPicker(
        session: SessionStore, bookingID: String, excluded: Set<String>,
        from presenter: UIViewController, dark: Bool, onInvited: @escaping () -> Void
    ) {
        presentPicker(
            from: presenter, dark: dark, excluded: excluded,
            load: { [weak session] in
                guard let session else { return ([], nil) }
                let error = await session.refreshMeetingInvitees()
                return (session.meetingInvitees, error)
            },
            invite: { [weak session] ids in
                guard let session else { return .failed("Chưa gửi được lời mời. Vui lòng thử lại.") }
                return await session.inviteToMeeting(bookingID: bookingID, participantIDs: ids)
            },
            onInvited: { _ in onInvited() }
        )
    }

    static func presentPicker(
        from presenter: UIViewController, dark: Bool, excluded: Set<String>,
        load: @escaping @MainActor () async -> ([MeetingInvitee], String?),
        invite: @escaping @MainActor ([String]) async -> MeetingInviteOutcome,
        onInvited: @escaping (Int) -> Void
    ) {
        let picker = MeetingInvitePickerController(dark: dark, excluded: excluded, load: load, invite: invite)
        picker.onInvited = { [weak presenter] count in
            onInvited(count)
            presenter?.present(OnlineMeetingJoinUI.alert(MeetingInviteRules.invitedMessage(count: count)), animated: true)
        }
        let navigation = UINavigationController(rootViewController: picker)
        if dark {
            MeetingStyle.applySheetStyle(navigation)
        }
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            if dark { sheet.preferredCornerRadius = 24 }
        }
        presenter.present(navigation, animated: true)
    }
}

/// "Mời thêm người": search the colleagues not in the meeting yet, tick
/// them, "Gửi lời mời". Dark inside the meeting, system colours in the
/// meeting details.
private final class MeetingInvitePickerController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    var onInvited: ((Int) -> Void)?
    private let dark: Bool
    private let excluded: Set<String>
    private let load: @MainActor () async -> ([MeetingInvitee], String?)
    private let invite: @MainActor ([String]) async -> MeetingInviteOutcome
    private var invitees: [MeetingInvitee] = []
    private var rows: [MeetingInvitee] = []
    private var selected = Set<String>()
    private var loading = true
    private var loadError: String?
    private var sending = false

    private let searchBar = UISearchBar()
    private let table = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let countLabel = UILabel()
    private let sendButton = UIButton(type: .system)
    private let footer = UIView()

    init(dark: Bool, excluded: Set<String>,
         load: @escaping @MainActor () async -> ([MeetingInvitee], String?),
         invite: @escaping @MainActor ([String]) async -> MeetingInviteOutcome) {
        self.dark = dark
        self.excluded = excluded
        self.load = load
        self.invite = invite
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    private var background: UIColor { dark ? MeetingStyle.sheet : .systemGroupedBackground }
    private var cardColor: UIColor { dark ? MeetingStyle.sheetCard : .secondarySystemGroupedBackground }
    private var primaryText: UIColor { dark ? .white : .label }
    private var secondaryText: UIColor { dark ? MeetingStyle.secondaryText : .secondaryLabel }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Mời thêm người"
        view.backgroundColor = background
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))

        searchBar.placeholder = "Tìm tên, mã hoặc phòng ban"
        searchBar.searchBarStyle = .minimal
        searchBar.autocapitalizationType = .none
        searchBar.autocorrectionType = .no
        searchBar.delegate = self
        searchBar.searchTextField.textColor = primaryText
        if dark { searchBar.searchTextField.backgroundColor = MeetingStyle.field }

        table.dataSource = self
        table.delegate = self
        table.backgroundColor = background
        table.separatorColor = dark ? UIColor.white.withAlphaComponent(0.08) : .separator
        table.keyboardDismissMode = .onDrag
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 60
        table.register(UITableViewCell.self, forCellReuseIdentifier: "invitee")

        emptyLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = secondaryText
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        spinner.color = secondaryText
        spinner.hidesWhenStopped = true

        countLabel.font = .preferredFont(forTextStyle: .footnote)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = secondaryText
        countLabel.numberOfLines = 0
        countLabel.textAlignment = .center
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .touchUpInside)

        // Solid footer: the list never shows through behind the button.
        footer.backgroundColor = background
        let footerStack = UIStackView(arrangedSubviews: [countLabel, sendButton])
        footerStack.axis = .vertical
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(footerStack)
        let divider = UIView()
        divider.backgroundColor = dark ? UIColor.white.withAlphaComponent(0.08) : .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(divider)

        for item in [searchBar, table, footer, emptyLabel, spinner] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            searchBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 8),
            searchBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -8),
            table.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            divider.topAnchor.constraint(equalTo: footer.topAnchor),
            divider.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),
            footerStack.topAnchor.constraint(equalTo: footer.topAnchor, constant: 10),
            footerStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            footerStack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            footerStack.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -10),
            emptyLabel.centerYAnchor.constraint(equalTo: table.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -32),
            spinner.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: table.centerYAnchor),
        ])

        render()
        reload()
    }

    @objc private func close() {
        guard !sending else { return }
        dismiss(animated: true)
    }

    private func reload() {
        loading = true
        loadError = nil
        render()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let (list, error) = await self.load()
            self.invitees = list
            self.loadError = list.isEmpty ? error : nil
            self.loading = false
            self.filter()
        }
    }

    private func filter() {
        rows = MeetingInviteRules.candidates(invitees, excluding: excluded, query: searchBar.text ?? "")
        table.reloadData()
        render()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { filter() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    private func render() {
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        if loading {
            emptyLabel.text = nil
        } else if let loadError {
            emptyLabel.text = loadError
        } else if rows.isEmpty {
            emptyLabel.text = (searchBar.text ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                ? "Mọi người đều đã có trong cuộc họp."
                : "Không tìm thấy người phù hợp."
        } else {
            emptyLabel.text = nil
        }
        emptyLabel.isHidden = emptyLabel.text == nil
        countLabel.text = selected.isEmpty ? "Chọn người cần mời vào cuộc họp." : "Đã chọn \(selected.count) người"

        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = MeetingStyle.red
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .large
        configuration.image = sending ? nil : UIImage(systemName: "paperplane.fill")
        configuration.imagePadding = 8
        configuration.showsActivityIndicator = sending
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 12, bottom: 13, trailing: 12)
        var text = AttributedString(sending ? "Đang gửi lời mời…" : "Gửi lời mời")
        text.font = .preferredFont(forTextStyle: .headline)
        configuration.attributedTitle = text
        sendButton.configuration = configuration
        sendButton.isEnabled = !selected.isEmpty && !sending
        // A choice or a request in flight is not lost by a stray swipe.
        isModalInPresentation = sending || !selected.isEmpty
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "invitee", for: indexPath)
        let person = rows[indexPath.row]
        let chosen = selected.contains(person.id)
        var content = cell.defaultContentConfiguration()
        content.image = MeetingStyle.avatarImage(for: person.fullName)
        content.imageProperties.cornerRadius = 18
        content.text = person.fullName
        content.textProperties.font = .systemFont(ofSize: 16, weight: .semibold)
        content.textProperties.color = primaryText
        let meta = [person.employeeCode, person.department].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        content.secondaryText = meta.isEmpty ? nil : meta.joined(separator: " · ")
        content.secondaryTextProperties.color = secondaryText
        cell.contentConfiguration = content
        cell.backgroundColor = chosen ? cardColor : background
        let mark = UIImageView(image: UIImage(systemName: chosen ? "checkmark.circle.fill" : "circle"))
        mark.tintColor = chosen ? MeetingStyle.red : secondaryText
        cell.accessoryView = mark
        cell.accessibilityTraits = chosen ? [.button, .selected] : .button
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !sending, rows.indices.contains(indexPath.row) else { return }
        let id = rows[indexPath.row].id
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
        tableView.reloadRows(at: [indexPath], with: .none)
        render()
    }

    private func send() {
        guard !sending, !selected.isEmpty else { return }
        searchBar.resignFirstResponder()
        sending = true
        render()
        let ids = invitees.map(\.id).filter { selected.contains($0) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.invite(ids)
            self.sending = false
            switch outcome {
            case .invited(let count):
                let done = self.onInvited
                self.dismiss(animated: true) { done?(count) }
            case .failed(let message):
                self.render()
                let alert = UIAlertController(title: "Chưa mời được", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Đã hiểu", style: .default))
                self.present(alert, animated: true)
            }
        }
    }
}

/// Forwards LiveKit room callbacks (any thread) to the main thread.
private final class OnlineMeetingRoomEvents: NSObject, RoomDelegate, @unchecked Sendable {
    var onChange: (() -> Void)?
    var onDisconnect: ((LiveKitError?) -> Void)?
    /// A chat packet from the server (packets from participants never get here).
    var onChat: ((Data) -> Void)?
    /// A reaction: payload and the sender's name as LiveKit knows it.
    var onReaction: ((Data, String) -> Void)?
    /// Server packets: the lobby changed, a notice for someone.
    var onLobby: ((Data) -> Void)?
    var onNotice: ((Data) -> Void)?
    /// Someone joined or left after you (their name).
    var onJoined: ((String) -> Void)?
    var onLeft: ((String) -> Void)?
    /// Back after a reconnect: reload what may have been missed.
    var onReconnected: (() -> Void)?

    private static func name(_ participant: Participant) -> String {
        if let name = participant.name, !name.isEmpty { return name }
        return participant.identity?.stringValue ?? ""
    }

    /// "Ngồi cùng phòng": audio subscribed while it is on starts silent. Read
    /// on LiveKit's thread, so behind a lock.
    private let lock = NSLock()
    private var silenced = false
    var silenceRemoteAudio: Bool {
        get { lock.lock(); defer { lock.unlock() }; return silenced }
        set { lock.lock(); silenced = newValue; lock.unlock() }
    }

    private func change() { DispatchQueue.main.async { [weak self] in self?.onChange?() } }
    func room(_ room: Room, participant: Participant, didUpdateAttributes attributes: [String: String]) { change() }
    func room(_ room: Room, participant: Participant, didUpdateConnectionQuality quality: ConnectionQuality) { change() }
    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        let name = Self.name(participant)
        DispatchQueue.main.async { [weak self] in
            self?.onJoined?(name)
            self?.onChange?()
        }
    }
    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        let name = Self.name(participant)
        DispatchQueue.main.async { [weak self] in
            self?.onLeft?(name)
            self?.onChange?()
        }
    }
    /// Speaking changes reach the tiles at once (not with the next tick).
    func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) { change() }
    func roomDidReconnect(_ room: Room) {
        DispatchQueue.main.async { [weak self] in self?.onReconnected?() }
    }
    func room(_ room: Room, didCompleteReconnectWithMode reconnectMode: ReconnectMode) {
        DispatchQueue.main.async { [weak self] in self?.onReconnected?() }
    }
    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        // Set here, before the main thread runs, so not a word plays through.
        if silenceRemoteAudio, let audio = publication.track as? RemoteAudioTrack { audio.volume = 0 }
        change()
    }
    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) { change() }
    func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
        if topic == MeetingReactions.topic {
            guard let participant else {
                // Relayed by the server for a guest: the name it gives, never
                // our own echo.
                let me = room.localParticipant.identity?.stringValue ?? ""
                guard let relayed = MeetingRelayedReaction.parse(data, localIdentity: me, allowed: MeetingReactions.allowed) else { return }
                let packet = (try? JSONSerialization.data(withJSONObject: ["emoji": relayed.emoji])) ?? data
                DispatchQueue.main.async { [weak self] in self?.onReaction?(packet, relayed.name) }
                return
            }
            // The name comes from LiveKit (set by the server), never the payload.
            let name = Self.name(participant)
            DispatchQueue.main.async { [weak self] in self?.onReaction?(data, name) }
            return
        }
        // Chat, lobby and notices come only from the server: LiveKit delivers
        // server data without a sender. Anything a participant sends on these
        // topics is ignored (contract §2).
        guard participant == nil else { return }
        switch topic {
        case MeetingChat.topic:
            DispatchQueue.main.async { [weak self] in self?.onChat?(data) }
        case MeetingLobby.topic:
            DispatchQueue.main.async { [weak self] in self?.onLobby?(data) }
        case MeetingNotice.topic:
            DispatchQueue.main.async { [weak self] in self?.onNotice?(data) }
        default:
            break
        }
    }
    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        DispatchQueue.main.async { [weak self] in self?.onDisconnect?(error) }
    }
}

/// Colours of the meeting screen: the app's red on its dark ink and cards
/// (AppTheme in dark mode), so the call looks like the rest of the app.
/// Everything that carries text over video or in a sheet is solid, so it
/// stays readable whatever is behind it (sheets are glass on iOS 26).
private enum MeetingStyle {
    static let background = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
    static let tile = UIColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 1)
    static let red = UIColor(AppTheme.red)
    static let speaking = UIColor(red: 0.18, green: 0.83, blue: 0.5, alpha: 1)
    /// Round buttons over the video: dark, nearly opaque.
    static let control = UIColor(red: 0.17, green: 0.17, blue: 0.2, alpha: 0.92)
    static let mutedMic = UIColor(red: 1, green: 0.45, blue: 0.47, alpha: 1)
    static let secondaryText = UIColor(red: 0.74, green: 0.73, blue: 0.77, alpha: 1)
    /// Labels on video (names, notes, reactions).
    static let pill = UIColor(white: 0.04, alpha: 0.78)
    /// Sheets (chat, people, devices) and their cards.
    static let sheet = UIColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1)
    static let sheetCard = UIColor(red: 0.19, green: 0.19, blue: 0.22, alpha: 1)
    static let field = UIColor(red: 0.16, green: 0.16, blue: 0.19, alpha: 1)
    static let hand = UIColor(red: 1, green: 0.8, blue: 0.18, alpha: 1)

    /// Meeting sheets: dark like the meeting, the app's red for actions,
    /// solid, so text never sits on the video behind a glass sheet.
    @MainActor static func applySheetStyle(_ navigation: UINavigationController) {
        navigation.overrideUserInterfaceStyle = .dark
        navigation.view.tintColor = red
        navigation.view.backgroundColor = sheet
        navigation.viewControllers.first?.view.backgroundColor = sheet
        let bar = UINavigationBarAppearance()
        bar.configureWithOpaqueBackground()
        bar.backgroundColor = sheet
        bar.shadowColor = UIColor.white.withAlphaComponent(0.08)
        bar.titleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 17, weight: .bold)]
        navigation.navigationBar.standardAppearance = bar
        navigation.navigationBar.scrollEdgeAppearance = bar
        navigation.navigationBar.compactAppearance = bar
    }

    /// One colour per person (same name, same colour on every device), so
    /// people are told apart at a glance when their camera is off.
    static func avatarColor(for name: String) -> UIColor {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.91, 0.12, 0.16), (0.18, 0.48, 0.96), (0.12, 0.64, 0.44), (0.58, 0.36, 0.94),
            (0.96, 0.53, 0.12), (0.05, 0.62, 0.72), (0.88, 0.27, 0.55), (0.36, 0.42, 0.95),
        ]
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fff_ffff }
        let (r, g, b) = palette[sum % palette.count]
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    /// The tile behind someone with the camera off: the card tinted with
    /// their colour (opaque, so nothing shows through).
    static func tileTint(for name: String) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        avatarColor(for: name).getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: 0.12 * 0.8 + r * 0.2, green: 0.12 * 0.8 + g * 0.2, blue: 0.15 * 0.8 + b * 0.2, alpha: 1)
    }

    /// "Hoàng Minh Đức" → "Đức": the given name, for small tiles (a
    /// guest's "(Khách)" stays: "Hải (Khách)").
    static func givenName(_ name: String) -> String {
        var words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let guest = words.last == "(Khách)"
        if guest { words.removeLast() }
        guard let given = words.last else { return name }
        return guest ? "\(given) (Khách)" : given
    }

    /// Meeting chrome that follows Dynamic Type, up to `maximum` points so
    /// the controls never overflow.
    static func font(_ size: CGFloat, _ weight: UIFont.Weight, style: UIFont.TextStyle = .body, maximum: CGFloat? = nil) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let metrics = UIFontMetrics(forTextStyle: style)
        return metrics.scaledFont(for: base, maximumPointSize: maximum ?? size * 1.6)
    }

    /// Initials on the person's colour, for lists.
    static func avatarImage(for name: String, side: CGFloat = 36) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            avatarColor(for: name).setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
            let text = OnlineMeetingViewController.initials(name) as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: side * 0.38, weight: .bold), .foregroundColor: UIColor.white]
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
        }
    }
}

/// A label on a solid dark capsule: notes, names and reactions over video.
private class MeetingPill: UIView {
    let label = UILabel()

    init(font: UIFont, radius: CGFloat = 12) {
        super.init(frame: .zero)
        backgroundColor = MeetingStyle.pill
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        clipsToBounds = true
        label.font = font
        label.textColor = .white
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { nil }
}

/// A vertical shade over the video behind the header or the buttons.
private final class MeetingScrimView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(top: Bool) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let gradient = layer as? CAGradientLayer
        let dark = UIColor.black.withAlphaComponent(0.62).cgColor
        let clear = UIColor.black.withAlphaComponent(0).cgColor
        gradient?.colors = top ? [dark, clear] : [clear, dark]
    }
    required init?(coder: NSCoder) { nil }
}

/// One person as the meeting screen shows them: from LiveKit in a meeting,
/// or made up by `MeetingSimulation` in the UI-test preview.
private struct MeetingPerson {
    /// The tile's key: "local" for you, otherwise the LiveKit identity.
    let id: String
    let identity: String
    let name: String
    let isLocal: Bool
    let micOn: Bool
    let cameraOn: Bool
    let speaking: Bool
    let handTime: Double?
    let quality: ConnectionQuality
    let camera: VideoTrack?
    let screen: VideoTrack?
    /// Shares their screen (`screen` is nil in the simulation).
    let sharing: Bool
    /// Host, co-host, member or guest (attribute `role`; nil on older servers).
    var role: MeetingRole? = nil
    /// Pinned on this device (long press → "Ghim").
    var pinned = false

    var handRaised: Bool { handTime != nil }
}

private extension MeetingPerson {
    init(_ participant: Participant, isLocal: Bool, id: String) {
        let identity = participant.identity?.stringValue ?? ""
        let screen = participant.firstScreenSharePublication?.isMuted == false ? participant.firstScreenShareVideoTrack : nil
        self.init(
            id: id,
            identity: identity,
            name: participant.name?.isEmpty == false ? participant.name! : identity,
            isLocal: isLocal,
            micOn: participant.isMicrophoneEnabled(),
            cameraOn: participant.isCameraEnabled(),
            speaking: participant.isSpeaking,
            handTime: MeetingReactions.handTime(participant),
            quality: participant.connectionQuality,
            camera: participant.firstCameraPublication?.isMuted == false ? participant.firstCameraVideoTrack : nil,
            screen: screen,
            sharing: screen != nil,
            role: MeetingRole.parse(participant.attributes["role"])
        )
    }
}

/// One person: camera video, or initials when the camera is off.
private final class OnlineMeetingTile: UIView, UIContextMenuInteractionDelegate {
    let videoView = VideoView()
    /// Long press: "Ghim" / "Bỏ ghim" (built by the meeting screen).
    var menuProvider: (() -> UIMenu?)?
    private let pinBadge = UIImageView(image: UIImage(systemName: "pin.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)))
    private let avatar = UILabel()
    private let namePill = UIView()
    private let micIcon = UIImageView()
    private let nameLabel = UILabel()
    private let handBadge = UIImageView(image: UIImage(systemName: "hand.raised.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)))
    private let qualityDot = UIImageView(image: UIImage(systemName: "wifi.exclamationmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)))
    /// The name under the avatar when the camera is off (large tiles).
    private let centerName = UILabel()
    private var avatarSize: NSLayoutConstraint?
    private var pillBottom: NSLayoutConstraint?
    private var badgeTop: NSLayoutConstraint?
    private var dotTop: NSLayoutConstraint?
    /// Smaller avatar and name: your own corner picture, the share strip and
    /// a three-column grid.
    var compact = false { didSet { if compact != oldValue { applySize() } } }
    /// Edge to edge (alone, or the other person when two): square corners,
    /// and the name and badges kept clear of the header and the buttons.
    var fullBleed = false { didSet { if fullBleed != oldValue { applySize() } } }
    var overlayInsets = UIEdgeInsets.zero { didSet { applyInsets() } }
    /// Your own small picture over the other person: framed, so it stands out.
    var floating = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = MeetingStyle.tile
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.borderColor = MeetingStyle.speaking.cgColor
        videoView.layoutMode = .fill
        avatar.textAlignment = .center
        avatar.textColor = .white
        avatar.backgroundColor = MeetingStyle.red
        avatar.layer.masksToBounds = true
        micIcon.contentMode = .scaleAspectFit
        micIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        micIcon.setContentHuggingPriority(.required, for: .horizontal)
        nameLabel.textColor = .white
        nameLabel.lineBreakMode = .byTruncatingTail
        namePill.backgroundColor = MeetingStyle.pill
        namePill.layer.cornerRadius = 11
        namePill.layer.cornerCurve = .continuous
        namePill.clipsToBounds = true
        let pill = UIStackView(arrangedSubviews: [micIcon, nameLabel])
        pill.spacing = 5
        pill.alignment = .center
        pill.translatesAutoresizingMaskIntoConstraints = false
        namePill.addSubview(pill)
        handBadge.contentMode = .center
        handBadge.tintColor = .black
        handBadge.backgroundColor = MeetingStyle.hand
        handBadge.layer.cornerRadius = 15
        handBadge.layer.masksToBounds = true
        handBadge.isHidden = true
        qualityDot.contentMode = .center
        qualityDot.tintColor = .white
        qualityDot.layer.cornerRadius = 12
        qualityDot.layer.masksToBounds = true
        qualityDot.isHidden = true
        centerName.font = .systemFont(ofSize: 17, weight: .semibold)
        centerName.textColor = .white
        centerName.textAlignment = .center
        centerName.lineBreakMode = .byTruncatingTail
        pinBadge.contentMode = .center
        pinBadge.tintColor = .white
        pinBadge.backgroundColor = MeetingStyle.pill
        pinBadge.layer.cornerRadius = 12
        pinBadge.layer.masksToBounds = true
        pinBadge.isHidden = true
        addInteraction(UIContextMenuInteraction(delegate: self))
        [videoView, avatar, centerName, namePill, handBadge, qualityDot, pinBadge].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        let size = avatar.widthAnchor.constraint(equalToConstant: 84)
        avatarSize = size
        let bottom = namePill.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        let badge = handBadge.topAnchor.constraint(equalTo: topAnchor, constant: 8)
        let dot = qualityDot.topAnchor.constraint(equalTo: topAnchor, constant: 12)
        pillBottom = bottom
        badgeTop = badge
        dotTop = dot
        NSLayoutConstraint.activate([
            videoView.topAnchor.constraint(equalTo: topAnchor), videoView.bottomAnchor.constraint(equalTo: bottomAnchor),
            videoView.leadingAnchor.constraint(equalTo: leadingAnchor), videoView.trailingAnchor.constraint(equalTo: trailingAnchor),
            avatar.centerXAnchor.constraint(equalTo: centerXAnchor), avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            size, avatar.heightAnchor.constraint(equalTo: avatar.widthAnchor),
            pill.topAnchor.constraint(equalTo: namePill.topAnchor, constant: 5),
            pill.bottomAnchor.constraint(equalTo: namePill.bottomAnchor, constant: -5),
            pill.leadingAnchor.constraint(equalTo: namePill.leadingAnchor, constant: 9),
            pill.trailingAnchor.constraint(equalTo: namePill.trailingAnchor, constant: -10),
            namePill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            bottom,
            namePill.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            badge,
            handBadge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            handBadge.widthAnchor.constraint(equalToConstant: 30),
            handBadge.heightAnchor.constraint(equalToConstant: 30),
            dot,
            qualityDot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            qualityDot.widthAnchor.constraint(equalToConstant: 24),
            qualityDot.heightAnchor.constraint(equalToConstant: 24),
            centerName.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 14),
            centerName.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerName.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            pinBadge.topAnchor.constraint(equalTo: qualityDot.bottomAnchor, constant: 6),
            pinBadge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            pinBadge.widthAnchor.constraint(equalToConstant: 24),
            pinBadge.heightAnchor.constraint(equalToConstant: 24),
        ])
        applySize()
    }
    required init?(coder: NSCoder) { nil }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = menuProvider?() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    private func applySize() {
        let side: CGFloat = compact ? 44 : (fullBleed ? 112 : 84)
        avatarSize?.constant = side
        avatar.layer.cornerRadius = side / 2
        avatar.font = .systemFont(ofSize: compact ? 17 : (fullBleed ? 40 : 30), weight: .bold)
        centerName.font = .systemFont(ofSize: fullBleed ? 20 : 15, weight: .semibold)
        centerName.isHidden = compact || avatar.isHidden
        nameLabel.isHidden = !centerName.isHidden
        namePill.isHidden = !centerName.isHidden
        nameLabel.font = .systemFont(ofSize: compact ? 11 : 13, weight: .semibold)
        layer.cornerRadius = fullBleed ? 0 : (compact ? 16 : 20)
    }

    private func applyInsets() {
        pillBottom?.constant = -(overlayInsets.bottom + (compact ? 6 : 10))
        badgeTop?.constant = overlayInsets.top + 8
        dotTop?.constant = overlayInsets.top + 10
    }

    func update(_ person: MeetingPerson) {
        let isLocal = person.isLocal
        let name = person.name
        let camera = person.camera
        if videoView.track !== camera { videoView.track = camera }
        videoView.isHidden = camera == nil
        avatar.isHidden = camera != nil
        avatar.text = OnlineMeetingViewController.initials(name)
        avatar.backgroundColor = MeetingStyle.avatarColor(for: name)
        // Camera off: the card in the person's colour, their name under the avatar.
        backgroundColor = camera == nil ? MeetingStyle.tileTint(for: name) : MeetingStyle.tile
        let micOn = person.micOn
        // A guest's name already ends in "(Khách)".
        let badge = person.role == .guest && name.hasSuffix("(Khách)") ? nil : person.role?.badge
        centerName.isHidden = camera != nil || compact
        // The name shows once: under the avatar (with a muted micro beside
        // it), or in the pill over the video. No pill holding only a micro.
        let centred = NSMutableAttributedString()
        if !micOn, let slash = UIImage(systemName: "mic.slash.fill")?.withTintColor(MeetingStyle.mutedMic, renderingMode: .alwaysOriginal) {
            let attachment = NSTextAttachment(image: slash)
            centred.append(NSAttributedString(attachment: attachment))
            centred.append(NSAttributedString(string: " "))
        }
        centred.append(NSAttributedString(string: isLocal ? "Bạn" : name))
        if let badge, !compact {
            centred.append(NSAttributedString(string: " · \(badge)", attributes: [.foregroundColor: MeetingStyle.secondaryText]))
        }
        centerName.attributedText = centred
        nameLabel.isHidden = !centerName.isHidden
        namePill.isHidden = !centerName.isHidden
        micIcon.image = UIImage(systemName: micOn ? "mic.fill" : "mic.slash.fill")
        micIcon.tintColor = micOn ? .white : MeetingStyle.mutedMic
        let shown = isLocal ? "Bạn" : (compact ? MeetingStyle.givenName(name) : name)
        nameLabel.text = badge.map { compact ? shown : "\(shown) · \($0)" } ?? shown
        pinBadge.isHidden = !person.pinned
        // Speaking: green; hand raised: yellow; your corner picture: a light
        // frame. None on a full-screen picture (it would frame the phone).
        if fullBleed {
            layer.borderWidth = 0
        } else if person.speaking {
            layer.borderColor = MeetingStyle.speaking.cgColor
            layer.borderWidth = 3
        } else if person.handRaised {
            layer.borderColor = MeetingStyle.hand.cgColor
            layer.borderWidth = 2.5
        } else if floating {
            layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
            layer.borderWidth = 1.5
        } else {
            layer.borderWidth = 0
        }
        handBadge.isHidden = !person.handRaised
        // Only a weak or lost connection is worth a dot on the video.
        let quality: UIColor?
        switch person.quality {
        case .poor, .lost: quality = MeetingReactions.qualityColor(person.quality)
        default: quality = nil
        }
        qualityDot.backgroundColor = quality
        qualityDot.isHidden = quality == nil
        isAccessibilityElement = true
        accessibilityLabel = isLocal ? "\(name) (Bạn)" : name
        accessibilityIdentifier = isLocal ? "Hình của bạn" : "Hình người tham gia"
        accessibilityValue = [
            micOn ? "micro bật" : "micro tắt", person.handRaised ? "đang giơ tay" : nil,
            badge, person.pinned ? "đã ghim" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }
}

/// A round control button with only an icon (its name is the accessibility
/// label), like the phone call screen. `wide` makes the red "Rời họp" pill.
private final class MeetingRoundButton: UIButton {
    private let badge = UILabel()
    let wide: Bool
    private var widthConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?

    init(symbol: String, label: String, wide: Bool = false) {
        self.wide = wide
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.plain()
        configuration.contentInsets = .zero
        self.configuration = configuration
        setSymbol(symbol)
        setLook(background: MeetingStyle.control, foreground: .white)
        accessibilityLabel = label
        accessibilityIdentifier = label
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = MeetingStyle.red
        badge.layer.cornerRadius = 9
        badge.layer.masksToBounds = true
        badge.layer.borderWidth = 2
        badge.layer.borderColor = UIColor.black.cgColor
        badge.isHidden = true
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        let width = widthAnchor.constraint(equalToConstant: 54)
        let height = heightAnchor.constraint(equalToConstant: 54)
        widthConstraint = width
        heightConstraint = height
        NSLayoutConstraint.activate([
            width, height,
            badge.topAnchor.constraint(equalTo: topAnchor, constant: -3),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 3),
            badge.heightAnchor.constraint(equalToConstant: 18),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
        ])
    }
    required init?(coder: NSCoder) { nil }

    /// The button's height; the red pill is a little wider.
    func setSize(_ side: CGFloat) {
        let width = wide ? (side * 1.42).rounded() : side
        // Called from layout: change only when different, or layout loops.
        if heightConstraint?.constant != side { heightConstraint?.constant = side }
        if widthConstraint?.constant != width { widthConstraint?.constant = width }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    func setSymbol(_ symbol: String) {
        configuration?.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
    }

    func setLook(background: UIColor, foreground: UIColor) {
        backgroundColor = background
        configuration?.baseForegroundColor = foreground
    }

    /// On: dark with a white icon. Off: white with a dark icon (as in calls).
    func setOn(_ on: Bool) {
        setLook(background: on ? MeetingStyle.control : .white, foreground: on ? .white : .black)
    }

    func setBadge(_ count: Int) {
        badge.text = count > 99 ? " 99+ " : " \(count) "
        badge.isHidden = count == 0
        accessibilityValue = count > 0 ? "\(count) tin nhắn mới" : nil
    }
}

/// Before joining: see yourself, choose whether the micro and the camera are
/// on, then "Vào họp". The choice is remembered for the next meeting.
private final class MeetingPrejoinView: UIView {
    var onJoin: ((_ micOn: Bool, _ cameraOn: Bool) -> Void)?
    var onClose: (() -> Void)?
    private(set) var micOn: Bool
    private(set) var cameraOn: Bool
    private let livePreview: Bool
    private var previewTrack: LocalVideoTrack?
    private var starting = false
    private var cameraNote: String?
    /// The camera being opened: "Vào họp" waits for it (or cancels it), so
    /// a late camera never stays on behind the meeting.
    private var previewTask: Task<Void, Never>?
    private var joining = false
    private var micDenied = false
    private var cameraDenied = false
    private let permissionLabel = UILabel()
    private let settingsButton = UIButton(type: .system)
    private let permissionBox = UIStackView()
    private var activeObserver: NSObjectProtocol?

    private let previewCard = UIView()
    private let previewVideo = VideoView()
    private let cameraOffIcon = UIImageView(image: UIImage(systemName: "video.slash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .semibold)))
    private let cameraOffLabel = UILabel()
    private let micChip = MeetingPill(font: .systemFont(ofSize: 13, weight: .semibold), radius: 13)
    private let micButton = MeetingRoundButton(symbol: "mic.fill", label: "Micro")
    private let cameraButton = MeetingRoundButton(symbol: "video.fill", label: "Camera")
    private let micCaption = UILabel()
    private let cameraCaption = UILabel()
    private let joinButton = UIButton(type: .system)

    static let micKey = "onlineMeeting.prejoin.micOn"
    static let cameraKey = "onlineMeeting.prejoin.cameraOn"

    init(title: String, livePreview: Bool) {
        let defaults = UserDefaults.standard
        micOn = defaults.object(forKey: Self.micKey) as? Bool ?? true
        cameraOn = defaults.object(forKey: Self.cameraKey) as? Bool ?? true
        self.livePreview = livePreview
        super.init(frame: .zero)
        backgroundColor = MeetingStyle.background
        build(title: title)
        update()
        guard livePreview else { return }
        // Back from Settings: the permissions may have changed.
        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermissions() }
        }
        requestMicrophone()
    }
    required init?(coder: NSCoder) { nil }

    deinit {
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    /// The micro is asked for here, before joining (not in the middle of the
    /// meeting); a refusal shows "Mở Cài đặt".
    private func requestMicrophone() {
        guard MeetingPermissions.microphone == .undetermined else { return checkPermissions() }
        MeetingPermissions.requestMicrophone { [weak self] _ in self?.checkPermissions() }
    }

    private func checkPermissions() {
        guard livePreview else { return }
        micDenied = MeetingPermissions.microphone == .denied
        cameraDenied = AVCaptureDevice.authorizationStatus(for: .video) == .denied
            || AVCaptureDevice.authorizationStatus(for: .video) == .restricted
        if !cameraDenied, cameraNote == MeetingCallText.cameraDenied {
            cameraNote = nil
            if cameraOn { startPreview() }
        }
        update()
    }

    private func build(title: String) {
        var close = UIButton.Configuration.plain()
        close.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        close.baseForegroundColor = .white
        let closeButton = UIButton(configuration: close)
        closeButton.backgroundColor = MeetingStyle.control
        closeButton.layer.cornerRadius = 20
        closeButton.accessibilityLabel = "Đóng"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)

        let eyebrow = UILabel()
        eyebrow.text = "HỌP TRỰC TUYẾN"
        eyebrow.font = .systemFont(ofSize: 12, weight: .heavy)
        eyebrow.textColor = MeetingStyle.red
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 2
        let hint = UILabel()
        hint.text = "Chọn bật hoặc tắt micro và camera trước khi vào họp."
        hint.font = .systemFont(ofSize: 14, weight: .medium)
        hint.textColor = MeetingStyle.secondaryText
        hint.textAlignment = .center
        hint.numberOfLines = 0
        let titles = UIStackView(arrangedSubviews: [eyebrow, titleLabel, hint])
        titles.axis = .vertical
        titles.alignment = .center
        titles.spacing = 6

        previewCard.backgroundColor = MeetingStyle.tile
        previewCard.layer.cornerRadius = 26
        previewCard.layer.cornerCurve = .continuous
        previewCard.clipsToBounds = true
        previewVideo.layoutMode = .fill
        previewVideo.mirrorMode = .mirror
        cameraOffIcon.tintColor = MeetingStyle.secondaryText
        cameraOffIcon.contentMode = .scaleAspectFit
        cameraOffLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        cameraOffLabel.textColor = MeetingStyle.secondaryText
        cameraOffLabel.textAlignment = .center
        cameraOffLabel.numberOfLines = 0
        let offStack = UIStackView(arrangedSubviews: [cameraOffIcon, cameraOffLabel])
        offStack.axis = .vertical
        offStack.alignment = .center
        offStack.spacing = 10
        [previewVideo, offStack, micChip].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; previewCard.addSubview($0) }

        micButton.setSize(62)
        cameraButton.setSize(62)
        micButton.addAction(UIAction { [weak self] _ in self?.toggleMic() }, for: .touchUpInside)
        cameraButton.addAction(UIAction { [weak self] _ in self?.toggleCamera() }, for: .touchUpInside)
        // Distinct from the meeting's own Micro and Camera buttons.
        micButton.accessibilityIdentifier = "Micro trước khi vào họp"
        cameraButton.accessibilityIdentifier = "Camera trước khi vào họp"
        [micCaption, cameraCaption].forEach {
            $0.font = .systemFont(ofSize: 13, weight: .semibold)
            $0.textColor = .white
            $0.textAlignment = .center
        }
        let micColumn = UIStackView(arrangedSubviews: [micButton, micCaption])
        let cameraColumn = UIStackView(arrangedSubviews: [cameraButton, cameraCaption])
        [micColumn, cameraColumn].forEach { $0.axis = .vertical; $0.alignment = .center; $0.spacing = 8 }
        let toggles = UIStackView(arrangedSubviews: [micColumn, cameraColumn])
        toggles.spacing = 44
        toggles.alignment = .top

        var joinConfig = UIButton.Configuration.filled()
        joinConfig.baseBackgroundColor = MeetingStyle.red
        joinConfig.baseForegroundColor = .white
        joinConfig.cornerStyle = .large
        var joinTitle = AttributedString("Vào họp")
        joinTitle.font = UIFont.systemFont(ofSize: 17, weight: .bold)
        joinConfig.attributedTitle = joinTitle
        joinConfig.image = UIImage(systemName: "video.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        joinConfig.imagePadding = 8
        joinButton.configuration = joinConfig
        joinButton.accessibilityIdentifier = "Vào họp"
        joinButton.addAction(UIAction { [weak self] _ in self?.join() }, for: .touchUpInside)

        // A refused micro or camera: what it means, and "Mở Cài đặt".
        permissionLabel.font = MeetingStyle.font(13, .semibold, style: .footnote, maximum: 20)
        permissionLabel.adjustsFontForContentSizeCategory = true
        permissionLabel.textColor = UIColor(red: 1, green: 0.8, blue: 0.4, alpha: 1)
        permissionLabel.textAlignment = .center
        permissionLabel.numberOfLines = 0
        var settings = UIButton.Configuration.tinted()
        settings.baseBackgroundColor = .white
        settings.baseForegroundColor = .white
        settings.cornerStyle = .capsule
        settings.image = UIImage(systemName: "gearshape.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        settings.imagePadding = 6
        var settingsTitle = AttributedString("Mở Cài đặt")
        settingsTitle.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        settings.attributedTitle = settingsTitle
        settingsButton.configuration = settings
        settingsButton.addAction(UIAction { _ in MeetingPermissions.openSettings() }, for: .touchUpInside)
        permissionBox.addArrangedSubview(permissionLabel)
        permissionBox.addArrangedSubview(settingsButton)
        permissionBox.axis = .vertical
        permissionBox.alignment = .center
        permissionBox.spacing = 8
        permissionBox.isHidden = true
        let lower = UIStackView(arrangedSubviews: [permissionBox, toggles])
        lower.axis = .vertical
        lower.alignment = .center
        lower.spacing = 18

        [closeButton, titles, previewCard, lower, joinButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        let guide = safeAreaLayoutGuide
        let cardWidth = previewCard.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -48)
        cardWidth.priority = .defaultHigh
        let cardAspect = previewCard.heightAnchor.constraint(equalTo: previewCard.widthAnchor, multiplier: 1.25)
        cardAspect.priority = .defaultHigh
        let joinWidth = joinButton.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -48)
        joinWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            closeButton.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 40),
            closeButton.heightAnchor.constraint(equalToConstant: 40),
            titles.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 4),
            titles.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 28),
            titles.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -28),
            previewCard.topAnchor.constraint(equalTo: titles.bottomAnchor, constant: 20),
            previewCard.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            previewCard.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            cardWidth, cardAspect,
            previewCard.bottomAnchor.constraint(lessThanOrEqualTo: lower.topAnchor, constant: -24),
            permissionBox.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -48),
            previewVideo.topAnchor.constraint(equalTo: previewCard.topAnchor),
            previewVideo.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor),
            previewVideo.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor),
            previewVideo.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor),
            offStack.centerXAnchor.constraint(equalTo: previewCard.centerXAnchor),
            offStack.centerYAnchor.constraint(equalTo: previewCard.centerYAnchor),
            offStack.leadingAnchor.constraint(greaterThanOrEqualTo: previewCard.leadingAnchor, constant: 20),
            micChip.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor, constant: 12),
            micChip.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor, constant: -12),
            lower.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            lower.bottomAnchor.constraint(equalTo: joinButton.topAnchor, constant: -28),
            joinButton.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            joinButton.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
            joinWidth,
            joinButton.heightAnchor.constraint(equalToConstant: 56),
            joinButton.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
        ])
    }

    private func update() {
        micButton.setSymbol(micOn ? "mic.fill" : "mic.slash.fill")
        micButton.setOn(micOn)
        micButton.accessibilityValue = micOn ? "đang bật" : "đang tắt"
        cameraButton.setSymbol(cameraOn ? "video.fill" : "video.slash.fill")
        cameraButton.setOn(cameraOn)
        cameraButton.accessibilityValue = cameraOn ? "đang bật" : "đang tắt"
        micCaption.text = micOn ? "Micro bật" : "Micro tắt"
        cameraCaption.text = cameraOn ? "Camera bật" : "Camera tắt"
        let showVideo = cameraOn && previewTrack != nil
        previewVideo.isHidden = !showVideo
        cameraOffIcon.isHidden = showVideo
        cameraOffLabel.isHidden = showVideo
        cameraOffLabel.text = cameraNote ?? (cameraOn ? (livePreview ? "Đang mở camera…" : "Camera sẽ bật khi vào họp") : "Camera đang tắt")
        micChip.label.text = micOn ? "🎙  Micro đang bật" : "🔇  Micro đang tắt"
        let notes = [micDenied ? MeetingCallText.micDenied : nil, cameraDenied ? MeetingCallText.cameraDenied : nil].compactMap { $0 }
        permissionLabel.text = notes.joined(separator: "\n")
        permissionBox.isHidden = notes.isEmpty
        // Once tapped, "Vào họp" waits (for the camera to close) and cannot be tapped twice.
        joinButton.isEnabled = !joining
        joinButton.configuration?.showsActivityIndicator = joining
    }

    private func toggleMic() {
        micOn.toggle()
        UserDefaults.standard.set(micOn, forKey: Self.micKey)
        update()
    }

    private func toggleCamera() {
        cameraOn.toggle()
        cameraNote = nil
        UserDefaults.standard.set(cameraOn, forKey: Self.cameraKey)
        if cameraOn { startPreview() } else { Task { @MainActor in await stopPreview() } }
        update()
    }

    /// Your own camera, before joining (front camera, mirrored).
    func startPreview() {
        guard livePreview, cameraOn, previewTrack == nil, !starting, !joining else { return }
        starting = true
        previewTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.starting = false; self.update() }
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                self.cameraOn = false
                self.cameraDenied = true
                self.cameraNote = MeetingCallText.cameraDenied
                return
            }
            guard self.cameraOn, !self.joining, !Task.isCancelled else { return }
            let track = await LocalVideoTrack.createCameraTrack(options: CameraCaptureOptions(position: .front, dimensions: .h720_169))
            do {
                try await track.start()
                // Joining or closing meanwhile: never keep the camera on.
                guard self.cameraOn, !self.joining, !Task.isCancelled else { try? await track.stop(); return }
                self.previewTrack = track
                self.previewVideo.track = track
            } catch {
                try? await track.stop()
                self.cameraNote = "Không mở được camera."
            }
        }
    }

    /// Stops the camera, also one still opening.
    func stopPreview() async {
        if let task = previewTask {
            task.cancel()
            await task.value
            previewTask = nil
        }
        guard let track = previewTrack else { return }
        previewTrack = nil
        previewVideo.track = nil
        try? await track.stop()
        update()
    }

    private func join() {
        guard !joining else { return }
        joining = true
        update()
        Task { @MainActor in
            // The meeting opens the camera itself: free it first (waiting for
            // one still opening).
            await stopPreview()
            onJoin?(micOn, cameraOn)
        }
    }

    /// Closing without joining: the same wait for the camera.
    func close() async {
        joining = true
        update()
        await stopPreview()
    }
}

final class OnlineMeetingViewController: UIViewController, UIGestureRecognizerDelegate {
    private let join: OnlineMeetingJoin
    /// The original join token: chat and controls keep using it for the
    /// whole meeting (contract §1).
    private let apiToken: String
    /// The LiveKit token of the next `room.connect` (a fresh one from /join
    /// after "Kết nối lại": LiveKit tokens live 10 minutes).
    private var connectToken: String
    private let fallbackTitle: String
    private let room = Room(roomOptions: OnlineMeetingViewController.roomOptions)
    private let events = OnlineMeetingRoomEvents()
    private var tiles: [String: OnlineMeetingTile] = [:]
    private var tileOrder: [String] = []
    private var refreshTimer: Timer?
    private var leaving = false
    private var idleTimerWasDisabled = false
    /// Micro or camera could not be turned on (cleared once it works).
    private var micWarning: String?
    private var cameraWarning: String?
    private var chatMessages: [MeetingChat.Message] = []
    private var unreadChat = 0
    private weak var chatSheet: MeetingChatSheet?
    private var handBusy = false
    /// Held strongly: the camera capturer keeps its processor weakly.
    private var blurProcessor: BackgroundBlurVideoProcessor?
    private var blurOn = false
    private weak var peopleSheet: MeetingPeopleSheet?
    private weak var lobbySheet: MeetingLobbySheet?
    private weak var screenViewer: MeetingScreenViewer?
    /// When you joined: the call time in the header.
    private var joinedAt: Date?
    /// Someone else shares their screen: it takes the stage, people a strip.
    private var sharing = false
    /// The pinned person shown large (three or more people, no share).
    private var spotlightID: String?
    /// Where the corner picture sits while two people are in the meeting
    /// (drag it to another corner).
    private var pipLeft = false
    private var pipTop = false
    private var pipDragging = false
    /// "Ngồi cùng phòng": own micro off and everyone muted on this device.
    private var sameRoom = false
    /// The micro before "Ngồi cùng phòng", given back when it is turned off.
    private var micBeforeSameRoom = true
    /// The "recorded for minutes" note shows until then (after joining).
    private var recordingNoteUntil: Date?
    private static let localID = "local"

    // Roles (contract §1): from the join, then the live `role` attribute.
    private var localRole: MeetingRole?
    private var canModerate: Bool
    /// The server knows co-hosts, the lobby, guest links and "end".
    private var rolesSupported: Bool { join.role != nil }

    // Connection, reconnecting.
    private var connectTask: Task<Void, Never>?
    /// Why the meeting is not connected now (nil while in it).
    private var endReason: MeetingEndReason?
    private var autoRejoinUsed = false
    private var rejoining = false
    private let pathMonitor = NWPathMonitor()
    private var networkUp = true
    /// Micro and camera to turn on again after "Kết nối lại".
    private var wantMic = true
    private var wantCamera = true

    // Tile order: speakers come forward, pinned person first.
    private var pinnedID: String?
    private var lastSpoke: [String: Date] = [:]
    private var lastPromotion: Date?
    private var visibleSlots = 64

    // Lobby, notes and toasts.
    private var lobbyGuests: [MeetingLobbyGuest] = []
    private var lobbyLoading = false
    /// "X đã vào" only for people joining after you (not those already in).
    private var announceJoinsAfter = Date.distantFuture

    // Phone calls, heat, permissions.
    private var observers: [NSObjectProtocol] = []
    private var callInterrupted = false
    private var engineDisabledForCall = false
    /// The camera's capture height now (nil while it is off).
    private var cameraHeight: Int?
    private var pendingQuality: (height: Int, since: Date)?
    private var qualityTask: Task<Void, Never>?

    // Picture in Picture: the active speaker while the app is in the background.
    private var pictureInPicture: AVPictureInPictureController?
    private let pipContent = AVPictureInPictureVideoCallViewController()
    private let pipVideo = VideoView()
    private let pipName = UILabel()

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let peopleButton = UIButton(type: .system)
    private let recordingPill = UIButton(type: .custom)
    private let routeHolder = UIView()
    private let banner = MeetingPill(font: MeetingStyle.font(13, .semibold, style: .footnote, maximum: 20), radius: 14)
    private let lobbyCard = MeetingLobbyCard()
    private let toasts = UIStackView()
    private let topColumn = UIStackView()
    private let stage = UIView()
    private let tileScroll = UIScrollView()
    /// Holds the pinned person's tile when shown large.
    private let featured = UIView()
    private let screenContainer = UIView()
    private let screenView = VideoView()
    private let screenName = MeetingPill(font: .systemFont(ofSize: 12, weight: .semibold), radius: 11)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let reconnectButton = UIButton(type: .system)
    private let controls = UIStackView()
    private let topScrim = MeetingScrimView(top: true)
    private let bottomScrim = MeetingScrimView(top: false)
    private let header = UIStackView()
    /// Before joining: micro and camera on or off (not in the UI-test preview's
    /// camera: it never opens the camera).
    private var prejoin: MeetingPrejoinView?
    private var startMic = true
    private var startCamera = true
    private let micButton = MeetingRoundButton(symbol: "mic.fill", label: "Micro")
    private let cameraButton = MeetingRoundButton(symbol: "video.fill", label: "Camera")
    private let chatButton = MeetingRoundButton(symbol: "bubble.left.and.bubble.right.fill", label: "Chat")
    private let handButton = MeetingRoundButton(symbol: "hand.raised.fill", label: "Giơ tay")
    private let moreButton = MeetingRoundButton(symbol: "ellipsis", label: "Thêm")
    private let leaveButton = MeetingRoundButton(symbol: "phone.down.fill", label: "Rời họp", wide: true)
    private let reactionsStack = UIStackView()

    /// Debug-only preview for the UI crash walk: the screen and its sheets
    /// without connecting, so no camera, micro or meeting is involved.
    private let isPreview: Bool
    #if DEBUG
    /// The preview's made-up meeting (people, micro, hand, chat), so every
    /// control works in UI tests without LiveKit or the network.
    private var simulation: MeetingSimulation?
    /// The shared screen in the simulation: there is no video to show.
    private let simulatedScreen = UILabel()
    #endif

    /// "Mời thêm người" and "Chia sẻ link" for everyone in the meeting: the
    /// booking's details say who may invite and give the link.
    private weak var session: SessionStore?
    private let bookingID: String?
    private var canInvite = false
    private var shareURL: String?
    /// The organiser and the invited (employee ids): not offered again.
    private var inMeetingIDs = Set<String>()

    init(join: OnlineMeetingJoin, fallbackTitle: String, preview: Bool = false, session: SessionStore? = nil, bookingID: String? = nil) {
        self.join = join
        apiToken = join.token
        connectToken = join.token
        self.fallbackTitle = fallbackTitle
        self.isPreview = preview
        self.session = session
        let id = join.bookingId?.isEmpty == false ? join.bookingId : bookingID
        self.bookingID = id
        // Older servers send no role: the organiser moderates, as before.
        let role = MeetingRole.parse(join.role) ?? (join.isOrganizer == true ? .host : .member)
        localRole = role
        canModerate = join.canModerate ?? role.canModerate
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    /// Still in (or joining) the meeting: a second join is refused.
    var isOpen: Bool { !leaving }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    /// Camera in 720p by default (1080p only with one or two people, less
    /// when the phone runs hot: `MeetingCameraQuality`), sent as simulcast
    /// layers. Adaptive stream: each tile receives the size it shows;
    /// dynacast: nobody encodes a layer nobody watches.
    private static var roomOptions: RoomOptions {
        RoomOptions(
            defaultCameraCaptureOptions: CameraCaptureOptions(dimensions: .h720_169),
            defaultVideoPublishOptions: publishOptions(height: 720),
            adaptiveStream: true,
            dynacast: true
        )
    }

    private static func dimensions(height: Int) -> Dimensions {
        switch height {
        case 1080...: return .h1080_169
        case 720...: return .h720_169
        case 540...: return .h540_169
        default: return .h360_169
        }
    }

    private static func publishOptions(height: Int) -> VideoPublishOptions {
        VideoPublishOptions(
            simulcast: true,
            simulcastLayers: height >= 1080
                ? [VideoParameters.presetH360_169, VideoParameters.presetH720_169]
                : [VideoParameters.presetH180_169, VideoParameters.presetH360_169]
        )
    }

    static func initials(_ name: String) -> String {
        let parts = name.split(whereSeparator: \.isWhitespace).filter { $0 != "(Khách)" }.suffix(2)
        let letters = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
        return letters.isEmpty ? "?" : letters
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        OnlineMeetingLauncher.current = self
        view.backgroundColor = MeetingStyle.background
        overrideUserInterfaceStyle = .dark
        buildLayout()
        events.onChange = { [weak self] in self?.refresh() }
        events.onChat = { [weak self] data in self?.receivedChat(data) }
        events.onReaction = { [weak self] data, name in
            guard let emoji = MeetingReactions.emoji(in: data) else { return }
            self?.showReaction(emoji, from: name)
        }
        events.onDisconnect = { [weak self] error in self?.disconnected(error) }
        events.onLobby = { [weak self] data in self?.lobbyChanged(data) }
        events.onNotice = { [weak self] data in self?.receivedNotice(data) }
        events.onJoined = { [weak self] name in self?.someoneJoined(name) }
        events.onLeft = { [weak self] name in self?.someoneLeft(name) }
        events.onReconnected = { [weak self] in self?.reconnected() }
        room.add(delegate: events)
        idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        observeSystem()
        showPrejoin()
    }

    /// The first step: choose micro and camera, then join.
    private func showPrejoin() {
        let title = join.title?.isEmpty == false ? join.title! : fallbackTitle
        let screen = MeetingPrejoinView(title: title, livePreview: !isPreview)
        screen.onClose = { [weak self, weak screen] in
            Task { @MainActor in
                // Free the camera (also one still opening) before closing.
                await screen?.close()
                self?.leave()
            }
        }
        screen.onJoin = { [weak self] mic, camera in self?.begin(mic: mic, camera: camera) }
        screen.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(screen)
        NSLayoutConstraint.activate([
            screen.topAnchor.constraint(equalTo: view.topAnchor),
            screen.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            screen.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            screen.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // VoiceOver (and UI tests) must not reach the meeting's controls
        // underneath until "Vào họp".
        screen.accessibilityViewIsModal = true
        prejoin = screen
        screen.startPreview()
        #if DEBUG
        if isPreview && ProcessInfo.processInfo.arguments.contains("-UITestMeetingAutoJoin") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.begin(mic: true, camera: true) }
        }
        #endif
    }

    private func begin(mic: Bool, camera: Bool) {
        guard let screen = prejoin, !leaving else { return }
        startMic = mic
        startCamera = camera
        wantMic = mic
        wantCamera = camera
        prejoin = nil
        UIView.animate(withDuration: 0.25, animations: { screen.alpha = 0 }, completion: { _ in screen.removeFromSuperview() })
        if isPreview {
            #if DEBUG
            let simulation = MeetingSimulation(arguments: ProcessInfo.processInfo.arguments, micOn: mic, cameraOn: camera)
            self.simulation = simulation
            scheduleSimulatedEvents(simulation)
            #endif
            joinedAt = Date()
            announceJoinsAfter = Date()
            noteRecordingIfNeeded()
            showStatus(nil, loading: false)
            startRefreshTimer()
            refresh()
            setUpPictureInPicture()
            announce("Đã vào cuộc họp")
        } else {
            startNetworkMonitor()
            connect()
        }
        loadInviteInfo(force: false)
    }

    // MARK: "Mời thêm người", "Chia sẻ link", "Mời khách ngoài công ty"

    /// Who may invite and the link, from the booking's details (cached for a
    /// short while). Missing on older servers: both stay hidden.
    private func loadInviteInfo(force: Bool) {
        #if DEBUG
        if isPreview {
            // Made-up: the simulated meeting never calls the server.
            applyInviteInfo(canInvite: true, shareURL: MeetingSimulation.shareURL, inMeeting: [])
            return
        }
        #endif
        guard !isPreview, let session, let bookingID else { return }
        Task { @MainActor [weak self] in
            guard let details = await session.meetingBookingDetails(id: bookingID, forceRefresh: force) else { return }
            let endedAt = details.endedAt
            self?.applyInviteInfo(
                canInvite: MeetingInviteRules.showsInvite(online: true, canInvite: details.canInvite, status: details.status, endedAt: endedAt),
                shareURL: MeetingInviteRules.showsShare(online: true, shareUrl: details.shareUrl, status: details.status, endedAt: endedAt)
                    ? MeetingInviteRules.shareURL(details.shareUrl) : nil,
                inMeeting: MeetingInviteUI.excludedIDs(details)
            )
        }
    }

    /// Guest links need the new server and the right to invite.
    private var canInviteGuests: Bool { canInvite && rolesSupported }

    private func applyInviteInfo(canInvite: Bool, shareURL: String?, inMeeting: Set<String>) {
        let changed = canInvite != self.canInvite || shareURL != self.shareURL
        self.canInvite = canInvite
        self.shareURL = shareURL
        inMeetingIDs = inMeeting
        if changed { moreButton.menu = moreMenu() }
        peopleSheet?.setInviteActions(invite: canInvite, share: shareURL != nil, guest: canInviteGuests)
    }

    /// Over the open sheet (people) or the meeting.
    private func showInvitePicker() {
        guard canInvite else { return }
        let presenter = topPresenter
        #if DEBUG
        if let simulation {
            // Made-up colleagues; "Gửi lời mời" only pretends.
            MeetingInviteUI.presentPicker(
                from: presenter, dark: true, excluded: inMeetingIDs,
                load: { (simulation.inviteCandidates, nil) },
                invite: { ids in .invited(ids.count) },
                onInvited: { _ in }
            )
            return
        }
        #endif
        guard let session, let bookingID else { return }
        MeetingInviteUI.presentPicker(
            session: session, bookingID: bookingID, excluded: inMeetingIDs, from: presenter, dark: true,
            onInvited: { [weak self] in self?.loadInviteInfo(force: false) }
        )
    }

    private func shareLink(source: UIView?) {
        guard let shareURL else { return }
        MeetingInviteUI.share(url: shareURL, from: topPresenter, source: source, dark: true)
    }

    /// "Mời khách ngoài công ty": a guest link from the server, then the share sheet.
    private func inviteGuest(source: UIView?) {
        guard canInviteGuests else { return }
        #if DEBUG
        if simulation != nil {
            MeetingInviteUI.shareGuest(url: MeetingSimulation.guestURL, from: topPresenter, source: source, dark: true)
            return
        }
        #endif
        guard let session, let bookingID else { return }
        MeetingInviteUI.inviteGuest(session: session, bookingID: bookingID, from: topPresenter, source: source, dark: true)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Six buttons in one row on every iPhone: 56 pt where it fits.
        let available = min(view.safeAreaLayoutGuide.layoutFrame.width - 32, 420)
        let side = max(40, min(56, ((available - 5 * 10) / 6.42).rounded(.down)))
        [micButton, cameraButton, chatButton, handButton, moreButton, leaveButton].forEach { $0.setSize(side) }
        layoutStage()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        // Closed some other way than "Rời họp" (e.g. the app's screens were
        // replaced): never stay connected to a meeting nobody can see.
        if !leaving {
            leaving = true
            connectTask?.cancel()
            Task { @MainActor [room] in await room.disconnect() }
        }
        cleanUp()
    }

    private func buildLayout() {
        titleLabel.text = join.title?.isEmpty == false ? join.title : fallbackTitle
        titleLabel.font = MeetingStyle.font(18, .bold, style: .headline, maximum: 24)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedDigitSystemFont(ofSize: 13, weight: .medium), maximumPointSize: 18)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = MeetingStyle.secondaryText
        let titles = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        titles.axis = .vertical
        titles.spacing = 2

        var people = UIButton.Configuration.plain()
        people.image = UIImage(systemName: "person.2.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        people.imagePadding = 6
        people.baseForegroundColor = .white
        people.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 14)
        peopleButton.configuration = people
        peopleButton.backgroundColor = MeetingStyle.pill
        peopleButton.layer.cornerRadius = 17
        peopleButton.layer.cornerCurve = .continuous
        peopleButton.accessibilityLabel = "Người tham gia"
        peopleButton.addAction(UIAction { [weak self] _ in self?.showPeople() }, for: .touchUpInside)
        peopleButton.setContentHuggingPriority(.required, for: .horizontal)
        peopleButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        // "● Ghi âm" all meeting long when the meeting is recorded for minutes.
        var recording = UIButton.Configuration.filled()
        var recordingTitle = AttributedString("● Ghi âm")
        recordingTitle.font = UIFont.systemFont(ofSize: 12, weight: .bold)
        recording.attributedTitle = recordingTitle
        recording.baseBackgroundColor = MeetingStyle.red
        recording.baseForegroundColor = .white
        recording.cornerStyle = .capsule
        recording.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 9)
        recordingPill.configuration = recording
        // A label, not a control.
        recordingPill.isUserInteractionEnabled = false
        recordingPill.accessibilityTraits = .staticText
        recordingPill.accessibilityLabel = "Cuộc họp đang được ghi âm"
        recordingPill.isHidden = !join.recording
        recordingPill.setContentHuggingPriority(.required, for: .horizontal)
        recordingPill.setContentCompressionResistancePriority(.required, for: .horizontal)
        // Audio output (speaker, earpiece, headphones, Bluetooth) in one tap.
        let route = AVRoutePickerView()
        route.tintColor = .white
        route.activeTintColor = MeetingStyle.speaking
        route.prioritizesVideoDevices = false
        route.accessibilityLabel = "Âm thanh ra"
        route.translatesAutoresizingMaskIntoConstraints = false
        routeHolder.backgroundColor = MeetingStyle.pill
        routeHolder.layer.cornerRadius = 17
        routeHolder.addSubview(route)
        routeHolder.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            routeHolder.widthAnchor.constraint(equalToConstant: 34),
            routeHolder.heightAnchor.constraint(equalToConstant: 34),
            route.centerXAnchor.constraint(equalTo: routeHolder.centerXAnchor),
            route.centerYAnchor.constraint(equalTo: routeHolder.centerYAnchor),
            route.widthAnchor.constraint(equalToConstant: 30),
            route.heightAnchor.constraint(equalToConstant: 30),
        ])
        [titles, recordingPill, routeHolder, peopleButton].forEach(header.addArrangedSubview)
        header.alignment = .center
        header.spacing = 10
        // Readable over any video, on top of the shade.
        [titleLabel, subtitleLabel].forEach {
            $0.layer.shadowColor = UIColor.black.cgColor
            $0.layer.shadowOpacity = 0.6
            $0.layer.shadowRadius = 4
            $0.layer.shadowOffset = .zero
        }

        banner.label.textColor = .white
        banner.label.textAlignment = .center
        banner.label.adjustsFontForContentSizeCategory = true
        banner.isHidden = true
        lobbyCard.isHidden = true
        lobbyCard.onAdmit = { [weak self] guest in self?.decide(guest, admit: true) }
        lobbyCard.onDeny = { [weak self] guest in self?.decide(guest, admit: false) }
        lobbyCard.onShowAll = { [weak self] in self?.showLobby() }
        toasts.axis = .vertical
        toasts.spacing = 6
        toasts.alignment = .center
        [banner, lobbyCard, toasts].forEach(topColumn.addArrangedSubview)
        topColumn.axis = .vertical
        topColumn.alignment = .center
        topColumn.spacing = 8

        screenContainer.backgroundColor = .black
        screenContainer.layer.cornerRadius = 22
        screenContainer.layer.cornerCurve = .continuous
        screenContainer.layer.masksToBounds = true
        screenContainer.isHidden = true
        // Tap (or the corner button): the shared screen full screen,
        // zoomable and landscape.
        screenContainer.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openScreenViewer)))
        screenView.layoutMode = .fit
        var expand = UIButton.Configuration.plain()
        expand.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        expand.baseForegroundColor = .white
        let expandButton = UIButton(configuration: expand)
        expandButton.backgroundColor = MeetingStyle.pill
        expandButton.layer.cornerRadius = 17
        expandButton.accessibilityLabel = "Xem toàn màn hình"
        expandButton.accessibilityHint = "Phóng to bằng hai ngón tay, xoay ngang để xem rõ hơn."
        expandButton.addAction(UIAction { [weak self] _ in self?.openScreenViewer() }, for: .touchUpInside)
        [screenView, screenName, expandButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; screenContainer.addSubview($0) }
        NSLayoutConstraint.activate([
            expandButton.topAnchor.constraint(equalTo: screenContainer.topAnchor, constant: 10),
            expandButton.trailingAnchor.constraint(equalTo: screenContainer.trailingAnchor, constant: -10),
            expandButton.widthAnchor.constraint(equalToConstant: 34),
            expandButton.heightAnchor.constraint(equalToConstant: 34),
        ])
        #if DEBUG
        simulatedScreen.text = "🖥  Màn hình được chia sẻ (mô phỏng)"
        simulatedScreen.font = .systemFont(ofSize: 15, weight: .semibold)
        simulatedScreen.textColor = MeetingStyle.secondaryText
        simulatedScreen.textAlignment = .center
        simulatedScreen.numberOfLines = 0
        simulatedScreen.backgroundColor = MeetingStyle.tile
        simulatedScreen.isHidden = true
        simulatedScreen.translatesAutoresizingMaskIntoConstraints = false
        screenContainer.insertSubview(simulatedScreen, belowSubview: screenName)
        NSLayoutConstraint.activate([
            simulatedScreen.topAnchor.constraint(equalTo: screenContainer.topAnchor),
            simulatedScreen.bottomAnchor.constraint(equalTo: screenContainer.bottomAnchor),
            simulatedScreen.leadingAnchor.constraint(equalTo: screenContainer.leadingAnchor),
            simulatedScreen.trailingAnchor.constraint(equalTo: screenContainer.trailingAnchor),
        ])
        #endif
        NSLayoutConstraint.activate([
            screenView.topAnchor.constraint(equalTo: screenContainer.topAnchor),
            screenView.bottomAnchor.constraint(equalTo: screenContainer.bottomAnchor),
            screenView.leadingAnchor.constraint(equalTo: screenContainer.leadingAnchor),
            screenView.trailingAnchor.constraint(equalTo: screenContainer.trailingAnchor),
            screenName.leadingAnchor.constraint(equalTo: screenContainer.leadingAnchor, constant: 10),
            screenName.bottomAnchor.constraint(equalTo: screenContainer.bottomAnchor, constant: -10),
            screenName.trailingAnchor.constraint(lessThanOrEqualTo: screenContainer.trailingAnchor, constant: -10),
        ])
        // Frames, not constraints: the stage switches between layouts (alone,
        // two people with the corner picture, grid, pinned or shared screen
        // + strip).
        tileScroll.showsHorizontalScrollIndicator = false
        tileScroll.showsVerticalScrollIndicator = false
        featured.layer.cornerRadius = 22
        featured.layer.cornerCurve = .continuous
        featured.clipsToBounds = true
        stage.addSubview(screenContainer)
        stage.addSubview(featured)
        stage.addSubview(tileScroll)

        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.adjustsFontForContentSizeCategory = true
        spinner.color = .white
        var again = UIButton.Configuration.filled()
        again.baseBackgroundColor = .white
        again.baseForegroundColor = .black
        again.cornerStyle = .capsule
        again.image = UIImage(systemName: "arrow.clockwise", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        again.imagePadding = 8
        again.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 22, bottom: 12, trailing: 22)
        var againTitle = AttributedString("Kết nối lại")
        againTitle.font = MeetingStyle.font(16, .bold, style: .headline, maximum: 22)
        again.attributedTitle = againTitle
        reconnectButton.configuration = again
        reconnectButton.accessibilityIdentifier = "Kết nối lại"
        reconnectButton.isHidden = true
        reconnectButton.addAction(UIAction { [weak self] _ in self?.rejoin() }, for: .touchUpInside)

        micButton.addAction(UIAction { [weak self] _ in self?.toggleMicrophone() }, for: .touchUpInside)
        cameraButton.addAction(UIAction { [weak self] _ in self?.toggleCamera() }, for: .touchUpInside)
        chatButton.addAction(UIAction { [weak self] _ in self?.toggleChat() }, for: .touchUpInside)
        handButton.addAction(UIAction { [weak self] _ in self?.toggleHand() }, for: .touchUpInside)
        leaveButton.addAction(UIAction { [weak self] _ in self?.leaveTapped() }, for: .touchUpInside)
        leaveButton.setLook(background: MeetingStyle.red, foreground: .white)
        // "Thêm": screen share, reactions, people and devices.
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.menu = moreMenu()
        [micButton, cameraButton, chatButton, handButton, moreButton, leaveButton].forEach(controls.addArrangedSubview)
        controls.distribution = .equalSpacing
        controls.alignment = .center

        reactionsStack.axis = .vertical
        reactionsStack.spacing = 6
        reactionsStack.alignment = .leading
        reactionsStack.isUserInteractionEnabled = false

        // The video fills the whole screen, as in a phone call; the header and
        // the buttons sit on shades over it.
        [stage, topScrim, bottomScrim, header, topColumn, statusLabel, spinner, reconnectButton, controls, reactionsStack].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        let guide = view.safeAreaLayoutGuide
        let controlsWidth = controls.widthAnchor.constraint(equalTo: guide.widthAnchor, constant: -32)
        controlsWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: view.topAnchor),
            stage.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topScrim.topAnchor.constraint(equalTo: view.topAnchor),
            topScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topScrim.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: 36),
            bottomScrim.topAnchor.constraint(equalTo: controls.topAnchor, constant: -44),
            bottomScrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomScrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomScrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -14),
            topColumn.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            topColumn.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            topColumn.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
            topColumn.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -16),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 30),
            statusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -16),
            reconnectButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 20),
            reconnectButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
            controls.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            controls.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            controlsWidth,
            reactionsStack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            reactionsStack.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -18),
            reactionsStack.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -140),
        ])
    }

    // MARK: Connection

    /// A status over the meeting ("Đang vào cuộc họp…", a disconnect).
    /// "Rời họp" stays usable all the time (it also cancels joining);
    /// `canReconnect` adds "Kết nối lại".
    private func showStatus(_ text: String?, loading: Bool, canReconnect: Bool = false) {
        statusLabel.text = text
        statusLabel.isHidden = text == nil
        loading ? spinner.startAnimating() : spinner.stopAnimating()
        stage.isHidden = text != nil
        topColumn.isHidden = text != nil
        reconnectButton.isHidden = text == nil || !canReconnect || loading
        controls.isHidden = false
        [micButton, cameraButton, chatButton, handButton, moreButton, peopleButton].forEach {
            $0.isEnabled = text == nil
            $0.alpha = text == nil ? 1 : 0.4
        }
    }

    private func connect(status: String = "Đang vào cuộc họp…") {
        endReason = nil
        showStatus(status, loading: true)
        connectTask?.cancel()
        connectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.room.connect(url: self.join.url, token: self.connectToken)
                guard !self.leaving, !Task.isCancelled else { return }
                await self.connected()
            } catch {
                guard !self.leaving, !Task.isCancelled else { return }
                let reason = MeetingEndReason.from(liveKitErrorCode: (error as? LiveKitError)?.type.rawValue)
                self.showEnded(reason == .lost ? "Không vào được cuộc họp. \(error.localizedDescription)" : reason.message, reason: reason)
            }
        }
    }

    private func connected() async {
        let first = joinedAt == nil
        if first {
            joinedAt = Date()
            noteRecordingIfNeeded()
        }
        endReason = nil
        autoRejoinUsed = false
        // People already in the meeting are not announced as joining.
        announceJoinsAfter = Date().addingTimeInterval(3)
        loadChat(full: first)
        showStatus(nil, loading: false)
        startRefreshTimer()
        refresh()
        // As chosen before joining (or as before the reconnect).
        if wantMic { await enable(camera: false) }
        if wantCamera { await enable(camera: true) }
        refresh()
        if first {
            askAboutNearbyPeople()
            setUpPictureInPicture()
        }
        if canModerate && rolesSupported { loadLobby() }
        announce(first ? "Đã vào cuộc họp" : "Đã kết nối lại cuộc họp")
    }

    /// Microphone first, then camera; one retry, as right after joining the
    /// first publish can fail. A camera starts at the quality the meeting needs.
    private func enable(camera: Bool) async {
        // "Ngồi cùng phòng" turned on while joining keeps the micro off.
        if !camera && sameRoom { return }
        for attempt in 0..<2 {
            do {
                if camera {
                    let height = targetCameraHeight
                    try await room.localParticipant.setCamera(
                        enabled: true,
                        captureOptions: CameraCaptureOptions(dimensions: Self.dimensions(height: height)),
                        publishOptions: Self.publishOptions(height: height)
                    )
                    cameraHeight = height
                    cameraWarning = nil
                } else {
                    try await room.localParticipant.setMicrophone(enabled: true)
                    micWarning = nil
                }
                return
            } catch {
                if attempt == 0 { try? await Task.sleep(nanoseconds: 1_000_000_000); continue }
                if camera {
                    cameraWarning = "Không bật được camera. Hãy cho phép trong Cài đặt."
                } else {
                    micWarning = "Không bật được micro. Hãy cho phép trong Cài đặt."
                }
            }
        }
    }

    private func disconnected(_ error: LiveKitError?) {
        guard !leaving, !rejoining else { return }
        // A reconnect of our own already shows its status.
        if connectTask != nil, room.connectionState == .connecting { return }
        let reason = MeetingEndReason.from(liveKitErrorCode: error.map { $0.type.rawValue })
        showEnded(reason.message, reason: reason)
    }

    /// Not in the meeting any more: why, and "Kết nối lại" when it may work.
    private func showEnded(_ text: String, reason: MeetingEndReason) {
        endReason = reason
        refreshTimer?.invalidate()
        refreshTimer = nil
        stopScreenBroadcast()
        screenContainer.isHidden = true
        screenViewer?.close()
        pictureInPicture?.stopPictureInPicture()
        applyLobby([])
        showStatus(text, loading: false, canReconnect: reason.canReconnect)
        announce(text)
        if reason.canReconnect { scheduleAutomaticRejoin() }
    }

    /// One automatic "Kết nối lại" per disconnect: now if the network is up,
    /// otherwise when it comes back.
    private func scheduleAutomaticRejoin() {
        guard !autoRejoinUsed, endReason?.canReconnect == true, !leaving else { return }
        #if DEBUG
        // The simulated disconnect waits for the test to tap "Kết nối lại".
        if simulation != nil { return }
        #endif
        guard networkUp else { return }
        autoRejoinUsed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.endReason?.canReconnect == true, !self.leaving, !self.rejoining else { return }
            self.rejoin()
        }
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            DispatchQueue.main.async { self?.networkChanged(up) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "net.sukavinagroup.meeting.path"))
    }

    private func networkChanged(_ up: Bool) {
        let wasUp = networkUp
        networkUp = up
        if up && !wasUp { scheduleAutomaticRejoin() }
    }

    /// "Kết nối lại": a fresh token from /join (contract §1), then connect.
    private func rejoin() {
        guard !leaving, !rejoining else { return }
        #if DEBUG
        if let simulation {
            rejoining = true
            showStatus("Đang kết nối lại…", loading: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, !self.leaving else { return }
                self.rejoining = false
                simulation.connected = true
                self.endReason = nil
                self.showStatus(nil, loading: false)
                self.startRefreshTimer()
                self.refresh()
                self.loadLobby()
                self.showToast("Đã kết nối lại cuộc họp")
            }
            return
        }
        #endif
        guard !isPreview else { return }
        rejoining = true
        showStatus("Đang kết nối lại…", loading: true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let session = self.session, let bookingID = self.bookingID {
                do {
                    let fresh = try await session.joinOnlineMeeting(bookingID: bookingID)
                    self.connectToken = fresh.token
                    if let role = MeetingRole.parse(fresh.role) {
                        self.localRole = role
                        self.canModerate = fresh.canModerate ?? role.canModerate
                        self.moreButton.menu = self.moreMenu()
                    }
                } catch {
                    self.rejoining = false
                    guard !self.leaving else { return }
                    // The server's message as-is (e.g. removed, ended).
                    self.showEnded(error.localizedDescription, reason: .lost)
                    return
                }
            }
            if self.room.connectionState != .disconnected { await self.room.disconnect() }
            self.rejoining = false
            guard !self.leaving else { return }
            self.connect(status: "Đang kết nối lại…")
        }
    }

    /// LiveKit reconnected by itself: reload the chat missed meanwhile.
    private func reconnected() {
        guard !leaving, joinedAt != nil else { return }
        loadChat(full: false)
        if canModerate && rolesSupported { loadLobby() }
        refresh()
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        // Own-track changes raise few callbacks: refresh the tiles (and the
        // call time) once a second. Common mode: also while scrolling a list.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    // MARK: Refresh

    /// You first, then everyone else by name.
    private var people: [MeetingPerson] {
        var list: [MeetingPerson]
        #if DEBUG
        if let simulation {
            list = simulation.people
            return list.map { person in
                var person = person
                person.pinned = person.id == pinnedID
                return person
            }
        }
        #endif
        let remotes = room.remoteParticipants.values
            .sorted { ($0.name ?? "") < ($1.name ?? "") }
            .map { MeetingPerson($0, isLocal: false, id: $0.identity?.stringValue ?? $0.sid?.stringValue ?? "?") }
        var me = MeetingPerson(room.localParticipant, isLocal: true, id: Self.localID)
        if me.role == nil { me.role = rolesSupported ? localRole : nil }
        list = [me] + remotes
        return list.map { person in
            var person = person
            person.pinned = person.id == pinnedID
            return person
        }
    }

    private var inMeeting: Bool {
        guard endReason == nil, prejoin == nil, !leaving else { return false }
        #if DEBUG
        if let simulation { return simulation.connected }
        #endif
        return isPreview || room.connectionState == .connected || room.connectionState == .reconnecting
    }

    private func refresh() {
        guard inMeeting else { return }
        let people = self.people
        guard let me = people.first(where: \.isLocal) else { return }
        let now = Date()
        updateLocalRole()
        var count = AttributedString("\(people.count)")
        count.font = .systemFont(ofSize: 14, weight: .bold)
        peopleButton.configuration?.attributedTitle = count
        peopleButton.accessibilityValue = "\(people.count) người"
        updateClock()
        let local = room.localParticipant
        let notes = [
            callInterrupted ? MeetingCallText.callInterrupted : nil,
            room.connectionState == .reconnecting ? "Đang kết nối lại…" : nil,
            !isPreview && local.isScreenShareEnabled() ? "Bạn đang chia sẻ màn hình cho mọi người" : nil,
            sameRoom ? MeetingSameRoomText.bannerNote : nil,
            recordingNoteUntil.map { now < $0 } == true ? "Cuộc họp được ghi âm để tạo biên bản tự động." : nil,
            micWarning,
            cameraWarning,
            people.count == 1 && !isPreview ? "Đang chờ mọi người vào phòng…" : nil,
        ].compactMap { $0 }
        banner.label.text = notes.joined(separator: "\n")
        banner.isHidden = notes.isEmpty

        // Others' shared screen takes the stage; your own would only mirror itself.
        let sharer = people.first { !$0.isLocal && $0.sharing }
        if let sharer {
            if screenView.track !== sharer.screen { screenView.track = sharer.screen }
            screenName.label.text = "\(sharer.name) đang chia sẻ màn hình"
            screenContainer.isHidden = false
            screenViewer?.update(track: sharer.screen, name: sharer.name)
        } else {
            screenView.track = nil
            screenContainer.isHidden = true
            if screenViewer?.close() == true {
                showToast("Đã dừng chia sẻ màn hình")
            }
        }
        #if DEBUG
        simulatedScreen.isHidden = sharer == nil || sharer?.screen != nil
        #endif

        // Who spoke when: speakers off screen come forward (never a shuffle
        // of the tiles already visible).
        let speaking = Set(people.filter { $0.speaking && !$0.isLocal }.map(\.id))
        for id in speaking { lastSpoke[id] = now }
        if let pinnedID, !people.contains(where: { $0.id == pinnedID }) { self.pinnedID = nil }
        let result = MeetingStageOrder.next(
            previous: tileOrder, present: people.map(\.id), speaking: speaking, lastSpoke: lastSpoke,
            front: [pinnedID, Self.localID].compactMap { $0 }, visible: visibleSlots, now: now, lastPromotion: lastPromotion
        )
        if result.promoted { lastPromotion = now }
        let ids = result.order
        let spotlight = sharer == nil && ids.count >= 3 ? pinnedID : nil
        if ids != tileOrder || (sharer != nil) != sharing || spotlight != spotlightID {
            let first = tileOrder.isEmpty
            syncTiles(ids)
            sharing = sharer != nil
            spotlightID = spotlight
            if first {
                layoutStage()
                tiles.values.forEach { $0.alpha = 1 }
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0) {
                    self.layoutStage()
                    self.tiles.values.forEach { $0.alpha = 1 }
                }
            }
        }
        for person in people {
            tiles[person.id]?.update(person)
        }

        let micOn = me.micOn
        micButton.setSymbol(micOn ? "mic.fill" : "mic.slash.fill")
        micButton.setOn(micOn)
        micButton.accessibilityValue = micOn ? "đang bật" : "đang tắt"
        let cameraOn = me.cameraOn
        cameraButton.setSymbol(cameraOn ? "video.fill" : "video.slash.fill")
        cameraButton.setOn(cameraOn)
        cameraButton.accessibilityValue = cameraOn ? "đang bật" : "đang tắt"
        if !isPreview {
            wantMic = micOn || (sameRoom && micBeforeSameRoom)
            wantCamera = cameraOn
            if !cameraOn { cameraHeight = nil }
        }
        let raised = me.handRaised
        handButton.setLook(background: raised ? .systemYellow : MeetingStyle.control, foreground: raised ? .black : .white)
        handButton.accessibilityLabel = raised ? "Hạ tay" : "Giơ tay"
        // A camera turned off and on again gets a new capturer: blur it again.
        if blurOn, let processor = blurProcessor, let track = localCameraTrack, track.processor == nil {
            track.processor = processor
        }
        chatSheet?.setMicrophone(on: micOn)
        peopleSheet?.update(people: peopleForSheet, canModerate: canModerate, localRole: localRole, rolesSupported: rolesSupported)
        updatePictureInPicture(people, sharer: sharer)
        adjustCameraQuality(people: people.count)
    }

    /// The server changes the local role live (co-host given or taken back).
    private func updateLocalRole() {
        guard !isPreview, rolesSupported, let role = MeetingRole.parse(room.localParticipant.attributes["role"]), role != localRole else { return }
        localRole = role
        canModerate = role.canModerate
        moreButton.menu = moreMenu()
        if canModerate { loadLobby() } else { applyLobby([]) }
    }

    /// "05:12": time since you joined, after a quiet (not red) dot. Online
    /// meetings have no planned end (they run until ended), so none is shown.
    private func updateClock() {
        var parts: [String] = []
        if let joinedAt {
            let seconds = max(0, Int(Date().timeIntervalSince(joinedAt)))
            parts.append(seconds >= 3600
                ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                : String(format: "%02d:%02d", seconds / 60, seconds % 60))
        }
        let text = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: MeetingStyle.speaking, .font: subtitleLabel.font as Any])
        text.append(NSAttributedString(string: parts.joined(separator: " · "), attributes: [.foregroundColor: MeetingStyle.secondaryText, .font: subtitleLabel.font as Any]))
        subtitleLabel.attributedText = text
    }

    /// Raised hands first (oldest first), then everyone by name.
    private var peopleForSheet: [MeetingPerson] {
        people.sorted { lhs, rhs in
            let left = lhs.handTime, right = rhs.handTime
            if let left, let right { return left < right }
            if (left != nil) != (right != nil) { return left != nil }
            return lhs.name < rhs.name
        }
    }

    private var localCameraTrack: LocalVideoTrack? {
        room.localParticipant.firstCameraVideoTrack as? LocalVideoTrack
    }

    // MARK: Camera quality

    private var targetCameraHeight: Int {
        MeetingCameraQuality.height(people: max(1, tileOrder.count), thermal: ProcessInfo.processInfo.thermalState.rawValue)
    }

    /// 1080p with one or two people, 720p with more, less when hot. A new
    /// target must hold for 8 seconds (people come and go), except heat.
    private func adjustCameraQuality(people: Int) {
        guard !isPreview, let current = cameraHeight, qualityTask == nil,
              room.localParticipant.isCameraEnabled(),
              let capturer = localCameraTrack?.capturer as? CameraCapturer else { return }
        let target = MeetingCameraQuality.height(people: max(1, people), thermal: ProcessInfo.processInfo.thermalState.rawValue)
        guard target != current else { pendingQuality = nil; return }
        let now = Date()
        guard let pending = pendingQuality, pending.height == target else {
            pendingQuality = (target, now)
            if ProcessInfo.processInfo.thermalState.rawValue < 2 { return }
            return applyCameraQuality(target, capturer: capturer)
        }
        guard now.timeIntervalSince(pending.since) >= 8 else { return }
        applyCameraQuality(target, capturer: capturer)
    }

    private func applyCameraQuality(_ height: Int, capturer: CameraCapturer) {
        pendingQuality = nil
        cameraHeight = height
        let options = CameraCaptureOptions(position: capturer.position, dimensions: Self.dimensions(height: height))
        qualityTask = Task { @MainActor [weak self] in
            _ = try? await capturer.set(options: options)
            self?.qualityTask = nil
        }
    }

    // MARK: Stage

    /// Keeps one tile per person (reused, so video does not restart).
    private func syncTiles(_ ids: [String]) {
        tileOrder = ids
        let keep = Set(ids)
        for (id, tile) in tiles where !keep.contains(id) { tile.removeFromSuperview() }
        tiles = tiles.filter { keep.contains($0.key) }
        for id in ids where tiles[id] == nil {
            let tile = OnlineMeetingTile()
            tile.alpha = 0
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragCornerPicture(_:)))
            pan.delegate = self
            tile.addGestureRecognizer(pan)
            tile.menuProvider = { [weak self] in self?.tileMenu(id) }
            tiles[id] = tile
            tileScroll.addSubview(tile)
        }
    }

    /// Long press on a tile: "Ghim" (large, first) or "Bỏ ghim".
    private func tileMenu(_ id: String) -> UIMenu? {
        guard tileOrder.count >= 2 else { return nil }
        let pinned = pinnedID == id
        return UIMenu(children: [UIAction(
            title: pinned ? "Bỏ ghim" : "Ghim",
            image: UIImage(systemName: pinned ? "pin.slash" : "pin")
        ) { [weak self] _ in self?.togglePin(id) }])
    }

    private func togglePin(_ id: String) {
        pinnedID = pinnedID == id ? nil : id
        announce(pinnedID == nil ? "Đã bỏ ghim" : "Đã ghim")
        refresh()
    }

    private var isPairLayout: Bool { !sharing && tileOrder.count == 2 }

    /// Two people: the small corner picture (you, or the other person when
    /// you pinned yourself).
    private var cornerID: String? {
        guard isPairLayout else { return nil }
        if pinnedID == Self.localID { return tileOrder.first { $0 != Self.localID } }
        return Self.localID
    }

    /// The part of the screen between the header and the buttons, in the
    /// stage's coordinates (the stage covers the whole screen).
    private var openArea: CGRect {
        let bounds = stage.bounds
        let top = header.frame.maxY + 12
        let bottom = controls.isHidden ? view.safeAreaLayoutGuide.layoutFrame.maxY - 8 : controls.frame.minY - 14
        let guide = view.safeAreaLayoutGuide.layoutFrame
        return CGRect(x: max(8, guide.minX + 8), y: top, width: min(bounds.width, guide.maxX) - max(8, guide.minX + 8) - 8, height: max(80, bottom - top))
    }

    private func place(_ tile: OnlineMeetingTile, in container: UIView) {
        if tile.superview !== container { container.addSubview(tile) }
    }

    /// Alone: you fill the screen. Two people: the other person fills it and
    /// you are a small picture in a corner. More: a grid between the header
    /// and the buttons (scrolls past nine). Screen share or a pinned person:
    /// that on top, people in a strip.
    private func layoutStage() {
        let bounds = stage.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        let area = openArea
        let gap: CGFloat = 8
        let ids = tileOrder
        let clear = UIEdgeInsets(top: area.minY, left: 0, bottom: bounds.maxY - area.maxY, right: 0)
        let spotlight = spotlightID.flatMap { ids.contains($0) ? $0 : nil }
        if sharing || spotlight != nil {
            let strip = min(140, max(96, (area.height * 0.24).rounded()))
            let big = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height - strip - gap)
            screenContainer.frame = sharing ? big : CGRect(x: area.minX, y: area.minY, width: area.width, height: 0)
            featured.frame = spotlight != nil ? big : .zero
            tileScroll.frame = CGRect(x: area.minX, y: area.maxY - strip, width: area.width, height: strip)
            let stripIDs = ids.filter { $0 != spotlight }
            let width = (strip * 0.8).rounded()
            let used = max(0, CGFloat(stripIDs.count) * (width + gap) - gap)
            visibleSlots = (spotlight != nil ? 1 : 0) + max(1, Int((area.width + gap) / (width + gap)))
            // Few people: the strip is centred under the screen, not left-aligned.
            let lead = max(0, ((area.width - used) / 2).rounded())
            for (index, id) in stripIDs.enumerated() {
                guard let tile = tiles[id] else { continue }
                place(tile, in: tileScroll)
                tile.compact = true
                tile.fullBleed = false
                tile.floating = false
                tile.overlayInsets = .zero
                tile.frame = CGRect(x: lead + CGFloat(index) * (width + gap), y: 0, width: width, height: strip)
            }
            tileScroll.contentSize = CGSize(width: used + lead, height: strip)
            if let spotlight, let tile = tiles[spotlight] {
                place(tile, in: featured)
                tile.compact = false
                tile.fullBleed = false
                tile.floating = false
                tile.overlayInsets = .zero
                tile.frame = featured.bounds
            }
            return
        }
        featured.frame = .zero
        screenContainer.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: 0)
        tileScroll.frame = bounds
        if ids.count <= 2 {
            visibleSlots = 2
            tileScroll.contentSize = bounds.size
            let corner = cornerID
            for id in ids {
                guard let tile = tiles[id] else { continue }
                place(tile, in: tileScroll)
                let isCorner = ids.count == 2 && id == corner
                tile.compact = isCorner
                tile.fullBleed = !isCorner
                tile.floating = isCorner
                guard isCorner else {
                    tile.overlayInsets = clear
                    tile.frame = bounds
                    tileScroll.sendSubviewToBack(tile)
                    continue
                }
                tile.overlayInsets = .zero
                guard !pipDragging else { continue }
                let width = min(120, (area.width * 0.3).rounded())
                let height = (width * 1.42).rounded()
                let inset: CGFloat = 4
                tile.frame = CGRect(x: pipLeft ? area.minX + inset : area.maxX - width - inset,
                                    y: pipTop ? area.minY + inset : area.maxY - height - inset,
                                    width: width, height: height)
                tileScroll.bringSubviewToFront(tile)
            }
            return
        }
        let columns = ids.count <= 4 ? 2 : 3
        let rows = (ids.count + columns - 1) / columns
        let width = ((area.width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        let fit = (area.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        let height = max(min(fit, width * 1.4), width * 0.9).rounded(.down)
        let total = CGFloat(rows) * height + CGFloat(rows - 1) * gap
        let top = area.minY + max(0, (area.height - total) / 2)
        visibleSlots = max(1, Int((area.height + gap) / (height + gap))) * columns
        for (index, id) in ids.enumerated() {
            guard let tile = tiles[id] else { continue }
            place(tile, in: tileScroll)
            let row = index / columns, column = index % columns
            let inRow = min(columns, ids.count - row * columns)
            let left = area.minX + (area.width - CGFloat(inRow) * width - CGFloat(inRow - 1) * gap) / 2
            tile.compact = columns == 3
            tile.fullBleed = false
            tile.floating = false
            tile.overlayInsets = .zero
            tile.frame = CGRect(x: left + CGFloat(column) * (width + gap), y: top + CGFloat(row) * (height + gap), width: width, height: height)
        }
        tileScroll.contentSize = CGSize(width: bounds.width, height: max(bounds.height, top + total + (bounds.maxY - area.maxY)))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // Only the corner picture is dragged; in a grid the stage scrolls.
        guard gestureRecognizer is UIPanGestureRecognizer, let view = gestureRecognizer.view else { return true }
        guard let corner = cornerID, let tile = tiles[corner] else { return false }
        return view === tile
    }

    @objc private func dragCornerPicture(_ pan: UIPanGestureRecognizer) {
        guard let tile = pan.view else { return }
        switch pan.state {
        case .began:
            pipDragging = true
        case .changed:
            let move = pan.translation(in: tileScroll)
            tile.center = CGPoint(x: tile.center.x + move.x, y: tile.center.y + move.y)
            pan.setTranslation(.zero, in: tileScroll)
        default:
            pipDragging = false
            pipLeft = tile.center.x < openArea.midX
            pipTop = tile.center.y < openArea.midY
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4) {
                self.layoutStage()
            }
        }
    }

    // MARK: Shared screen full screen

    @objc private func openScreenViewer() {
        guard sharing, screenViewer == nil, presentedViewController == nil,
              let sharer = people.first(where: { !$0.isLocal && $0.sharing }) else { return }
        let viewer = MeetingScreenViewer(name: sharer.name)
        viewer.update(track: sharer.screen, name: sharer.name)
        #if DEBUG
        if simulation != nil { viewer.simulated = true }
        #endif
        viewer.modalPresentationStyle = .fullScreen
        screenViewer = viewer
        present(viewer, animated: true)
    }

    // MARK: Actions

    private func toggleMicrophone() {
        if sameRoom {
            let alert = UIAlertController(title: MeetingSameRoomText.micAlertTitle, message: MeetingSameRoomText.micAlertMessage, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
            alert.addAction(UIAlertAction(title: "Tắt chế độ và bật micro", style: .default) { [weak self] _ in
                self?.setSameRoom(false, micro: true)
            })
            topPresenter.present(alert, animated: true)
            return
        }
        #if DEBUG
        if let simulation {
            simulation.micOn.toggle()
            refresh()
            return
        }
        #endif
        let local = room.localParticipant
        Task { @MainActor in
            do {
                try await local.setMicrophone(enabled: !local.isMicrophoneEnabled())
                micWarning = nil
            } catch {
                presentPermissionAlert("Không đổi được micro. Hãy cho phép dùng micro trong Cài đặt.")
            }
            refresh()
        }
    }

    private func toggleCamera() {
        #if DEBUG
        if let simulation {
            simulation.cameraOn.toggle()
            refresh()
            return
        }
        #endif
        let local = room.localParticipant
        Task { @MainActor in
            do {
                if local.isCameraEnabled() {
                    try await local.setCamera(enabled: false)
                } else {
                    let height = targetCameraHeight
                    try await local.setCamera(
                        enabled: true,
                        captureOptions: CameraCaptureOptions(dimensions: Self.dimensions(height: height)),
                        publishOptions: Self.publishOptions(height: height)
                    )
                    cameraHeight = height
                }
                cameraWarning = nil
            } catch {
                presentPermissionAlert("Không đổi được camera. Hãy cho phép dùng camera trong Cài đặt.")
            }
            refresh()
        }
    }

    /// An alert with "Mở Cài đặt" (a refused micro or camera).
    private func presentPermissionAlert(_ message: String) {
        let alert = UIAlertController(title: "Họp trực tuyến", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Đã hiểu", style: .cancel))
        alert.addAction(UIAlertAction(title: "Mở Cài đặt", style: .default) { _ in MeetingPermissions.openSettings() })
        topPresenter.present(alert, animated: true)
    }

    // MARK: Chat

    private var ownIdentity: String {
        #if DEBUG
        if simulation != nil { return MeetingSimulation.ownIdentity }
        #endif
        return room.localParticipant.identity?.stringValue ?? ""
    }

    /// A live chat packet (already known to come from the server): only a
    /// well-formed message is used.
    private func receivedChat(_ data: Data) {
        guard let message = MeetingChatPackets.message(data, fromParticipant: false) else { return }
        addChat([message], countUnread: true)
        // A long message arrives as a preview: fetch the full text.
        if message.truncated == true { loadChat(full: true) }
    }

    /// The history: all of it, or only what came after the last message
    /// (after a reconnect; older servers send everything, merged the same).
    private func loadChat(full: Bool) {
        guard !isPreview else { return }
        let after = full ? nil : chatMessages.last?.id
        Task { @MainActor [weak self] in
            guard let self, let history = try? await MeetingChat.history(token: self.apiToken, after: after) else { return }
            self.addChat(history, countUnread: !full)
        }
    }

    private func addChat(_ incoming: [MeetingChat.Message], countUnread: Bool) {
        var byId = Dictionary(chatMessages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh: [MeetingChat.Message] = []
        var changed = false
        for message in incoming where !message.id.isEmpty {
            if let known = byId[message.id] {
                // The full text replaces the preview of a long message.
                if known.truncated == true && message.truncated != true {
                    byId[message.id] = message
                    changed = true
                }
            } else {
                byId[message.id] = message
                fresh.append(message)
                changed = true
            }
        }
        guard changed else { return }
        chatMessages = MeetingChatPackets.sorted(Array(byId.values))
        let own = ownIdentity
        let others = fresh.filter { $0.employeeId != own || own.isEmpty }
        if countUnread && chatSheet == nil && !others.isEmpty {
            unreadChat += others.count
            // A preview of the newest message; tap it to open the chat.
            if let last = MeetingChatPackets.sorted(others).last {
                showToast(MeetingChatPackets.preview(last), symbol: "bubble.left.fill") { [weak self] in self?.toggleChat() }
            }
        }
        chatButton.setBadge(unreadChat)
        chatSheet?.show(chatMessages, own: own)
    }

    private func toggleChat() {
        if chatSheet != nil {
            dismiss(animated: true)
            return
        }
        unreadChat = 0
        chatButton.setBadge(0)
        let sheet = MeetingChatSheet()
        sheet.onSend = { [weak self] text, clientID, done in
            guard let self else { return }
            #if DEBUG
            if let simulation = self.simulation {
                self.addChat([simulation.message(text, mine: true)], countUnread: false)
                done(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    guard let self, let simulation = self.simulation else { return }
                    self.addChat([simulation.message("Đã nhận: \(text)", mine: false)], countUnread: true)
                }
                return
            }
            #endif
            Task { @MainActor in
                do {
                    let sent = try await MeetingChat.send(token: self.apiToken, text: text, clientId: clientID)
                    self.addChat([sent], countUnread: false)
                    done(nil)
                } catch {
                    done(error.localizedDescription)
                }
            }
        }
        sheet.onToggleMicrophone = { [weak self] in self?.toggleMicrophone() }
        sheet.show(chatMessages, own: ownIdentity)
        sheet.setMicrophone(on: people.first(where: \.isLocal)?.micOn ?? false)
        chatSheet = sheet
        // Half height leaves the video visible and usable above the chat;
        // the micro is in the sheet's bar (the sheet covers the buttons).
        presentSheet(sheet, detents: [.medium(), .large()], undimmedMedium: true)
    }

    /// Meeting sheets: dark like the meeting, the app's red for actions. An
    /// open sheet (the chat) closes first, so the people list can follow it.
    private func presentSheet(_ root: UIViewController, detents: [UISheetPresentationController.Detent], undimmedMedium: Bool = false) {
        let navigation = UINavigationController(rootViewController: root)
        MeetingStyle.applySheetStyle(navigation)
        if let controller = navigation.sheetPresentationController {
            controller.detents = detents
            controller.prefersGrabberVisible = true
            controller.preferredCornerRadius = 24
            if undimmedMedium { controller.largestUndimmedDetentIdentifier = .medium }
        }
        if let presented = presentedViewController {
            guard !presented.isBeingDismissed else { return }
            presented.dismiss(animated: true) { [weak self] in
                guard let self, self.presentedViewController == nil, !self.leaving else { return }
                self.present(navigation, animated: true)
            }
            return
        }
        present(navigation, animated: true)
    }

    private func showPeople() {
        let sheet = MeetingPeopleSheet()
        sheet.onMuteAll = { [weak self] in self?.confirmMuteAll() }
        sheet.onMute = { [weak self] identity, name in self?.confirmMute(identity: identity, name: name) }
        sheet.onRemove = { [weak self] identity, name in self?.confirmRemove(identity: identity, name: name) }
        sheet.onCohost = { [weak self] identity, name, on in self?.setCohost(identity: identity, name: name, on: on) }
        sheet.onPin = { [weak self] identity, isSelf in self?.togglePin(isSelf ? Self.localID : identity) }
        sheet.onInvite = { [weak self] in self?.showInvitePicker() }
        sheet.onShare = { [weak self] source in self?.shareLink(source: source) }
        sheet.onInviteGuest = { [weak self] source in self?.inviteGuest(source: source) }
        peopleSheet = sheet
        sheet.update(people: peopleForSheet, canModerate: canModerate, localRole: localRole, rolesSupported: rolesSupported)
        sheet.setInviteActions(invite: canInvite, share: shareURL != nil, guest: canInviteGuests)
        presentSheet(sheet, detents: [.medium(), .large()])
    }

    /// Still in the meeting (the list may have changed since the tap).
    private func isPresent(_ identity: String) -> Bool {
        people.contains { !$0.isLocal && $0.identity == identity }
    }

    private func confirmMuteAll() {
        let alert = UIAlertController(
            title: "Tắt micro của mọi người?",
            message: "Mọi người (trừ người chủ trì) sẽ bị tắt micro. Mỗi người vẫn có thể tự bật lại.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Tắt mic tất cả", style: .destructive) { [weak self] _ in
            self?.control("mute-all", body: [:], done: "Đã tắt mic của mọi người.")
        })
        topPresenter.present(alert, animated: true)
    }

    private func confirmMute(identity: String, name: String) {
        let alert = UIAlertController(title: "Tắt micro của \(name)?", message: "Chỉ \(name) mới bật lại được.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Tắt mic", style: .destructive) { [weak self] _ in
            guard let self, self.isPresent(identity) else { return }
            self.control("mute", body: ["identity": identity], done: nil)
        })
        topPresenter.present(alert, animated: true)
    }

    private func confirmRemove(identity: String, name: String) {
        let alert = UIAlertController(title: "Mời \(name) ra khỏi phòng?", message: "Người này sẽ bị ngắt khỏi cuộc họp và không vào lại được.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Mời ra", style: .destructive) { [weak self] _ in
            guard let self, self.isPresent(identity) else { return }
            self.control("remove", body: ["identity": identity], done: nil)
        })
        topPresenter.present(alert, animated: true)
    }

    /// The host gives or takes back co-host (the server tells that person).
    private func setCohost(identity: String, name: String, on: Bool) {
        guard isPresent(identity) else { return }
        control("cohost", body: ["identity": identity, "on": on], done: nil) { [weak self] in
            self?.showToast(on ? "Đã giao quyền đồng chủ trì cho \(name)" : "Đã thu hồi quyền đồng chủ trì của \(name)")
        }
    }

    /// The open sheet when there is one, otherwise this screen.
    private var topPresenter: UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    /// Moderator controls through the API (the server does them in LiveKit).
    private func control(_ action: String, body: [String: Any], done: String?, then: (() -> Void)? = nil) {
        #if DEBUG
        if let simulation {
            simulation.control(action, identity: body["identity"] as? String, on: body["on"] as? Bool)
            if let done { topPresenter.present(OnlineMeetingJoinUI.alert(done), animated: true) }
            then?()
            refresh()
            return
        }
        #endif
        Task { @MainActor in
            do {
                try await MeetingControl.post(action, body: body, token: apiToken)
                if let done { topPresenter.present(OnlineMeetingJoinUI.alert(done), animated: true) }
                then?()
            } catch {
                topPresenter.present(OnlineMeetingJoinUI.alert(error.localizedDescription), animated: true)
            }
            refresh()
        }
    }

    private func toggleHand() {
        #if DEBUG
        if let simulation {
            simulation.handTime = simulation.handTime == nil ? Date().timeIntervalSince1970 : nil
            announce(simulation.handTime == nil ? "Bạn đã hạ tay" : "Bạn đã giơ tay")
            refresh()
            return
        }
        #endif
        guard !handBusy else { return }
        handBusy = true
        let raise = !MeetingReactions.handRaised(room.localParticipant)
        Task { @MainActor in
            defer { handBusy = false }
            do {
                try await MeetingControl.post("hand", body: ["raised": raise], token: apiToken)
                announce(raise ? "Bạn đã giơ tay" : "Bạn đã hạ tay")
            } catch {
                present(OnlineMeetingJoinUI.alert(error.localizedDescription), animated: true)
            }
            refresh()
        }
    }

    // MARK: Lobby (external guests), notices, joins and leaves

    private func lobbyChanged(_ data: Data) {
        guard canModerate, rolesSupported else { return }
        if MeetingLobby.waiting(data) == 0 { applyLobby([]) } else { loadLobby() }
    }

    private func loadLobby() {
        guard canModerate, rolesSupported, !lobbyLoading, inMeeting else { return }
        #if DEBUG
        if let simulation { return applyLobby(simulation.lobby) }
        #endif
        guard !isPreview else { return }
        lobbyLoading = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.lobbyLoading = false }
            guard let data = try? await MeetingControl.get("lobby", token: self.apiToken) else { return }
            self.applyLobby(MeetingLobby.guests(data))
        }
    }

    private func applyLobby(_ guests: [MeetingLobbyGuest]) {
        let known = Set(lobbyGuests.map(\.id))
        let newcomers = guests.filter { !known.contains($0.id) }
        lobbyGuests = canModerate ? guests : []
        lobbyCard.show(lobbyGuests)
        lobbyCard.isHidden = lobbyGuests.isEmpty
        lobbySheet?.show(lobbyGuests)
        if !newcomers.isEmpty, let text = MeetingLobby.bannerText(lobbyGuests) { announce(text) }
    }

    private func showLobby() {
        let sheet = MeetingLobbySheet()
        sheet.onAdmit = { [weak self] guest in self?.decide(guest, admit: true) }
        sheet.onDeny = { [weak self] guest in self?.decide(guest, admit: false) }
        sheet.show(lobbyGuests)
        lobbySheet = sheet
        presentSheet(sheet, detents: [.medium(), .large()])
    }

    /// "Cho vào" / "Từ chối" a waiting guest.
    private func decide(_ guest: MeetingLobbyGuest, admit: Bool) {
        #if DEBUG
        if let simulation {
            simulation.decide(guest.id, admit: admit)
            applyLobby(simulation.lobby)
            if admit { someoneJoined("\(guest.name) (Khách)") }
            refresh()
            return
        }
        #endif
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await MeetingControl.post(admit ? "lobby/admit" : "lobby/deny", body: ["id": guest.id], token: self.apiToken)
                self.applyLobby(self.lobbyGuests.filter { $0.id != guest.id })
                if !admit { self.showToast("Đã từ chối \(guest.name)") }
            } catch {
                self.topPresenter.present(OnlineMeetingJoinUI.alert(error.localizedDescription), animated: true)
            }
            self.loadLobby()
        }
    }

    /// `sukavina.notice`: "<người> đã tắt micro của bạn", co-host given or taken.
    private func receivedNotice(_ data: Data) {
        guard let text = MeetingNotice.message(data, localIdentity: ownIdentity) else { return }
        showToast(text, symbol: "info.circle.fill")
        refresh()
    }

    private func someoneJoined(_ name: String) {
        guard Date() > announceJoinsAfter, !name.isEmpty else { return }
        showToast(MeetingCallText.joined(name), symbol: "person.fill.badge.plus")
    }

    private func someoneLeft(_ name: String) {
        guard Date() > announceJoinsAfter, !name.isEmpty else { return }
        showToast(MeetingCallText.left(name), symbol: "person.fill.badge.minus")
    }

    /// A short note under the header (and read by VoiceOver); with `action`
    /// it can be tapped (the chat preview opens the chat).
    private func showToast(_ text: String, symbol: String? = nil, action: (() -> Void)? = nil) {
        let toast = MeetingToastView(text: text, symbol: symbol, action: action)
        if toasts.arrangedSubviews.count >= 3 { toasts.arrangedSubviews.first?.removeFromSuperview() }
        toasts.addArrangedSubview(toast)
        toast.alpha = 0
        UIView.animate(withDuration: 0.25) { toast.alpha = 1 }
        announce(text)
        // A timer, not a delayed animation (which keeps the screen "busy").
        var visible: TimeInterval = 4
        #if DEBUG
        if simulation != nil { visible = 8 }
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + visible) { [weak toast] in
            guard let toast, toast.superview != nil else { return }
            UIView.animate(withDuration: 0.4) { toast.alpha = 0 } completion: { _ in toast.removeFromSuperview() }
        }
    }

    private func announce(_ text: String) {
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    // MARK: Reactions

    private func sendReaction(_ emoji: String) {
        #if DEBUG
        if simulation != nil {
            showReaction(emoji, from: "Bạn")
            return
        }
        #endif
        guard let data = try? JSONSerialization.data(withJSONObject: ["emoji": emoji]) else { return }
        let local = room.localParticipant
        Task { @MainActor in
            do {
                try await local.publish(data: data, options: DataPublishOptions(topic: MeetingReactions.topic, reliable: true))
                showReaction(emoji, from: "Bạn")
            } catch {
                present(OnlineMeetingJoinUI.alert("Không gửi được cảm xúc."), animated: true)
            }
        }
    }

    private func showReaction(_ emoji: String, from name: String) {
        let bubble = MeetingPill(font: .systemFont(ofSize: 15, weight: .semibold), radius: 16)
        let text = NSMutableAttributedString(string: emoji + " ", attributes: [.font: UIFont.systemFont(ofSize: 22)])
        text.append(NSAttributedString(string: name, attributes: [.font: UIFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: UIColor.white]))
        bubble.label.attributedText = text
        if reactionsStack.arrangedSubviews.count >= 5 { reactionsStack.arrangedSubviews.first?.removeFromSuperview() }
        reactionsStack.addArrangedSubview(bubble)
        bubble.alpha = 0
        bubble.transform = CGAffineTransform(translationX: 0, y: 16)
        UIView.animate(withDuration: 0.25) { bubble.alpha = 1; bubble.transform = .identity }
        // A timer, not a delayed animation: a 3-second animation keeps the
        // screen "busy" for accessibility and UI tests the whole time.
        var visible: TimeInterval = 2.8
        #if DEBUG
        // Simulated meeting (UI tests): one screen snapshot can take about as
        // long as the bubble lives on a slow simulator, so keep it longer.
        if simulation != nil { visible = 8 }
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + visible) { [weak bubble] in
            guard let bubble, bubble.superview != nil else { return }
            UIView.animate(withDuration: 0.5) { bubble.alpha = 0 } completion: { _ in bubble.removeFromSuperview() }
        }
    }

    // MARK: "Thêm" menu and devices

    private func moreMenu() -> UIMenu {
        let reactions = UIMenu(title: "Cảm xúc", image: UIImage(systemName: "face.smiling"), children: MeetingReactions.allowed.map { emoji in
            UIAction(title: emoji) { [weak self] _ in self?.sendReaction(emoji) }
        })
        let people = UIAction(title: "Mọi người", image: UIImage(systemName: "person.2.fill")) { [weak self] _ in self?.showPeople() }
        let devices = UIAction(title: "Thiết bị", image: UIImage(systemName: "gearshape.fill")) { [weak self] _ in self?.showDevices() }
        // Built each time the menu opens, so it says "Dừng" while sharing.
        let screen = UIDeferredMenuElement.uncached { completion in
            let sharing = BroadcastManager.shared.isBroadcasting
            completion([UIAction(
                title: sharing ? "Dừng chia sẻ màn hình" : "Chia sẻ màn hình",
                image: UIImage(systemName: sharing ? "rectangle.on.rectangle.slash" : "rectangle.on.rectangle"),
                attributes: sharing ? .destructive : []
            ) { [weak self] _ in self?.toggleScreenShare() }])
        }
        // Built each time too, so its checkmark shows whether it is on.
        let sameRoomItem = UIDeferredMenuElement.uncached { [weak self] completion in
            let on = self?.sameRoom == true
            completion([UIAction(
                title: MeetingSameRoomText.menuTitle,
                image: UIImage(systemName: on ? "speaker.slash.fill" : "speaker.wave.2.fill"),
                state: on ? .on : .off
            ) { [weak self] _ in self?.setSameRoom(!on) }])
        }
        // Everyone (not only the organiser) can invite and share the link,
        // once the details have said so (the menu is rebuilt then: plain
        // items, so the open menu never changes under the finger).
        var inviteItems: [UIMenuElement] = []
        if canInvite {
            inviteItems.append(UIAction(title: "Mời thêm người", image: UIImage(systemName: "person.badge.plus")) { [weak self] _ in
                self?.showInvitePicker()
            })
        }
        if shareURL != nil {
            inviteItems.append(UIAction(title: "Chia sẻ link", image: UIImage(systemName: "link")) { [weak self] _ in
                self?.shareLink(source: self?.moreButton)
            })
        }
        if canInviteGuests {
            inviteItems.append(UIAction(title: "Mời khách ngoài công ty", image: UIImage(systemName: "person.crop.circle.badge.plus")) { [weak self] _ in
                self?.inviteGuest(source: self?.moreButton)
            })
        }
        let before: [UIMenuElement] = [screen, sameRoomItem, reactions, people]
        return UIMenu(children: before + inviteItems + [devices])
    }

    // MARK: "Ngồi cùng phòng"

    /// Two devices in one room echo: this one stops sending (micro off) and
    /// playing (every remote audio track at volume 0, also ones subscribed
    /// later). Off gives back the volume and the micro as it was, or turns
    /// the micro on when `micro` is true.
    private func setSameRoom(_ on: Bool, micro: Bool? = nil) {
        guard on != sameRoom else { return }
        let local = room.localParticipant
        #if DEBUG
        if let simulation {
            if on { micBeforeSameRoom = simulation.micOn }
            sameRoom = on
            simulation.micOn = on ? false : (micro ?? micBeforeSameRoom)
            refresh()
            return
        }
        #endif
        if on { micBeforeSameRoom = isPreview ? true : local.isMicrophoneEnabled() }
        sameRoom = on
        events.silenceRemoteAudio = on
        applyRemoteVolume()
        refresh()
        // The preview has no meeting to publish a micro to.
        guard !isPreview else { return }
        let wantMicro = on ? false : (micro ?? micBeforeSameRoom)
        Task { @MainActor in
            if local.isMicrophoneEnabled() != wantMicro {
                do {
                    try await local.setMicrophone(enabled: wantMicro)
                } catch {
                    if wantMicro { presentPermissionAlert("Không bật được micro. Hãy cho phép dùng micro trong Cài đặt.") }
                }
            }
            refresh()
        }
    }

    private func applyRemoteVolume() {
        let volume: Double = sameRoom ? 0 : 1
        for participant in room.remoteParticipants.values {
            for publication in participant.audioTracks {
                (publication.track as? RemoteAudioTrack)?.volume = volume
            }
        }
    }

    /// The server saw others in this meeting on the same network: maybe the
    /// same room. Asked once, after joining.
    private func askAboutNearbyPeople() {
        guard !sameRoom, let message = MeetingSameRoomText.nearbyMessage(join.nearby) else { return }
        let alert = UIAlertController(title: MeetingSameRoomText.nearbyTitle, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Không, tôi ngồi riêng", style: .cancel))
        alert.addAction(UIAlertAction(title: "Bật Ngồi cùng phòng", style: .default) { [weak self] _ in
            self?.setSameRoom(true)
        })
        topPresenter.present(alert, animated: true)
    }

    /// "Cuộc họp được ghi âm…" for about 8 seconds after joining.
    private func noteRecordingIfNeeded() {
        guard join.recording else { return }
        recordingNoteUntil = Date().addingTimeInterval(8)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.2) { [weak self] in self?.refresh() }
    }

    /// The iPhone's own screen: iOS asks which broadcast to start (the
    /// "Sukavina chia sẻ màn hình" extension); LiveKit then publishes the
    /// frames as this meeting's screen share and unpublishes them when it ends.
    private func toggleScreenShare() {
        // The preview has no meeting to share into.
        guard !isPreview else { return }
        BroadcastManager.shared.shouldPublishTrack = true
        if BroadcastManager.shared.isBroadcasting {
            BroadcastManager.shared.requestStop()
        } else {
            BroadcastManager.shared.requestActivation()
        }
    }

    /// Leaving or losing the meeting ends the iPhone's broadcast too (it
    /// would otherwise keep recording the screen for nobody).
    private func stopScreenBroadcast() {
        guard !isPreview, BroadcastManager.shared.isBroadcasting else { return }
        BroadcastManager.shared.requestStop()
    }

    private func showDevices() {
        let sheet = MeetingDevicesSheet(blurOn: blurOn)
        sheet.onSwitchCamera = { [weak self] in self?.switchCamera() }
        sheet.onBlur = { [weak self] on in self?.setBlur(on) }
        presentSheet(sheet, detents: [.medium()])
    }

    private func switchCamera() {
        // The preview has no camera.
        guard !isPreview else { return }
        guard let capturer = localCameraTrack?.capturer as? CameraCapturer else {
            topPresenter.present(OnlineMeetingJoinUI.alert("Hãy bật camera trước khi đổi camera."), animated: true)
            return
        }
        Task { @MainActor in
            do { _ = try await capturer.switchCameraPosition() } catch {
                topPresenter.present(OnlineMeetingJoinUI.alert("Không đổi được camera."), animated: true)
            }
        }
    }

    private func setBlur(_ on: Bool) {
        blurOn = on
        if on {
            let processor = blurProcessor ?? BackgroundBlurVideoProcessor()
            blurProcessor = processor
            localCameraTrack?.processor = processor
        } else {
            localCameraTrack?.processor = nil
        }
    }

    // MARK: Phone calls, heat, coming back from Settings

    private func observeSystem() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated { self?.audioInterrupted(type) }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.adjustCameraQuality(people: self.tileOrder.count)
            }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        })
    }

    /// A phone call (or another app's audio session) takes the audio: the
    /// micro goes off and the note says so; afterwards the audio comes back
    /// and the micro stays off until you turn it on.
    private func audioInterrupted(_ type: AVAudioSession.InterruptionType?) {
        guard !isPreview, joinedAt != nil, !leaving, let type else { return }
        switch type {
        case .began:
            guard !callInterrupted else { return }
            callInterrupted = true
            let local = room.localParticipant
            if local.isMicrophoneEnabled() {
                Task { @MainActor in
                    try? await local.setMicrophone(enabled: false)
                    self.refresh()
                }
            }
            do {
                try AudioManager.shared.setEngineAvailability(AudioEngineAvailability.none)
                engineDisabledForCall = true
            } catch {
                engineDisabledForCall = false
            }
            announce(MeetingCallText.callInterrupted)
            refresh()
        case .ended:
            endCallInterruption()
        @unknown default:
            break
        }
    }

    private func endCallInterruption() {
        if engineDisabledForCall {
            try? AudioManager.shared.setEngineAvailability(.default)
            engineDisabledForCall = false
        }
        guard callInterrupted else { return }
        callInterrupted = false
        showToast(MeetingCallText.callEnded, symbol: "phone.fill")
        refresh()
    }

    private func becameActive() {
        guard !leaving else { return }
        // Back from Settings: a micro or camera allowed there works now.
        if micWarning != nil, MeetingPermissions.microphone == .granted { micWarning = nil }
        if cameraWarning != nil, AVCaptureDevice.authorizationStatus(for: .video) == .authorized { cameraWarning = nil }
        // The end of a call is not always told to an app in the background.
        if callInterrupted { endCallInterruption() }
        refresh()
    }

    // MARK: Picture in Picture

    /// The active speaker (or the shared screen) in a floating window while
    /// the app is in the background, as in FaceTime. iOS 15+ video-call PiP.
    private func setUpPictureInPicture() {
        guard pictureInPicture == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        pipContent.preferredContentSize = CGSize(width: 1080, height: 1920)
        pipContent.view.backgroundColor = MeetingStyle.tile
        pipName.font = .systemFont(ofSize: 28, weight: .bold)
        pipName.textColor = .white
        pipName.textAlignment = .center
        pipName.numberOfLines = 3
        pipVideo.layoutMode = .fit
        pipVideo.renderMode = .sampleBuffer
        pipVideo.isHidden = true
        [pipName, pipVideo].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            pipContent.view.addSubview($0)
        }
        NSLayoutConstraint.activate([
            pipVideo.topAnchor.constraint(equalTo: pipContent.view.topAnchor),
            pipVideo.bottomAnchor.constraint(equalTo: pipContent.view.bottomAnchor),
            pipVideo.leadingAnchor.constraint(equalTo: pipContent.view.leadingAnchor),
            pipVideo.trailingAnchor.constraint(equalTo: pipContent.view.trailingAnchor),
            pipName.centerYAnchor.constraint(equalTo: pipContent.view.centerYAnchor),
            pipName.leadingAnchor.constraint(equalTo: pipContent.view.leadingAnchor, constant: 12),
            pipName.trailingAnchor.constraint(equalTo: pipContent.view.trailingAnchor, constant: -12),
        ])
        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: stage, contentViewController: pipContent)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pictureInPicture = controller
    }

    private func updatePictureInPicture(_ people: [MeetingPerson], sharer: MeetingPerson?) {
        guard pictureInPicture != nil else { return }
        let others = people.filter { !$0.isLocal }
        let speaker = others.first(where: \.speaking)
            ?? others.max { (lastSpoke[$0.id] ?? .distantPast) < (lastSpoke[$1.id] ?? .distantPast) }
        let track = sharer?.screen ?? speaker?.camera
        if pipVideo.track !== track { pipVideo.track = track }
        pipVideo.isHidden = track == nil
        pipName.text = sharer.map { "\($0.name) đang chia sẻ màn hình" } ?? speaker?.name ?? titleLabel.text
    }


    // MARK: Leaving

    /// "Rời họp": a host or co-host may also end the meeting for everyone.
    private func leaveTapped() {
        guard inMeeting, MeetingModeration.canEndForEveryone(localCanModerate: canModerate, rolesSupported: rolesSupported) else {
            return leave()
        }
        let sheet = UIAlertController(title: "Rời cuộc họp?", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Rời khỏi cuộc họp", style: .default) { [weak self] _ in self?.leave() })
        sheet.addAction(UIAlertAction(title: "Kết thúc cho mọi người", style: .destructive) { [weak self] _ in self?.confirmEndForEveryone() })
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = leaveButton
            popover.sourceRect = leaveButton.bounds
        }
        topPresenter.present(sheet, animated: true)
    }

    private func confirmEndForEveryone() {
        let alert = UIAlertController(
            title: "Kết thúc cuộc họp cho mọi người?",
            message: "Mọi người sẽ rời khỏi cuộc họp và không vào lại được.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Kết thúc", style: .destructive) { [weak self] _ in self?.endForEveryone() })
        topPresenter.present(alert, animated: true)
    }

    private func endForEveryone() {
        #if DEBUG
        if simulation != nil { return leave() }
        #endif
        Task { @MainActor in
            do {
                try await MeetingControl.post("end", body: [:], token: apiToken)
                leave()
            } catch {
                topPresenter.present(OnlineMeetingJoinUI.alert(error.localizedDescription), animated: true)
            }
        }
    }

    private func leave() {
        let already = leaving
        leaving = true
        if !already {
            connectTask?.cancel()
            Task { @MainActor [room] in await room.disconnect() }
        }
        cleanUp()
        if let presenter = presentingViewController {
            presenter.dismiss(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    /// Everything the meeting started on the phone stops (idempotent).
    private func cleanUp() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        stopScreenBroadcast()
        pathMonitor.cancel()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if engineDisabledForCall {
            try? AudioManager.shared.setEngineAvailability(.default)
            engineDisabledForCall = false
        }
        pictureInPicture?.stopPictureInPicture()
        pictureInPicture = nil
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
        MeetingOrientation.allowsLandscape = false
    }

    #if DEBUG
    /// Simulated events (UI tests): guests knocking (-UITestMeetingLobby) and
    /// a lost connection (-UITestMeetingDisconnect).
    private func scheduleSimulatedEvents(_ simulation: MeetingSimulation) {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestMeetingLobby") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.simulation === simulation else { return }
                simulation.knock()
                self.loadLobby()
            }
        }
        if arguments.contains("-UITestMeetingDisconnect") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.simulation === simulation, !self.leaving else { return }
                simulation.connected = false
                self.showEnded(MeetingEndReason.lost.message, reason: .lost)
            }
        }
    }
    #endif
}

private extension UIAlertController {
    func withTitle(_ title: String) -> UIAlertController {
        self.title = title
        return self
    }
}

extension SessionStore {
    /// POST me/meeting-bookings/{id}/join: the LiveKit address and a join
    /// token for this booking (refused outside the join window or for people
    /// not invited; the API's message is the error).
    func joinOnlineMeeting(bookingID: String) async throws -> OnlineMeetingJoin {
        #if DEBUG
        // Screenshots (MeetingRoomsPreview): refused like a server error.
        if MeetingRoomsPreview.isActive { throw NetworkError.server(MeetingRoomsPreview.joinRefusal) }
        #endif
        guard let token else { throw NetworkError.unauthorized }
        return try await APIClient.shared.request(
            // renew=1: the meeting screen asks /join again before any new
            // connect, so a 10-minute token is enough (older builds keep 6 h).
            "me/meeting-bookings/\(bookingID)/join?renew=1", method: "POST", token: token
        )
    }

    /// POST me/meeting-bookings/{id}/guest-link: the link for people outside
    /// the company (valid until the meeting ends). The server's message as-is
    /// when refused.
    func meetingGuestLink(bookingID: String) async -> Result<String, MeetingActionError> {
        #if DEBUG
        if MeetingRoomsPreview.isActive { return .failure(MeetingActionError(message: MeetingRoomsPreview.refusal)) }
        #endif
        guard let token else { return .failure(MeetingActionError(message: NetworkError.unauthorized.localizedDescription)) }
        do {
            let response: MeetingGuestLinkResponse = try await APIClient.shared.request(
                "me/meeting-bookings/\(bookingID)/guest-link", method: "POST", token: token
            )
            guard let url = MeetingInviteRules.shareURL(response.url) else {
                return .failure(MeetingActionError(message: "Chưa tạo được link mời khách. Vui lòng thử lại."))
            }
            return .success(url)
        } catch is CancellationError {
            return .failure(MeetingActionError(message: "Chưa tạo được link mời khách. Vui lòng thử lại."))
        } catch {
            return .failure(MeetingActionError(message: error.localizedDescription))
        }
    }
}

struct MeetingActionError: Error {
    let message: String
}

private struct MeetingGuestLinkResponse: Decodable {
    let url: String
}

/// Only the online meeting's shared-screen viewer turns landscape on an
/// iPhone; the rest of the app stays portrait (AppDelegate asks here).
@MainActor
enum MeetingOrientation {
    static var allowsLandscape = false

    static var mask: UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return allowsLandscape ? .allButUpsideDown : .portrait
    }

    /// Back to portrait (`landscape` false) or free to turn (true).
    static func set(landscape: Bool, from controller: UIViewController) {
        allowsLandscape = landscape
        controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        guard !landscape, UIDevice.current.userInterfaceIdiom != .pad,
              let scene = controller.view.window?.windowScene ?? activeScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
    }

    private static var activeScene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
    }
}

/// "Mời khách ngoài công ty" in the iOS 18+ meeting details.
struct MeetingGuestInviteButton: View {
    let accent: Color
    let action: (UIView?) -> Void

    var body: some View {
        Button {
            action(nil)
        } label: {
            Label("Mời khách ngoài công ty", systemImage: "person.crop.circle.badge.plus")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .tint(accent)
        .accessibilityIdentifier("Mời khách ngoài công ty")
    }
}

/// "Điểm danh" in the iOS 18+ meeting details: who joined, when, how long.
struct MeetingAttendanceSection: View {
    let entries: [MeetingAttendanceEntry]
    let accent: Color

    var body: some View {
        let rows = MeetingAttendanceText.rows(entries)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label(MeetingAttendanceText.title(entries), systemImage: "checklist")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accent)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name).font(.subheadline.weight(.semibold))
                        Text(row.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityIdentifier("Điểm danh")
        }
    }
}

/// "Điểm danh" for the iOS 16/17 UIKit details; nil when nobody joined.
@MainActor
enum MeetingAttendanceCard {
    static func make(entries: [MeetingAttendanceEntry], accent: UIColor) -> UIView? {
        let rows = MeetingAttendanceText.rows(entries)
        guard !rows.isEmpty else { return nil }
        let title = UILabel()
        title.text = MeetingAttendanceText.title(entries)
        title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .bold))
        title.adjustsFontForContentSizeCategory = true
        title.textColor = accent
        title.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [title])
        stack.axis = .vertical
        stack.spacing = 12
        for row in rows {
            let name = UILabel()
            name.text = row.name
            name.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
            name.adjustsFontForContentSizeCategory = true
            name.numberOfLines = 0
            let detail = UILabel()
            detail.text = row.detail
            detail.font = .preferredFont(forTextStyle: .caption1)
            detail.adjustsFontForContentSizeCategory = true
            detail.textColor = .secondaryLabel
            detail.numberOfLines = 0
            let item = UIStackView(arrangedSubviews: [name, detail])
            item.axis = .vertical
            item.spacing = 2
            item.isAccessibilityElement = true
            item.accessibilityLabel = "\(row.name), \(row.detail)"
            item.accessibilityTraits = .staticText
            stack.addArrangedSubview(item)
        }
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.backgroundColor = .secondarySystemGroupedBackground
        stack.layer.cornerRadius = 18
        stack.layer.cornerCurve = .continuous
        stack.accessibilityIdentifier = "Điểm danh"
        return stack
    }

    /// "Mời khách ngoài công ty" for the UIKit details (and the preview).
    static func guestButton(accent: UIColor, action: @escaping (UIButton) -> Void) -> UIButton {
        var configuration = UIButton.Configuration.tinted()
        configuration.baseBackgroundColor = accent
        configuration.baseForegroundColor = accent
        configuration.image = UIImage(systemName: "person.crop.circle.badge.plus")
        configuration.imagePadding = 8
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 12, bottom: 13, trailing: 12)
        var title = AttributedString("Mời khách ngoài công ty")
        title.font = .preferredFont(forTextStyle: .headline)
        configuration.attributedTitle = title
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "Mời khách ngoài công ty"
        button.addAction(UIAction { [weak button] _ in
            guard let button else { return }
            action(button)
        }, for: .touchUpInside)
        return button
    }
}

#if DEBUG
/// The attendance preview on iOS 16/17 (UIKit, as the real details there).
private final class MeetingAttendancePreviewController: UIViewController {
    private let entries: [MeetingAttendanceEntry]
    private let guestLink: (UIViewController, UIView?) -> Void

    init(entries: [MeetingAttendanceEntry], guestLink: @escaping (UIViewController, UIView?) -> Void) {
        self.entries = entries
        self.guestLink = guestLink
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        view.accessibilityIdentifier = "Xem trước điểm danh"
        let red = UIColor(AppTheme.red)
        let guest = MeetingAttendanceCard.guestButton(accent: red) { [weak self] button in
            guard let self else { return }
            self.guestLink(self, button)
        }
        var items: [UIView] = [guest]
        if let card = MeetingAttendanceCard.make(entries: entries, accent: red) { items.append(card) }
        let stack = UIStackView(arrangedSubviews: items)
        stack.axis = .vertical
        stack.spacing = 16
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        [scroll, stack].forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
    }
}
#endif

/// The online room card's "Tham gia ngay": your meeting that is open now.
enum OnlineMeetingCard {
    static func joinable(_ bookings: [MeetingBooking], now: Date) -> MeetingBooking? {
        bookings.first { booking in
            guard booking.isMine == true, booking.canJoin != false, !booking.id.isEmpty, booking.status == "confirmed",
                  booking.endedAt == nil, let start = booking.startDate else { return false }
            return now >= start.addingTimeInterval(-OnlineMeetingRules.joinEarly)
                && now < start.addingTimeInterval(OnlineMeetingRules.maxDuration)
        }
    }

    static func status(_ booking: MeetingBooking, now: Date) -> String {
        let live = (booking.startDate ?? now) <= now
        return "\(live ? "Đang diễn ra" : "Sắp bắt đầu") · \(MeetingPresentation.range(booking, online: true))"
    }
}

/// iOS 18+ card, next to the room photo: "● Đang diễn ra · 09:00" over a
/// "Tham gia ngay" button.
struct OnlineQuickJoinRow: View {
    @Environment(\.sessionActions) private var sessionActions
    let booking: MeetingBooking
    let now: Date
    @State private var joining = false
    @State private var errorMessage: String?
    private let green = Color(red: 0.09, green: 0.66, blue: 0.34)

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Circle()
                    .fill(green)
                    .frame(width: 7, height: 7)
                Text("\((booking.startDate ?? now) <= now ? "Đang diễn ra" : "Sắp bắt đầu") · \(MeetingPresentation.range(booking, online: true))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.text(green))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Button {
                joining = true
                Task { @MainActor in
                    errorMessage = await OnlineMeetingLauncher.join(session: sessionActions.store, bookingID: booking.id, title: booking.title)
                    joining = false
                }
            } label: {
                Label(joining ? "Đang vào…" : "Tham gia ngay", systemImage: "video.fill")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .foregroundStyle(.white)
                    .background(green)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(joining)
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #if DEBUG
        .onAppear {
            // Screenshots (MeetingRoomsPreview): "Tham gia ngay" as tapped.
            guard MeetingRoomsPreview.isActive else { return }
            MeetingRoomsPreview.join = {
                joining = true
                Task { @MainActor in
                    errorMessage = await OnlineMeetingLauncher.join(session: sessionActions.store, bookingID: booking.id, title: booking.title)
                    joining = false
                }
            }
        }
        #endif
    }
}


/// Chat inside an online meeting: stored by the API and broadcast through
/// LiveKit (topic below). Authorised by the meeting's own join token.
enum MeetingChat {
    static let topic = "sukavina.chat"

    /// The message (validated: `MeetingChatMessage`, App/Shared).
    typealias Message = MeetingChatMessage

    private struct ErrorBody: Decodable { let message: String? }

    private static func request(_ method: String, token: String, after: String? = nil, body: Data? = nil) -> URLRequest? {
        guard let base = URL(string: "meeting-chat", relativeTo: SukavinaServer.api),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: true) else { return nil }
        if let after, !after.isEmpty { components.queryItems = [URLQueryItem(name: "after", value: after)] }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        request.setValue(token, forHTTPHeaderField: "X-Meeting-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Everything, or only the messages after `after` (oldest first).
    /// Malformed items are skipped, never fatal.
    static func history(token: String, after: String? = nil) async throws -> [Message] {
        guard let request = request("GET", token: token, after: after) else { return [] }
        let (data, response) = try await NetworkSessions.api.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return MeetingChatPackets.history(data)
    }

    /// `clientId`: one per draft, so a retry of the same text is not stored twice.
    static func send(token: String, text: String, clientId: String) async throws -> Message {
        let body = try JSONSerialization.data(withJSONObject: ["text": text, "clientId": clientId])
        guard let request = request("POST", token: token, body: body) else { throw URLError(.badURL) }
        let (data, response) = try await NetworkSessions.api.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.message ?? "Không gửi được tin nhắn."
            throw NSError(domain: "MeetingChat", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return try JSONDecoder().decode(Message.self, from: data)
    }

    /// "HH:mm" in Vietnam time, with or without fractional seconds.
    static func clock(_ createdAt: String) -> String {
        guard let date = VietnamTime.date(fromISO8601: createdAt) else { return "" }
        return MeetingPresentation.clock.string(from: date)
    }
}

/// One message: the sender's name above the first of a run, a bubble with
/// selectable text and tappable links, the time.
private final class MeetingChatCell: UITableViewCell {
    static let reuseID = "chat"
    private let nameLabel = UILabel()
    private let bubble = UIView()
    private let body = UITextView()
    private let timeLabel = UILabel()
    private var mineConstraints: [NSLayoutConstraint] = []
    private var theirsConstraints: [NSLayoutConstraint] = []
    private var nameHeight: NSLayoutConstraint?
    private var bubbleTop: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        nameLabel.font = MeetingStyle.font(12, .semibold, style: .caption1, maximum: 18)
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = MeetingStyle.secondaryText
        body.isEditable = false
        body.isSelectable = true
        body.isScrollEnabled = false
        body.dataDetectorTypes = [.link]
        body.backgroundColor = .clear
        body.textContainerInset = .zero
        body.textContainer.lineFragmentPadding = 0
        body.font = .preferredFont(forTextStyle: .body)
        body.adjustsFontForContentSizeCategory = true
        timeLabel.font = MeetingStyle.font(11, .medium, style: .caption2, maximum: 16)
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.textAlignment = .right
        bubble.layer.cornerRadius = 18
        bubble.layer.cornerCurve = .continuous
        [body, timeLabel].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; bubble.addSubview($0) }
        [nameLabel, bubble].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview($0) }
        let nameHeight = nameLabel.heightAnchor.constraint(equalToConstant: 0)
        self.nameHeight = nameHeight
        let bubbleTop = bubble.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3)
        self.bubbleTop = bubbleTop
        NSLayoutConstraint.activate([
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            nameLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 26),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -14),
            bubbleTop,
            bubble.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor, multiplier: 0.8),
            body.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
            body.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 13),
            body.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -13),
            timeLabel.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 1),
            timeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: bubble.leadingAnchor, constant: 13),
            timeLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -13),
            timeLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -6),
        ])
        mineConstraints = [
            bubble.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 48),
        ]
        theirsConstraints = [
            bubble.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            bubble.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -48),
        ]
    }
    required init?(coder: NSCoder) { nil }

    func configure(_ message: MeetingChat.Message, mine: Bool, showsName: Bool) {
        NSLayoutConstraint.deactivate(mine ? theirsConstraints : mineConstraints)
        NSLayoutConstraint.activate(mine ? mineConstraints : theirsConstraints)
        let named = showsName && !mine
        nameLabel.text = named ? message.senderName : nil
        nameLabel.isHidden = !named
        nameHeight?.isActive = !named
        bubbleTop?.constant = named ? 3 : 0
        body.text = message.text
        body.textColor = .white
        body.linkTextAttributes = [
            .foregroundColor: mine ? UIColor.white : UIColor(red: 0.55, green: 0.75, blue: 1, alpha: 1),
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        timeLabel.text = MeetingChat.clock(message.createdAt)
        timeLabel.textColor = mine ? UIColor.white.withAlphaComponent(0.75) : MeetingStyle.secondaryText
        bubble.backgroundColor = mine ? MeetingStyle.red : MeetingStyle.sheetCard
        body.accessibilityLabel = named ? "\(message.senderName): \(message.text)" : message.text
        body.accessibilityHint = timeLabel.text
    }
}

/// "Trò chuyện": a native sheet over the meeting. At half height the video
/// stays visible; typing opens it fully. Messages look like the Messages app,
/// drawn one by one as they arrive (never the whole list again).
private final class MeetingChatSheet: UIViewController, UITextViewDelegate, UITableViewDelegate {
    /// text, the draft's client id, completion (an error message or nil).
    var onSend: ((String, String, @escaping (String?) -> Void) -> Void)?
    /// The sheet covers the meeting's buttons: the micro is in its bar.
    var onToggleMicrophone: (() -> Void)?
    private let table = UITableView(frame: .zero, style: .plain)
    private var dataSource: UITableViewDiffableDataSource<Int, String>?
    private var byID: [String: MeetingChat.Message] = [:]
    private var ids: [String] = []
    private var showsName: [String: Bool] = [:]
    private var own = ""
    private let input = UITextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system)
    private let errorLabel = UILabel()
    private let newMessages = UIButton(type: .system)
    private let emptyView = UIStackView()
    private var inputHeight: NSLayoutConstraint?
    private var sending = false
    /// One id per draft: a retry of the same text reuses it (no duplicate).
    private var draftClientID: String?
    private var draftText = ""
    private var micOn = false
    private lazy var micItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "mic.fill"), style: .plain, target: self, action: #selector(toggleMicrophone))
        item.accessibilityLabel = "Bật hoặc tắt micro"
        item.accessibilityIdentifier = "Micro trong trò chuyện"
        return item
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Trò chuyện"
        view.backgroundColor = MeetingStyle.sheet
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = micItem
        applyMicrophone()

        table.backgroundColor = MeetingStyle.sheet
        table.separatorStyle = .none
        table.keyboardDismissMode = .interactive
        table.allowsSelection = false
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 64
        table.contentInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        table.register(MeetingChatCell.self, forCellReuseIdentifier: MeetingChatCell.reuseID)
        table.delegate = self
        dataSource = UITableViewDiffableDataSource<Int, String>(tableView: table) { [weak self] table, indexPath, id in
            let cell = table.dequeueReusableCell(withIdentifier: MeetingChatCell.reuseID, for: indexPath)
            guard let self, let message = self.byID[id], let chat = cell as? MeetingChatCell else { return cell }
            chat.configure(message, mine: !self.own.isEmpty && message.employeeId == self.own, showsName: self.showsName[id] ?? true)
            return chat
        }
        dataSource?.defaultRowAnimation = .fade

        let icon = UIImageView(image: UIImage(systemName: "bubble.left.and.bubble.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 34)))
        icon.tintColor = .tertiaryLabel
        let emptyLabel = UILabel()
        emptyLabel.text = "Chưa có tin nhắn nào.\nTin nhắn được giữ lại cho người vào sau."
        emptyLabel.font = .preferredFont(forTextStyle: .footnote)
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = MeetingStyle.secondaryText
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        [icon, emptyLabel].forEach(emptyView.addArrangedSubview)
        emptyView.axis = .vertical
        emptyView.spacing = 10
        emptyView.alignment = .center
        emptyView.isUserInteractionEnabled = false

        input.font = .preferredFont(forTextStyle: .body)
        input.adjustsFontForContentSizeCategory = true
        input.backgroundColor = MeetingStyle.field
        input.textColor = .white
        input.layer.cornerRadius = 19
        input.layer.cornerCurve = .continuous
        input.textContainerInset = UIEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        input.isScrollEnabled = false
        input.delegate = self
        input.accessibilityLabel = "Nội dung tin nhắn"
        input.accessibilityIdentifier = "Nội dung tin nhắn"
        placeholder.text = "Nhắn cho mọi người…"
        placeholder.font = input.font
        placeholder.textColor = .placeholderText
        placeholder.isUserInteractionEnabled = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        input.addSubview(placeholder)

        var send = UIButton.Configuration.plain()
        send.image = UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 32, weight: .semibold))
        send.contentInsets = .zero
        sendButton.configuration = send
        sendButton.accessibilityLabel = "Gửi"
        sendButton.isEnabled = false
        sendButton.addAction(UIAction { [weak self] _ in self?.send() }, for: .touchUpInside)

        errorLabel.font = .preferredFont(forTextStyle: .caption1)
        errorLabel.adjustsFontForContentSizeCategory = true
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true

        // Scrolled up while messages arrive: a pill to jump to them.
        var jump = UIButton.Configuration.filled()
        jump.baseBackgroundColor = MeetingStyle.red
        jump.baseForegroundColor = .white
        jump.cornerStyle = .capsule
        jump.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        jump.imagePadding = 6
        jump.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 14)
        var jumpTitle = AttributedString("Tin nhắn mới")
        jumpTitle.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        jump.attributedTitle = jumpTitle
        newMessages.configuration = jump
        newMessages.isHidden = true
        newMessages.addAction(UIAction { [weak self] _ in self?.scrollToBottom(animated: true) }, for: .touchUpInside)

        let composer = UIView()
        composer.backgroundColor = MeetingStyle.sheet
        let separator = UIView()
        separator.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        let row = UIStackView(arrangedSubviews: [input, sendButton])
        row.spacing = 8
        row.alignment = .bottom
        let column = UIStackView(arrangedSubviews: [errorLabel, row])
        column.axis = .vertical
        column.spacing = 6
        [separator, column].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; composer.addSubview($0) }
        [table, emptyView, composer, newMessages].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        let height = input.heightAnchor.constraint(equalToConstant: 38)
        inputHeight = height
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: composer.topAnchor),
            emptyView.topAnchor.constraint(equalTo: table.topAnchor, constant: 36),
            emptyView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            emptyView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            newMessages.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            newMessages.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            composer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            composer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            separator.topAnchor.constraint(equalTo: composer.topAnchor),
            separator.leadingAnchor.constraint(equalTo: composer.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: composer.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / max(1, UIScreen.main.scale)),
            column.topAnchor.constraint(equalTo: composer.topAnchor, constant: 8),
            column.leadingAnchor.constraint(equalTo: composer.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: composer.safeAreaLayoutGuide.trailingAnchor, constant: -10),
            // Rides on the keyboard; without it, on the safe area.
            column.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            height,
            sendButton.widthAnchor.constraint(equalToConstant: 38),
            sendButton.heightAnchor.constraint(equalToConstant: 38),
            placeholder.leadingAnchor.constraint(equalTo: input.leadingAnchor, constant: 15),
            placeholder.topAnchor.constraint(equalTo: input.topAnchor, constant: 9),
        ])
        apply(ids, reconfigure: [], first: true)
    }

    private var scrolledOnce = false

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The first layout: start at the newest message.
        guard !scrolledOnce, table.bounds.height > 0, !ids.isEmpty else { return }
        scrolledOnce = true
        scrollToBottom(animated: false)
    }

    @objc private func close() { dismiss(animated: true) }
    @objc private func toggleMicrophone() { onToggleMicrophone?() }

    func setMicrophone(on: Bool) {
        guard on != micOn || !isViewLoaded else { return }
        micOn = on
        applyMicrophone()
    }

    private func applyMicrophone() {
        micItem.image = UIImage(systemName: micOn ? "mic.fill" : "mic.slash.fill")
        micItem.tintColor = micOn ? .white : MeetingStyle.mutedMic
        micItem.accessibilityValue = micOn ? "đang bật" : "đang tắt"
    }

    /// All messages (oldest first). Only new or changed rows are drawn.
    func show(_ messages: [MeetingChat.Message], own: String) {
        self.own = own
        var seen = Set<String>()
        var unique: [MeetingChat.Message] = []
        for message in messages where !message.id.isEmpty && seen.insert(message.id).inserted { unique.append(message) }
        let changed = unique.filter { byID[$0.id] != nil && byID[$0.id] != $0 }.map(\.id)
        byID = Dictionary(unique.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let newIDs = unique.map(\.id)
        guard isViewLoaded else {
            ids = newIDs
            return
        }
        apply(newIDs, reconfigure: changed, first: false)
    }

    private var isNearBottom: Bool {
        let visibleBottom = table.contentOffset.y + table.bounds.height - table.adjustedContentInset.bottom
        return visibleBottom >= table.contentSize.height - 80
    }

    private func apply(_ newIDs: [String], reconfigure: [String], first: Bool) {
        guard let dataSource else { return }
        let wasNearBottom = first || isNearBottom
        let old = Set(ids)
        let added = newIDs.filter { !old.contains($0) }
        let mineAdded = added.contains { !own.isEmpty && byID[$0]?.employeeId == own }
        // The sender's name above the first message of each run.
        var flags: [String: Bool] = [:]
        var previous: String?
        for id in newIDs {
            let sender = byID[id]?.employeeId ?? ""
            flags[id] = sender != previous || sender.isEmpty
            previous = sender
        }
        let regrouped = newIDs.filter { old.contains($0) && showsName[$0] != flags[$0] }
        showsName = flags
        ids = newIDs
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(newIDs, toSection: 0)
        let refresh = Array(Set(reconfigure + regrouped)).filter { newIDs.contains($0) }
        if !refresh.isEmpty { snapshot.reconfigureItems(refresh) }
        emptyView.isHidden = !newIDs.isEmpty
        dataSource.apply(snapshot, animatingDifferences: !first && !added.isEmpty) { [weak self] in
            guard let self else { return }
            if wasNearBottom || mineAdded {
                self.scrollToBottom(animated: !first)
            } else if !added.isEmpty {
                self.newMessages.isHidden = false
            }
        }
    }

    private func scrollToBottom(animated: Bool) {
        newMessages.isHidden = true
        guard !ids.isEmpty else { return }
        let last = IndexPath(row: ids.count - 1, section: 0)
        guard table.numberOfSections > 0, table.numberOfRows(inSection: 0) > last.row else { return }
        table.scrollToRow(at: last, at: .bottom, animated: animated)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !newMessages.isHidden && isNearBottom { newMessages.isHidden = true }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        guard let sheet = navigationController?.sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
        sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        sendButton.isEnabled = !sending && !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let fitting = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height
        textView.isScrollEnabled = fitting > 120
        inputHeight?.constant = min(max(38, fitting), 120)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let current = textView.text as NSString? ?? ""
        // No practical limit: only what one request can carry (as the API).
        return current.replacingCharacters(in: range, with: text).utf16.count <= 30_000
    }

    private func send() {
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        // The same draft sent again (after an error) keeps its id, so the
        // server stores it once; an edited draft is a new message.
        if draftClientID == nil || draftText != text {
            draftClientID = UUID().uuidString
            draftText = text
        }
        let clientID = draftClientID ?? UUID().uuidString
        sending = true
        sendButton.isEnabled = false
        errorLabel.isHidden = true
        onSend?(text, clientID) { [weak self] failure in
            guard let self else { return }
            self.sending = false
            if let failure {
                self.errorLabel.text = failure
                self.errorLabel.isHidden = false
            } else {
                self.input.text = ""
                self.draftClientID = nil
                self.draftText = ""
            }
            self.textViewDidChange(self.input)
        }
    }
}


/// Raise hand, reactions and connection quality helpers.
enum MeetingReactions {
    static let topic = "sukavina.reaction"
    static let allowed = ["👍", "👏", "❤️", "😂", "😮", "🎉"]

    /// The reaction in a data message, only if it is one of `allowed`.
    static func emoji(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let emoji = object["emoji"] as? String, allowed.contains(emoji) else { return nil }
        return emoji
    }

    /// When the hand went up (attribute `hand`, set by the server), or nil.
    static func handTime(_ participant: Participant) -> Double? {
        guard let value = participant.attributes["hand"], !value.isEmpty else { return nil }
        return Double(value) ?? 0
    }

    static func handRaised(_ participant: Participant) -> Bool { handTime(participant) != nil }

    static func qualityColor(_ quality: ConnectionQuality) -> UIColor? {
        switch quality {
        case .excellent: return UIColor(red: 0.18, green: 0.83, blue: 0.5, alpha: 1)
        case .good: return UIColor(red: 1, green: 0.75, blue: 0.2, alpha: 1)
        case .poor: return UIColor(red: 0.95, green: 0.3, blue: 0.3, alpha: 1)
        case .lost: return UIColor(white: 0.55, alpha: 1)
        default: return nil
        }
    }

    static func qualityText(_ quality: ConnectionQuality) -> String? {
        switch quality {
        case .excellent: return "mạng tốt"
        case .good: return "mạng khá"
        case .poor: return "mạng yếu"
        case .lost: return "mất kết nối"
        default: return nil
        }
    }
}

/// POST meeting-control/<action> with the meeting's own token.
enum MeetingControl {
    private struct ErrorBody: Decodable { let message: String? }

    static func post(_ action: String, body: [String: Any], token: String) async throws {
        guard let url = URL(string: "meeting-control/\(action)", relativeTo: SukavinaServer.api) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(token, forHTTPHeaderField: "X-Meeting-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await NetworkSessions.api.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.message ?? "Không thực hiện được (\(status))."
            throw NSError(domain: "MeetingControl", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    /// GET meeting-control/<path> (the lobby), the raw JSON.
    static func get(_ path: String, token: String) async throws -> Data {
        guard let url = URL(string: "meeting-control/\(path)", relativeTo: SukavinaServer.api) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(token, forHTTPHeaderField: "X-Meeting-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await NetworkSessions.api.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.message ?? "Không thực hiện được (\(status))."
            throw NSError(domain: "MeetingControl", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return data
    }
}

/// "Mọi người": hands first, role badges. Everyone can pin; the host and
/// co-hosts mute or remove (never the host), the host gives or takes back
/// co-host. Rows are updated in place (no reload every second), and every
/// action is tied to the person's identity, never to a row number.
private final class MeetingPeopleSheet: UITableViewController {
    var onMuteAll: (() -> Void)?
    var onMute: ((String, String) -> Void)?
    var onRemove: ((String, String) -> Void)?
    /// identity, name, on
    var onCohost: ((String, String, Bool) -> Void)?
    /// identity, is it you
    var onPin: ((String, Bool) -> Void)?
    /// "Mời thêm người", "Chia sẻ link", "Mời khách ngoài công ty" (the
    /// tapped button, for the iPad popover).
    var onInvite: (() -> Void)?
    var onShare: ((UIView) -> Void)?
    var onInviteGuest: ((UIView) -> Void)?
    private var showsInvite = false
    private var showsShare = false
    private var showsGuest = false

    struct Row: Equatable {
        let identity: String
        let name: String
        let mic: Bool
        let hand: Bool
        let quality: String?
        let isSelf: Bool
        let role: MeetingRole?
        let pinned: Bool
    }
    private var rows: [Row] = []
    private var canModerate = false
    private var localRole: MeetingRole?
    private var rolesSupported = false
    /// Made once (re-made every second it could swallow a tap).
    private lazy var muteAllItem: UIBarButtonItem = {
        // An icon, so the title "Người tham gia (n)" is never cut.
        let item = UIBarButtonItem(image: UIImage(systemName: "mic.slash"), style: .plain, target: self, action: #selector(muteAll))
        item.accessibilityLabel = "Tắt mic tất cả…"
        return item
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "person")
        tableView.backgroundColor = MeetingStyle.sheet
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))
        applyTitle()
        buildInviteHeader()
    }

    @objc private func close() { dismiss(animated: true) }

    /// Shown to everyone once the meeting's details allow it.
    func setInviteActions(invite: Bool, share: Bool, guest: Bool) {
        guard invite != showsInvite || share != showsShare || guest != showsGuest else { return }
        showsInvite = invite
        showsShare = share
        showsGuest = guest
        guard isViewLoaded else { return }
        buildInviteHeader()
    }

    private func buildInviteHeader() {
        guard showsInvite || showsShare || showsGuest else {
            tableView.tableHeaderView = nil
            return
        }
        var buttons: [UIButton] = []
        if showsInvite {
            buttons.append(headerButton("Mời thêm người", icon: "person.badge.plus", color: MeetingStyle.red) { [weak self] _ in
                self?.onInvite?()
            })
        }
        if showsShare {
            let share = headerButton("Chia sẻ link", icon: "link", color: MeetingStyle.sheetCard) { _ in }
            share.addAction(UIAction { [weak self, weak share] _ in
                guard let share else { return }
                self?.onShare?(share)
            }, for: .touchUpInside)
            buttons.append(share)
        }
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        if !buttons.isEmpty {
            let row = UIStackView(arrangedSubviews: buttons)
            row.spacing = 10
            row.distribution = .fillEqually
            // Large text: one button per line, so no title is cut.
            row.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
            stack.addArrangedSubview(row)
        }
        if showsGuest {
            let guest = headerButton("Mời khách ngoài công ty", icon: "person.crop.circle.badge.plus", color: MeetingStyle.sheetCard) { _ in }
            guest.addAction(UIAction { [weak self, weak guest] _ in
                guard let guest else { return }
                self?.onInviteGuest?(guest)
            }, for: .touchUpInside)
            stack.addArrangedSubview(guest)
        }
        if showsShare {
            let hint = UILabel()
            hint.text = MeetingInviteRules.shareHint
            hint.font = .preferredFont(forTextStyle: .footnote)
            hint.adjustsFontForContentSizeCategory = true
            hint.textColor = MeetingStyle.secondaryText
            hint.numberOfLines = 0
            stack.addArrangedSubview(hint)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let header = UIView(frame: CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 1))
        header.backgroundColor = MeetingStyle.sheet
        header.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
        ])
        tableView.tableHeaderView = header
        sizeInviteHeader()
    }

    private func headerButton(_ title: String, icon: String, color: UIColor, action: @escaping UIActionHandler) -> UIButton {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = color
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .large
        configuration.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        configuration.imagePadding = 6
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 10, bottom: 11, trailing: 10)
        var text = AttributedString(title)
        text.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
        configuration.attributedTitle = text
        let button = UIButton(configuration: configuration, primaryAction: UIAction(handler: action))
        button.accessibilityLabel = title
        button.accessibilityIdentifier = title
        return button
    }

    /// A table header keeps the frame it is given: fit it to its content.
    private func sizeInviteHeader() {
        guard let header = tableView.tableHeaderView, tableView.bounds.width > 0 else { return }
        let size = header.systemLayoutSizeFitting(
            CGSize(width: tableView.bounds.width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        guard abs(header.frame.height - size.height) > 0.5 || abs(header.frame.width - tableView.bounds.width) > 0.5 else { return }
        header.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: size.height)
        tableView.tableHeaderView = header
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeInviteHeader()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            buildInviteHeader()
        }
    }

    /// Called every second: only rows whose content changed are redrawn;
    /// the whole list only when people joined, left or moved.
    func update(people: [MeetingPerson], canModerate: Bool, localRole: MeetingRole?, rolesSupported: Bool) {
        let rightsChanged = canModerate != self.canModerate || localRole != self.localRole || rolesSupported != self.rolesSupported
        self.canModerate = canModerate
        self.localRole = localRole
        self.rolesSupported = rolesSupported
        let newRows = people.map { person in
            Row(identity: person.identity, name: person.name, mic: person.micOn,
                hand: person.handRaised, quality: MeetingReactions.qualityText(person.quality),
                isSelf: person.isLocal, role: person.role, pinned: person.pinned)
        }
        let oldRows = rows
        rows = newRows
        applyTitle()
        guard isViewLoaded else { return }
        if oldRows.map(\.identity) != newRows.map(\.identity) || rightsChanged {
            tableView.reloadData()
            return
        }
        let changed = newRows.indices.filter { newRows[$0] != oldRows[$0] }.map { IndexPath(row: $0, section: 0) }
        guard !changed.isEmpty else { return }
        tableView.reconfigureRows(at: changed)
    }

    private func applyTitle() {
        let text = "Người tham gia (\(rows.count))"
        if title != text { title = text }
        let item: UIBarButtonItem? = canModerate ? muteAllItem : nil
        if navigationItem.rightBarButtonItem !== item { navigationItem.rightBarButtonItem = item }
    }

    @objc private func muteAll() { onMuteAll?() }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "person", for: indexPath)
        cell.backgroundColor = .clear
        guard rows.indices.contains(indexPath.row) else { return cell }
        let row = rows[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.image = MeetingStyle.avatarImage(for: row.name)
        content.imageProperties.cornerRadius = 18
        content.text = row.name + (row.isSelf ? " (Bạn)" : "") + (row.hand ? "  ✋" : "") + (row.pinned ? "  📌" : "")
        content.textProperties.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        content.textProperties.adjustsFontForContentSizeCategory = true
        content.secondaryText = [row.role?.badge, row.mic ? "Micro đang bật" : "Đã tắt micro", row.quality].compactMap { $0 }.joined(separator: " · ")
        content.secondaryTextProperties.color = row.mic ? MeetingStyle.secondaryText : MeetingStyle.mutedMic
        cell.contentConfiguration = content
        // Tap a row for its actions: a quiet "…" says so (the system ⓘ took
        // the red tint and looked like an error).
        let more = UIImageView(image: UIImage(systemName: "ellipsis.circle"))
        more.tintColor = MeetingStyle.secondaryText
        cell.accessoryView = more
        cell.selectionStyle = .default
        cell.accessibilityIdentifier = "Người tham gia: \(row.identity)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard rows.indices.contains(indexPath.row) else { return }
        showActions(for: rows[indexPath.row].identity, source: tableView.cellForRow(at: indexPath))
    }

    /// The actions of one person, looked up by identity (the list may have
    /// moved since the tap).
    private func showActions(for identity: String, source: UIView?) {
        guard let row = rows.first(where: { $0.identity == identity }) else { return }
        let sheet = UIAlertController(title: row.isSelf ? "\(row.name) (Bạn)" : row.name, message: row.role?.badge, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: row.pinned ? "Bỏ ghim" : "Ghim", style: .default) { [weak self] _ in
            self?.onPin?(identity, row.isSelf)
        })
        if MeetingModeration.canMuteOrRemove(localCanModerate: canModerate, targetRole: row.role, isSelf: row.isSelf) {
            if row.mic {
                sheet.addAction(UIAlertAction(title: "Tắt mic", style: .default) { [weak self] _ in self?.onMute?(identity, row.name) })
            }
        }
        if MeetingModeration.canToggleCohost(localRole: localRole, targetRole: row.role, isSelf: row.isSelf, rolesSupported: rolesSupported) {
            let isCohost = row.role == .cohost
            sheet.addAction(UIAlertAction(
                title: isCohost ? "Thu hồi quyền đồng chủ trì" : "Giao quyền đồng chủ trì", style: .default
            ) { [weak self] _ in self?.onCohost?(identity, row.name, !isCohost) })
        }
        if MeetingModeration.canMuteOrRemove(localCanModerate: canModerate, targetRole: row.role, isSelf: row.isSelf) {
            sheet.addAction(UIAlertAction(title: "Mời ra", style: .destructive) { [weak self] _ in self?.onRemove?(identity, row.name) })
        }
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = source ?? view
            popover.sourceRect = source?.bounds ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }
}

/// "Thiết bị": front/back camera, background blur and audio output.
private final class MeetingDevicesSheet: UIViewController {
    var onSwitchCamera: (() -> Void)?
    var onBlur: ((Bool) -> Void)?
    private let blurSwitch = UISwitch()

    init(blurOn: Bool) {
        super.init(nibName: nil, bundle: nil)
        blurSwitch.isOn = blurOn
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Thiết bị"
        view.backgroundColor = MeetingStyle.sheet
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))

        // A neutral button: red is for leaving and destructive actions.
        var cameraConfig = UIButton.Configuration.filled()
        cameraConfig.title = "Đổi camera trước / sau"
        cameraConfig.image = UIImage(systemName: "arrow.triangle.2.circlepath.camera")
        cameraConfig.imagePadding = 8
        cameraConfig.baseBackgroundColor = MeetingStyle.sheetCard
        cameraConfig.baseForegroundColor = .white
        cameraConfig.cornerStyle = .large
        cameraConfig.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        let cameraButton = UIButton(configuration: cameraConfig)
        cameraButton.addAction(UIAction { [weak self] _ in self?.onSwitchCamera?() }, for: .touchUpInside)

        let blurLabel = UILabel()
        blurLabel.text = "Làm mờ nền"
        blurLabel.font = .preferredFont(forTextStyle: .body)
        blurSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onBlur?(self.blurSwitch.isOn)
        }, for: .valueChanged)
        let blurRow = UIStackView(arrangedSubviews: [blurLabel, UIView(), blurSwitch])

        let audioLabel = UILabel()
        audioLabel.text = "Âm thanh ra (loa, tai nghe, Bluetooth)"
        audioLabel.font = .preferredFont(forTextStyle: .body)
        audioLabel.numberOfLines = 0
        let routePicker = AVRoutePickerView()
        routePicker.tintColor = .label
        routePicker.activeTintColor = .systemGreen
        routePicker.translatesAutoresizingMaskIntoConstraints = false
        routePicker.widthAnchor.constraint(equalToConstant: 44).isActive = true
        routePicker.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let audioRow = UIStackView(arrangedSubviews: [audioLabel, UIView(), routePicker])
        audioRow.alignment = .center

        let stack = UIStackView(arrangedSubviews: [cameraButton, blurRow, audioRow])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
        ])
    }

    @objc private func close() { dismiss(animated: true) }
}

/// Micro and camera permission for the meeting (iOS 17's AVAudioApplication
/// where available, the iOS 16 AVAudioSession API before).
@MainActor
private enum MeetingPermissions {
    enum State { case granted, denied, undetermined }

    static var microphone: State {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return .granted
            case .denied: return .denied
            default: return .undetermined
            }
        }
        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .undetermined
        }
    }

    /// Asks once; `done` runs on the main thread.
    static func requestMicrophone(_ done: @escaping (Bool) -> Void) {
        let finish: (Bool) -> Void = { granted in DispatchQueue.main.async { done(granted) } }
        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission(completionHandler: finish)
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission(finish)
        }
    }

    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// A short note over the meeting ("X đã vào cuộc họp", a chat preview);
/// with an action it can be tapped.
private final class MeetingToastView: MeetingPill {
    private let action: (() -> Void)?

    init(text: String, symbol: String?, action: (() -> Void)?) {
        self.action = action
        super.init(font: MeetingStyle.font(13, .semibold, style: .footnote, maximum: 20), radius: 14)
        let line = NSMutableAttributedString()
        if let symbol, let image = UIImage(systemName: symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            line.append(NSAttributedString(attachment: NSTextAttachment(image: image)))
            line.append(NSAttributedString(string: "  "))
        }
        line.append(NSAttributedString(string: text))
        label.attributedText = line
        label.numberOfLines = 2
        label.adjustsFontForContentSizeCategory = true
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityIdentifier = "Thông báo trong họp"
        if action != nil {
            accessibilityTraits = .button
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        } else {
            isUserInteractionEnabled = false
            accessibilityTraits = .staticText
        }
    }
    required init?(coder: NSCoder) { nil }

    @objc private func tapped() { action?() }
}

/// "Phạm Hải đang chờ vào" with "Từ chối" / "Cho vào" (one guest), or
/// "3 khách đang chờ vào" with "Xem" (several). Moderators only.
private final class MeetingLobbyCard: UIView {
    var onAdmit: ((MeetingLobbyGuest) -> Void)?
    var onDeny: ((MeetingLobbyGuest) -> Void)?
    var onShowAll: (() -> Void)?
    private let label = UILabel()
    private let buttons = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = MeetingStyle.sheetCard.withAlphaComponent(0.97)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        let icon = UIImageView(image: UIImage(systemName: "person.badge.clock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)))
        icon.tintColor = MeetingStyle.hand
        icon.setContentHuggingPriority(.required, for: .horizontal)
        label.font = MeetingStyle.font(14, .semibold, style: .subheadline, maximum: 20)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.numberOfLines = 2
        let top = UIStackView(arrangedSubviews: [icon, label])
        top.spacing = 8
        top.alignment = .center
        buttons.spacing = 8
        buttons.distribution = .fillEqually
        let column = UIStackView(arrangedSubviews: [top, buttons])
        column.axis = .vertical
        column.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        accessibilityIdentifier = "Khách đang chờ"
    }
    required init?(coder: NSCoder) { nil }

    func show(_ guests: [MeetingLobbyGuest]) {
        label.text = MeetingLobby.bannerText(guests)
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if guests.count == 1, let guest = guests.first {
            buttons.addArrangedSubview(Self.button("Từ chối", filled: false) { [weak self] in self?.onDeny?(guest) })
            buttons.addArrangedSubview(Self.button("Cho vào", filled: true) { [weak self] in self?.onAdmit?(guest) })
        } else if guests.count > 1 {
            buttons.addArrangedSubview(Self.button("Xem", filled: true) { [weak self] in self?.onShowAll?() })
        }
    }

    static func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> UIButton {
        var configuration = filled ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
        configuration.baseBackgroundColor = filled ? MeetingStyle.speaking : .white
        configuration.baseForegroundColor = filled ? .black : .white
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        var text = AttributedString(title)
        text.font = MeetingStyle.font(14, .bold, style: .subheadline, maximum: 20)
        configuration.attributedTitle = text
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.accessibilityIdentifier = title
        return button
    }
}

/// "Phòng chờ": every waiting guest with "Từ chối" and "Cho vào".
private final class MeetingLobbySheet: UITableViewController {
    var onAdmit: ((MeetingLobbyGuest) -> Void)?
    var onDeny: ((MeetingLobbyGuest) -> Void)?
    private var guests: [MeetingLobbyGuest] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "guest")
        tableView.backgroundColor = MeetingStyle.sheet
        tableView.allowsSelection = false
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))
        applyTitle()
    }

    @objc private func close() { dismiss(animated: true) }

    func show(_ guests: [MeetingLobbyGuest]) {
        let changed = guests != self.guests
        self.guests = guests
        applyTitle()
        guard isViewLoaded, changed else { return }
        tableView.reloadData()
        // Everyone let in or turned away: nothing left to show.
        if guests.isEmpty && presentingViewController != nil { dismiss(animated: true) }
    }

    private func applyTitle() {
        title = "Phòng chờ (\(guests.count))"
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { guests.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "guest", for: indexPath)
        cell.backgroundColor = .clear
        guard guests.indices.contains(indexPath.row) else { return cell }
        let guest = guests[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.image = MeetingStyle.avatarImage(for: guest.name)
        content.imageProperties.cornerRadius = 18
        content.text = guest.name
        content.textProperties.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        content.secondaryText = guest.requestedAt
            .flatMap(VietnamTime.date(fromISO8601:))
            .map { "Gõ cửa lúc \(MeetingPresentation.clock.string(from: $0))" } ?? "Khách ngoài công ty"
        content.secondaryTextProperties.color = MeetingStyle.secondaryText
        cell.contentConfiguration = content
        let deny = MeetingLobbyCard.button("Từ chối", filled: false) { [weak self] in self?.onDeny?(guest) }
        let admit = MeetingLobbyCard.button("Cho vào", filled: true) { [weak self] in self?.onAdmit?(guest) }
        let actions = UIStackView(arrangedSubviews: [deny, admit])
        actions.spacing = 6
        actions.frame = CGRect(origin: .zero, size: actions.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize))
        cell.accessoryView = actions
        return cell
    }
}

/// Someone's shared screen full screen: pinch or double-tap to zoom, turn
/// the phone (or "Xoay màn hình") for landscape. Closes by itself when the
/// sharing stops.
private final class MeetingScreenViewer: UIViewController, UIScrollViewDelegate {
    /// Holds the picture; turned a quarter when "Xoay màn hình" is on while
    /// the phone is held upright (no forced interface rotation).
    private let holder = UIView()
    private var turned = false
    private let scroll = UIScrollView()
    private let content = UIView()
    private let videoView = VideoView()
    private let nameLabel = MeetingPill(font: .systemFont(ofSize: 13, weight: .semibold), radius: 12)
    #if DEBUG
    /// The simulation has no video: a placeholder shows instead.
    var simulated = false
    private let placeholder = UILabel()
    #endif
    private var closing = false

    init(name: String) {
        super.init(nibName: nil, bundle: nil)
        nameLabel.label.text = "\(name) đang chia sẻ màn hình"
    }
    required init?(coder: NSCoder) { nil }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    func update(track: VideoTrack?, name: String) {
        nameLabel.label.text = "\(name) đang chia sẻ màn hình"
        if videoView.track !== track { videoView.track = track }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
        view.accessibilityIdentifier = "Xem màn hình chia sẻ"
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .black
        videoView.layoutMode = .fit
        content.addSubview(videoView)
        #if DEBUG
        if simulated {
            placeholder.text = "🖥  Màn hình được chia sẻ (mô phỏng)"
            placeholder.font = .systemFont(ofSize: 17, weight: .semibold)
            placeholder.textColor = MeetingStyle.secondaryText
            placeholder.textAlignment = .center
            placeholder.numberOfLines = 0
            content.addSubview(placeholder)
        }
        #endif
        scroll.addSubview(content)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        let close = Self.roundButton(symbol: "xmark", label: "Đóng") { [weak self] in self?.close() }
        let rotate = Self.roundButton(symbol: "rotate.right", label: "Xoay màn hình") { [weak self] in
            guard let self else { return }
            self.turned.toggle()
            self.scroll.setZoomScale(1, animated: false)
            UIView.animate(withDuration: 0.3) {
                self.view.setNeedsLayout()
                self.view.layoutIfNeeded()
            }
        }
        // Frames, not constraints: the holder is turned by a transform.
        holder.backgroundColor = .black
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(scroll)
        view.addSubview(holder)
        [close, rotate, nameLabel].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            close.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            rotate.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            rotate.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            nameLabel.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            nameLabel.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
            nameLabel.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
        ])
    }

    private static func roundButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
        configuration.baseForegroundColor = .white
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        button.backgroundColor = MeetingStyle.control
        button.layer.cornerRadius = 20
        button.accessibilityLabel = label
        button.accessibilityIdentifier = label
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 40),
            button.heightAnchor.constraint(equalToConstant: 40),
        ])
        return button
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        MeetingOrientation.set(landscape: true, from: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // "Xoay màn hình" with the phone upright: the picture turns a quarter
        // inside the screen (the phone held sideways turns the whole screen).
        let bounds = view.bounds
        let turn = turned && bounds.height > bounds.width
        holder.transform = .identity
        holder.bounds = CGRect(origin: .zero, size: turn ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
        holder.center = CGPoint(x: bounds.midX, y: bounds.midY)
        holder.transform = turn ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        scroll.frame = holder.bounds
        // Not zoomed: the picture fills the screen (also after turning it).
        guard scroll.zoomScale <= scroll.minimumZoomScale + 0.001 else { return }
        content.frame = CGRect(origin: .zero, size: scroll.bounds.size)
        videoView.frame = content.bounds
        #if DEBUG
        placeholder.frame = content.bounds.insetBy(dx: 24, dy: 24)
        #endif
        scroll.contentSize = scroll.bounds.size
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        scroll.setZoomScale(1, animated: false)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        // Keep a smaller-than-screen picture centred.
        let x = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
        let y = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if scroll.zoomScale > 1.01 {
            scroll.setZoomScale(1, animated: true)
        } else {
            let point = tap.location(in: content)
            let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    /// Back to portrait first, then away (the meeting is portrait). False
    /// when it is already closing.
    @discardableResult
    func close() -> Bool {
        guard !closing else { return false }
        closing = true
        MeetingOrientation.set(landscape: false, from: self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            self.videoView.track = nil
            self.presentingViewController?.dismiss(animated: true)
        }
        return true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        MeetingOrientation.allowsLandscape = false
    }
}

#if DEBUG
/// UI tests only (launch argument -UITestOnlineMeetingPreview): a meeting
/// without LiveKit or the network. `-UITestMeetingPeople <n>` puts n people
/// in it (you, the host, and n - 1 made-up colleagues; some with the micro
/// off, a raised hand, speaking, a weak connection, a co-host or a guest),
/// `-UITestMeetingShare` has the first colleague share their screen,
/// `-UITestMeetingLobby` has two guests knock and `-UITestMeetingDisconnect`
/// loses the connection. Not in Release builds.
private final class MeetingSimulation {
    static let ownIdentity = "sim-self"
    /// "Chia sẻ link" in the simulation (never opened by the tests).
    static let shareURL = "https://sukavinagroup.net/hop/xem-truoc"
    /// "Mời khách ngoài công ty" in the simulation (made up, never requested).
    static let guestURL = "https://sukavinagroup.net/khach/xem-truoc"

    /// "Mời thêm người" in the simulation: made-up colleagues not in it.
    var inviteCandidates: [MeetingInvitee] {
        [
            ("Lý Gia Bảo", "Kinh doanh"), ("Tạ Ngọc Diệp", "Kế toán"), ("Mai Xuân Hải", "Kỹ thuật"),
            ("Châu Thị Hồng", "Nhân sự"), ("Kiều Văn Long", "Kho vận"), ("Quách Thùy Linh", "Kinh doanh"),
            ("Hà Đức Phúc", "Kỹ thuật"), ("Lâm Mỹ Tâm", "Hành chính"),
        ].enumerated().map { index, person in
            MeetingInvitee(id: "sim-invite-\(index + 1)", fullName: person.0, employeeCode: String(format: "SIM%03d", index + 1), department: person.1)
        }
    }
    private static let names = [
        "Nguyễn Văn An", "Trần Thị Bình", "Lê Hoàng Cường", "Phạm Thu Dung", "Hoàng Minh Đức", "Vũ Thị Hà",
        "Đặng Quốc Huy", "Bùi Thanh Lan", "Đỗ Mạnh Khoa", "Ngô Thị Mai", "Dương Văn Nam",
    ]

    struct Colleague {
        let identity: String
        let name: String
        var micOn: Bool
        let speaking: Bool
        var handTime: Double?
        let quality: ConnectionQuality
        let sharing: Bool
        var role: MeetingRole
    }

    var micOn: Bool
    var cameraOn: Bool
    var handTime: Double?
    /// False after the simulated lost connection, until "Kết nối lại".
    var connected = true
    private(set) var colleagues: [Colleague]
    /// Guests knocking (moderators see them).
    private(set) var lobby: [MeetingLobbyGuest] = []
    private var messageCount = 0

    init(arguments: [String], micOn: Bool, cameraOn: Bool) {
        self.micOn = micOn
        self.cameraOn = cameraOn
        var count = 1
        if let index = arguments.firstIndex(of: "-UITestMeetingPeople"), arguments.indices.contains(index + 1) {
            count = Int(arguments[index + 1]) ?? 1
        }
        let share = arguments.contains("-UITestMeetingShare")
        // Someone has to share the screen.
        let total = min(max(count, share ? 2 : 1), Self.names.count + 1)
        let now = Date().timeIntervalSince1970
        colleagues = (0..<(total - 1)).map { index in
            Colleague(
                identity: "sim-\(index + 1)",
                name: Self.names[index],
                micOn: index % 3 != 1,
                speaking: index == 0,
                handTime: index == 2 ? now - 30 : nil,
                quality: index == 3 ? .poor : .excellent,
                sharing: share && index == 0,
                role: index == 1 ? .cohost : (index == 5 ? .guest : .member)
            )
        }
    }

    var people: [MeetingPerson] {
        let me = MeetingPerson(
            id: "local", identity: Self.ownIdentity, name: "Trần Minh Tuấn", isLocal: true, micOn: micOn, cameraOn: cameraOn,
            speaking: false, handTime: handTime, quality: .excellent, camera: nil, screen: nil, sharing: false, role: .host
        )
        return [me] + colleagues.sorted { $0.name < $1.name }.map {
            MeetingPerson(
                id: $0.identity, identity: $0.identity, name: $0.name, isLocal: false, micOn: $0.micOn, cameraOn: false,
                speaking: $0.speaking, handTime: $0.handTime, quality: $0.quality, camera: nil, screen: nil, sharing: $0.sharing,
                role: $0.role
            )
        }
    }

    /// The moderators' controls, done here instead of by the server.
    func control(_ action: String, identity: String?, on: Bool?) {
        switch action {
        case "mute-all":
            for index in colleagues.indices where colleagues[index].role != .host { colleagues[index].micOn = false }
        case "mute":
            if let index = colleagues.firstIndex(where: { $0.identity == identity }) { colleagues[index].micOn = false }
        case "remove":
            colleagues.removeAll { $0.identity == identity }
        case "cohost":
            if let index = colleagues.firstIndex(where: { $0.identity == identity }), colleagues[index].role != .guest {
                colleagues[index].role = on == true ? .cohost : .member
            }
        default:
            break
        }
    }

    /// Two made-up guests knock.
    func knock() {
        let iso = ISO8601DateFormatter()
        lobby = [
            MeetingLobbyGuest(id: "sim-guest-1", name: "Phạm Hải", requestedAt: iso.string(from: Date().addingTimeInterval(-20))),
            MeetingLobbyGuest(id: "sim-guest-2", name: "Lâm Thu Trang", requestedAt: iso.string(from: Date())),
        ]
    }

    /// "Cho vào": the guest joins as "<name> (Khách)"; "Từ chối": gone.
    func decide(_ id: String, admit: Bool) {
        guard let guest = lobby.first(where: { $0.id == id }) else { return }
        lobby.removeAll { $0.id == id }
        guard admit else { return }
        colleagues.append(Colleague(
            identity: "guest-\(id)", name: "\(guest.name) (Khách)", micOn: true, speaking: false,
            handTime: nil, quality: .good, sharing: false, role: .guest
        ))
    }

    /// A chat message: yours, or a reply from the first colleague.
    func message(_ text: String, mine: Bool) -> MeetingChat.Message {
        messageCount += 1
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let sender = colleagues.first.map { ($0.identity, $0.name) } ?? ("sim-1", Self.names[0])
        return MeetingChat.Message(
            id: "sim-message-\(messageCount)",
            employeeId: mine ? Self.ownIdentity : sender.0,
            senderName: mine ? "Trần Minh Tuấn" : sender.1,
            text: text,
            createdAt: formatter.string(from: Date())
        )
    }
}
#endif
