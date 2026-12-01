import AVFoundation
import AVKit
import LiveKit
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

    private enum CodingKeys: String, CodingKey {
        case url, token, roomName, bookingId, title, startsAt, endsAt, isOrganizer, recording, nearby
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
        do {
            let join = try await session.joinOnlineMeeting(bookingID: bookingID)
            guard let presenter = topViewController() else { return "Không mở được màn hình họp." }
            let controller = OnlineMeetingViewController(join: join, fallbackTitle: title, session: session, bookingID: bookingID)
            controller.modalPresentationStyle = .fullScreen
            presenter.present(controller, animated: true)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    #if DEBUG
    /// UI crash walk only (launch argument -UITestOnlineMeetingPreview): the
    /// meeting screen without a meeting. Not in Release builds.
    static func presentPreviewForUITests() {
        let join = OnlineMeetingJoin(
            url: "", token: "", roomName: nil, bookingId: nil,
            title: "Xem trước họp trực tuyến", startsAt: nil, endsAt: nil, isOrganizer: true,
            // As production: the server sends no recording notice.
            recording: false, nearby: []
        )
        // Every test starts with micro and camera on before joining.
        UserDefaults.standard.removeObject(forKey: MeetingPrejoinView.micKey)
        UserDefaults.standard.removeObject(forKey: MeetingPrejoinView.cameraKey)
        let controller = OnlineMeetingViewController(join: join, fallbackTitle: "Xem trước", preview: true)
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
    var onChat: ((Data) -> Void)?
    /// A reaction: payload and the sender's name as LiveKit knows it.
    var onReaction: ((Data, String) -> Void)?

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
    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) { change() }
    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) { change() }
    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        // Set here, before the main thread runs, so not a word plays through.
        if silenceRemoteAudio, let audio = publication.track as? RemoteAudioTrack { audio.volume = 0 }
        change()
    }
    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) { change() }
    func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
        if topic == MeetingReactions.topic {
            // The name comes from LiveKit (set by the server), never the payload.
            let name = participant?.name ?? participant?.identity?.stringValue ?? ""
            DispatchQueue.main.async { [weak self] in self?.onReaction?(data, name) }
            return
        }
        guard topic == MeetingChat.topic else { return }
        DispatchQueue.main.async { [weak self] in self?.onChat?(data) }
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

    /// "Hoàng Minh Đức" → "Minh Đức": the given name, for small tiles.
    static func shortName(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        return words.count > 2 ? words.suffix(2).joined(separator: " ") : name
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
private final class MeetingPill: UIView {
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
            sharing: screen != nil
        )
    }
}

/// One person: camera video, or initials when the camera is off.
private final class OnlineMeetingTile: UIView {
    let videoView = VideoView()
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
        [videoView, avatar, centerName, namePill, handBadge, qualityDot].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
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
        ])
        applySize()
    }
    required init?(coder: NSCoder) { nil }

    private func applySize() {
        let side: CGFloat = compact ? 44 : (fullBleed ? 112 : 84)
        avatarSize?.constant = side
        avatar.layer.cornerRadius = side / 2
        avatar.font = .systemFont(ofSize: compact ? 17 : (fullBleed ? 40 : 30), weight: .bold)
        centerName.font = .systemFont(ofSize: fullBleed ? 20 : 15, weight: .semibold)
        centerName.isHidden = compact || avatar.isHidden
        nameLabel.isHidden = !centerName.isHidden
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
        centerName.text = isLocal ? "Bạn" : name
        centerName.isHidden = camera != nil || compact
        // The name shows once: under the avatar, or in the pill over the video.
        nameLabel.isHidden = !centerName.isHidden
        let micOn = person.micOn
        micIcon.image = UIImage(systemName: micOn ? "mic.fill" : "mic.slash.fill")
        micIcon.tintColor = micOn ? .white : MeetingStyle.mutedMic
        nameLabel.text = isLocal ? "Bạn" : (compact ? MeetingStyle.shortName(name) : name)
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
        accessibilityValue = [micOn ? "micro bật" : "micro tắt", person.handRaised ? "đang giơ tay" : nil].compactMap { $0 }.joined(separator: ", ")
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
    }
    required init?(coder: NSCoder) { nil }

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

        [closeButton, titles, previewCard, toggles, joinButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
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
            previewCard.bottomAnchor.constraint(lessThanOrEqualTo: toggles.topAnchor, constant: -24),
            previewVideo.topAnchor.constraint(equalTo: previewCard.topAnchor),
            previewVideo.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor),
            previewVideo.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor),
            previewVideo.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor),
            offStack.centerXAnchor.constraint(equalTo: previewCard.centerXAnchor),
            offStack.centerYAnchor.constraint(equalTo: previewCard.centerYAnchor),
            offStack.leadingAnchor.constraint(greaterThanOrEqualTo: previewCard.leadingAnchor, constant: 20),
            micChip.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor, constant: 12),
            micChip.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor, constant: -12),
            toggles.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            toggles.bottomAnchor.constraint(equalTo: joinButton.topAnchor, constant: -28),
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
        guard livePreview, cameraOn, previewTrack == nil, !starting else { return }
        starting = true
        Task { @MainActor in
            defer { starting = false; update() }
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                cameraOn = false
                cameraNote = "Chưa được phép dùng camera. Bật trong Cài đặt > Sukavina."
                return
            }
            guard cameraOn else { return }
            let track = await LocalVideoTrack.createCameraTrack(options: CameraCaptureOptions(position: .front, dimensions: .h720_169))
            do {
                try await track.start()
                guard cameraOn else { try? await track.stop(); return }
                previewTrack = track
                previewVideo.track = track
            } catch {
                cameraNote = "Không mở được camera."
            }
        }
    }

    func stopPreview() async {
        guard let track = previewTrack else { return }
        previewTrack = nil
        previewVideo.track = nil
        try? await track.stop()
        update()
    }

    private func join() {
        joinButton.isEnabled = false
        Task { @MainActor in
            // The meeting opens the camera itself: free it first.
            await stopPreview()
            onJoin?(micOn, cameraOn)
        }
    }
}

final class OnlineMeetingViewController: UIViewController, UIGestureRecognizerDelegate {
    private let join: OnlineMeetingJoin
    private let fallbackTitle: String
    private let room = Room(roomOptions: OnlineMeetingViewController.roomOptions)
    private let events = OnlineMeetingRoomEvents()
    private var tiles: [String: OnlineMeetingTile] = [:]
    private var tileOrder: [String] = []
    private var refreshTimer: Timer?
    private var leaving = false
    private var idleTimerWasDisabled = false
    private var mediaWarning: String?
    private var chatMessages: [MeetingChat.Message] = []
    private var unreadChat = 0
    private weak var chatSheet: MeetingChatSheet?
    private var handBusy = false
    /// Held strongly: the camera capturer keeps its processor weakly.
    private var blurProcessor: BackgroundBlurVideoProcessor?
    private var blurOn = false
    private weak var peopleSheet: MeetingPeopleSheet?
    /// When you joined: the call time in the header.
    private var joinedAt: Date?
    /// Someone else shares their screen: it takes the stage, people a strip.
    private var sharing = false
    /// Where your own picture sits while two people are in the meeting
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

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let peopleButton = UIButton(type: .system)
    private let recordingPill = UIButton(type: .custom)
    private let banner = MeetingPill(font: .systemFont(ofSize: 13, weight: .semibold), radius: 14)
    private let stage = UIView()
    private let tileScroll = UIScrollView()
    private let screenContainer = UIView()
    private let screenView = VideoView()
    private let screenName = MeetingPill(font: .systemFont(ofSize: 12, weight: .semibold), radius: 11)
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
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
        self.fallbackTitle = fallbackTitle
        self.isPreview = preview
        self.session = session
        let id = join.bookingId?.isEmpty == false ? join.bookingId : bookingID
        self.bookingID = id
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    /// Camera in 1080p; also sent as 360p and 720p layers (simulcast), so
    /// people on a weak connection or a small tile still get a picture.
    private static var roomOptions: RoomOptions {
        RoomOptions(
            defaultCameraCaptureOptions: CameraCaptureOptions(dimensions: .h1080_169),
            defaultVideoPublishOptions: VideoPublishOptions(
                encoding: VideoParameters.presetH1080_169.encoding,
                simulcast: true,
                simulcastLayers: [VideoParameters.presetH360_169, VideoParameters.presetH720_169]
            )
        )
    }

    static func initials(_ name: String) -> String {
        let parts = name.split(whereSeparator: \.isWhitespace).suffix(2)
        let letters = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
        return letters.isEmpty ? "?" : letters
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = MeetingStyle.background
        overrideUserInterfaceStyle = .dark
        buildLayout()
        events.onChange = { [weak self] in self?.refresh() }
        events.onChat = { [weak self] data in
            guard let self, let message = try? JSONDecoder().decode(MeetingChat.Message.self, from: data) else { return }
            self.addChat([message], countUnread: true)
            // A long message arrives as a preview: fetch the full text.
            if message.truncated == true {
                Task { @MainActor [weak self] in
                    guard let self, let history = try? await MeetingChat.history(token: self.join.token) else { return }
                    self.addChat(history, countUnread: false)
                }
            }
        }
        events.onReaction = { [weak self] data, name in
            guard let emoji = MeetingReactions.emoji(in: data) else { return }
            self?.showReaction(emoji, from: name)
        }
        events.onDisconnect = { [weak self] error in self?.disconnected(error) }
        room.add(delegate: events)
        idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        showPrejoin()
    }

    /// The first step: choose micro and camera, then join.
    private func showPrejoin() {
        let title = join.title?.isEmpty == false ? join.title! : fallbackTitle
        let screen = MeetingPrejoinView(title: title, livePreview: !isPreview)
        screen.onClose = { [weak self, weak screen] in
            Task { @MainActor in
                // Free the camera before closing.
                await screen?.stopPreview()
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
        guard let screen = prejoin else { return }
        startMic = mic
        startCamera = camera
        prejoin = nil
        UIView.animate(withDuration: 0.25, animations: { screen.alpha = 0 }, completion: { _ in screen.removeFromSuperview() })
        if isPreview {
            #if DEBUG
            simulation = MeetingSimulation(arguments: ProcessInfo.processInfo.arguments, micOn: mic, cameraOn: camera)
            #endif
            joinedAt = Date()
            noteRecordingIfNeeded()
            showStatus(nil, loading: false)
            refresh()
        } else {
            connect()
        }
        loadInviteInfo(force: false)
    }

    // MARK: "Mời thêm người" and "Chia sẻ link"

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

    private func applyInviteInfo(canInvite: Bool, shareURL: String?, inMeeting: Set<String>) {
        let changed = canInvite != self.canInvite || shareURL != self.shareURL
        self.canInvite = canInvite
        self.shareURL = shareURL
        inMeetingIDs = inMeeting
        if changed { moreButton.menu = moreMenu() }
        peopleSheet?.setInviteActions(invite: canInvite, share: shareURL != nil)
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
        refreshTimer?.invalidate()
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
    }

    private func buildLayout() {
        titleLabel.text = join.title?.isEmpty == false ? join.title : fallbackTitle
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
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
        [titles, recordingPill, peopleButton].forEach(header.addArrangedSubview)
        header.alignment = .center
        header.spacing = 12
        // Readable over any video, on top of the shade.
        [titleLabel, subtitleLabel].forEach {
            $0.layer.shadowColor = UIColor.black.cgColor
            $0.layer.shadowOpacity = 0.6
            $0.layer.shadowRadius = 4
            $0.layer.shadowOffset = .zero
        }

        banner.label.textColor = .white
        banner.label.textAlignment = .center
        banner.isHidden = true

        screenContainer.backgroundColor = .black
        screenContainer.layer.cornerRadius = 22
        screenContainer.layer.cornerCurve = .continuous
        screenContainer.layer.masksToBounds = true
        screenContainer.isHidden = true
        screenView.layoutMode = .fit
        [screenView, screenName].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; screenContainer.addSubview($0) }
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
        // two people with your corner picture, grid, screen share + strip).
        tileScroll.showsHorizontalScrollIndicator = false
        tileScroll.showsVerticalScrollIndicator = false
        stage.addSubview(screenContainer)
        stage.addSubview(tileScroll)

        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .body)
        spinner.color = .white

        micButton.addAction(UIAction { [weak self] _ in self?.toggleMicrophone() }, for: .touchUpInside)
        cameraButton.addAction(UIAction { [weak self] _ in self?.toggleCamera() }, for: .touchUpInside)
        chatButton.addAction(UIAction { [weak self] _ in self?.toggleChat() }, for: .touchUpInside)
        handButton.addAction(UIAction { [weak self] _ in self?.toggleHand() }, for: .touchUpInside)
        leaveButton.addAction(UIAction { [weak self] _ in self?.leave() }, for: .touchUpInside)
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
        [stage, topScrim, bottomScrim, header, banner, statusLabel, spinner, controls, reactionsStack].forEach {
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
            banner.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            banner.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: stage.leadingAnchor, constant: 16),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 30),
            statusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -16),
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

    private func showStatus(_ text: String?, loading: Bool) {
        statusLabel.text = text
        statusLabel.isHidden = text == nil
        loading ? spinner.startAnimating() : spinner.stopAnimating()
        stage.isHidden = text != nil
        if text != nil { banner.isHidden = true }
        // While joining nothing can be pressed; afterwards "Rời họp" always closes.
        controls.isHidden = loading
        [micButton, cameraButton, chatButton, handButton, moreButton, peopleButton].forEach {
            $0.isEnabled = text == nil
            $0.alpha = text == nil ? 1 : 0.4
        }
    }

    private func connect() {
        showStatus("Đang vào cuộc họp…", loading: true)
        Task { @MainActor in
            do {
                try await room.connect(url: join.url, token: join.token)
                joinedAt = Date()
                noteRecordingIfNeeded()
                Task { @MainActor [weak self] in
                    guard let self, let history = try? await MeetingChat.history(token: self.join.token) else { return }
                    self.addChat(history, countUnread: false)
                }
                showStatus(nil, loading: false)
                // As chosen before joining.
                if startMic { await enable(camera: false) }
                if startCamera { await enable(camera: true) }
                refreshTimer?.invalidate()
                // Own-track changes and speaking raise few callbacks: refresh
                // the tiles (and the call time) once a second while in the meeting.
                refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.refresh() }
                }
                refresh()
                askAboutNearbyPeople()
            } catch {
                showStatus("Không vào được cuộc họp. \(error.localizedDescription)", loading: false)
            }
        }
    }

    /// Microphone first, then camera; one retry, as right after joining the
    /// first publish can fail.
    private func enable(camera: Bool) async {
        // "Ngồi cùng phòng" turned on while joining keeps the micro off.
        if !camera && sameRoom { return }
        for attempt in 0..<2 {
            do {
                if camera { try await room.localParticipant.setCamera(enabled: true) } else { try await room.localParticipant.setMicrophone(enabled: true) }
                return
            } catch {
                if attempt == 0 { try? await Task.sleep(nanoseconds: 1_000_000_000); continue }
                mediaWarning = camera ? "Không bật được camera. Hãy cho phép trong Cài đặt." : "Không bật được micro. Hãy cho phép trong Cài đặt."
            }
        }
    }

    private func disconnected(_ error: LiveKitError?) {
        guard !leaving else { return }
        refreshTimer?.invalidate()
        let message: String
        if error?.type == .roomDeleted {
            message = "Cuộc họp đã kết thúc."
        } else if error == nil {
            message = "Bạn đã rời cuộc họp."
        } else {
            message = "Mất kết nối tới cuộc họp."
        }
        showStatus(message, loading: false)
        screenContainer.isHidden = true
    }

    // MARK: Refresh

    /// You first, then everyone else by name.
    private var people: [MeetingPerson] {
        #if DEBUG
        if let simulation { return simulation.people }
        #endif
        let remotes = room.remoteParticipants.values
            .sorted { ($0.name ?? "") < ($1.name ?? "") }
            .map { MeetingPerson($0, isLocal: false, id: $0.identity?.stringValue ?? $0.sid?.stringValue ?? "?") }
        return [MeetingPerson(room.localParticipant, isLocal: true, id: Self.localID)] + remotes
    }

    private func refresh() {
        guard isPreview || room.connectionState == .connected || room.connectionState == .reconnecting else { return }
        let people = self.people
        let local = room.localParticipant
        guard let me = people.first(where: \.isLocal) else { return }
        var count = AttributedString("\(people.count)")
        count.font = .systemFont(ofSize: 14, weight: .bold)
        peopleButton.configuration?.attributedTitle = count
        peopleButton.accessibilityValue = "\(people.count) người"
        updateClock()
        let notes = [
            room.connectionState == .reconnecting ? "Đang kết nối lại…" : nil,
            local.isScreenShareEnabled() ? "Bạn đang chia sẻ màn hình cho mọi người" : nil,
            sameRoom ? MeetingSameRoomText.bannerNote : nil,
            recordingNoteUntil.map { Date() < $0 } == true ? "Cuộc họp được ghi âm để tạo biên bản tự động." : nil,
            mediaWarning,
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
        } else {
            screenView.track = nil
            screenContainer.isHidden = true
        }
        #if DEBUG
        simulatedScreen.isHidden = sharer == nil || sharer?.screen != nil
        #endif

        let ids = people.map(\.id)
        if ids != tileOrder || (sharer != nil) != sharing {
            let first = tileOrder.isEmpty
            syncTiles(ids)
            sharing = sharer != nil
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
        let raised = me.handRaised
        handButton.setLook(background: raised ? .systemYellow : MeetingStyle.control, foreground: raised ? .black : .white)
        handButton.accessibilityLabel = raised ? "Hạ tay" : "Giơ tay"
        // A camera turned off and on again gets a new capturer: blur it again.
        if blurOn, let processor = blurProcessor, let track = localCameraTrack, track.processor == nil {
            track.processor = processor
        }
        peopleSheet?.reload(people: peopleForSheet, isOrganizer: join.isOrganizer == true)
    }

    /// "● 05:12": time since you joined. Online meetings have no planned
    /// end (they run until the organiser ends them), so none is shown.
    private func updateClock() {
        var parts: [String] = []
        if let joinedAt {
            let seconds = max(0, Int(Date().timeIntervalSince(joinedAt)))
            parts.append(seconds >= 3600
                ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                : String(format: "%02d:%02d", seconds / 60, seconds % 60))
        }
        let text = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: MeetingStyle.red, .font: subtitleLabel.font as Any])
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
            if id == Self.localID {
                let pan = UIPanGestureRecognizer(target: self, action: #selector(dragOwnPicture(_:)))
                pan.delegate = self
                tile.addGestureRecognizer(pan)
            }
            tiles[id] = tile
            tileScroll.addSubview(tile)
        }
    }

    private var isPairLayout: Bool { !sharing && tileOrder.count == 2 }

    /// The part of the screen between the header and the buttons, in the
    /// stage's coordinates (the stage covers the whole screen).
    private var openArea: CGRect {
        let bounds = stage.bounds
        let top = header.frame.maxY + 12
        let bottom = controls.isHidden ? view.safeAreaLayoutGuide.layoutFrame.maxY - 8 : controls.frame.minY - 14
        let guide = view.safeAreaLayoutGuide.layoutFrame
        return CGRect(x: max(8, guide.minX + 8), y: top, width: min(bounds.width, guide.maxX) - max(8, guide.minX + 8) - 8, height: max(80, bottom - top))
    }

    /// Alone: you fill the screen. Two people: the other person fills it and
    /// you are a small picture in a corner. More: a grid between the header
    /// and the buttons (scrolls past nine). Screen share: the screen, people
    /// in a strip.
    private func layoutStage() {
        let bounds = stage.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        let area = openArea
        let gap: CGFloat = 8
        let ids = tileOrder
        let clear = UIEdgeInsets(top: area.minY, left: 0, bottom: bounds.maxY - area.maxY, right: 0)
        if sharing {
            let strip = min(140, max(96, (area.height * 0.24).rounded()))
            screenContainer.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height - strip - gap)
            tileScroll.frame = CGRect(x: area.minX, y: area.maxY - strip, width: area.width, height: strip)
            let width = (strip * 0.8).rounded()
            let used = max(0, CGFloat(ids.count) * (width + gap) - gap)
            // Few people: the strip is centred under the screen, not left-aligned.
            let lead = max(0, ((area.width - used) / 2).rounded())
            for (index, id) in ids.enumerated() {
                guard let tile = tiles[id] else { continue }
                tile.compact = true
                tile.fullBleed = false
                tile.floating = false
                tile.overlayInsets = .zero
                tile.frame = CGRect(x: lead + CGFloat(index) * (width + gap), y: 0, width: width, height: strip)
            }
            tileScroll.contentSize = CGSize(width: used + lead, height: strip)
            return
        }
        screenContainer.frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: 0)
        tileScroll.frame = bounds
        if ids.count <= 2 {
            tileScroll.contentSize = bounds.size
            for id in ids {
                guard let tile = tiles[id] else { continue }
                let corner = ids.count == 2 && id == Self.localID
                tile.compact = corner
                tile.fullBleed = !corner
                tile.floating = corner
                guard corner else {
                    tile.overlayInsets = clear
                    tile.frame = bounds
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
        for (index, id) in ids.enumerated() {
            guard let tile = tiles[id] else { continue }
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
        // Only your corner picture is dragged; in a grid the stage scrolls.
        gestureRecognizer is UIPanGestureRecognizer ? isPairLayout : true
    }

    @objc private func dragOwnPicture(_ pan: UIPanGestureRecognizer) {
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
            do { try await local.setMicrophone(enabled: !local.isMicrophoneEnabled()) } catch { present(OnlineMeetingJoinUI.alert("Không đổi được micro. Hãy cho phép dùng micro trong Cài đặt."), animated: true) }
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
            do { try await local.setCamera(enabled: !local.isCameraEnabled()) } catch { present(OnlineMeetingJoinUI.alert("Không đổi được camera. Hãy cho phép dùng camera trong Cài đặt."), animated: true) }
            refresh()
        }
    }

    // MARK: Chat

    private var ownIdentity: String {
        #if DEBUG
        if simulation != nil { return MeetingSimulation.ownIdentity }
        #endif
        return room.localParticipant.identity?.stringValue ?? ""
    }

    private func addChat(_ incoming: [MeetingChat.Message], countUnread: Bool) {
        var byId = Dictionary(chatMessages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh = 0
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
                fresh += 1
                changed = true
            }
        }
        guard changed else { return }
        chatMessages = byId.values.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
        if countUnread && chatSheet == nil { unreadChat += fresh }
        chatButton.setBadge(unreadChat)
        chatSheet?.show(chatMessages, own: ownIdentity)
    }

    private func toggleChat() {
        if chatSheet != nil {
            dismiss(animated: true)
            return
        }
        unreadChat = 0
        chatButton.setBadge(0)
        let sheet = MeetingChatSheet()
        sheet.onSend = { [weak self] text, done in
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
                    let sent = try await MeetingChat.send(token: self.join.token, text: text)
                    self.addChat([sent], countUnread: false)
                    done(nil)
                } catch {
                    done(error.localizedDescription)
                }
            }
        }
        sheet.show(chatMessages, own: ownIdentity)
        chatSheet = sheet
        // Half height leaves the video visible and usable above the chat.
        presentSheet(sheet, detents: [.medium(), .large()], undimmedMedium: true)
    }

    /// Meeting sheets: dark like the meeting, the app's red for actions.
    private func presentSheet(_ root: UIViewController, detents: [UISheetPresentationController.Detent], undimmedMedium: Bool = false) {
        guard presentedViewController == nil else { return }
        let navigation = UINavigationController(rootViewController: root)
        MeetingStyle.applySheetStyle(navigation)
        if let controller = navigation.sheetPresentationController {
            controller.detents = detents
            controller.prefersGrabberVisible = true
            controller.preferredCornerRadius = 24
            if undimmedMedium { controller.largestUndimmedDetentIdentifier = .medium }
        }
        present(navigation, animated: true)
    }

    private func showPeople() {
        let sheet = MeetingPeopleSheet()
        sheet.onMuteAll = { [weak self] in self?.control("mute-all", body: [:], done: "Đã tắt mic của mọi người.") }
        sheet.onMute = { [weak self] identity in self?.control("mute", body: ["identity": identity], done: nil) }
        sheet.onRemove = { [weak self] identity, name in self?.confirmRemove(identity: identity, name: name) }
        sheet.onInvite = { [weak self] in self?.showInvitePicker() }
        sheet.onShare = { [weak self] source in self?.shareLink(source: source) }
        peopleSheet = sheet
        presentSheet(sheet, detents: [.medium(), .large()])
        sheet.reload(people: peopleForSheet, isOrganizer: join.isOrganizer == true)
        sheet.setInviteActions(invite: canInvite, share: shareURL != nil)
    }

    private func confirmRemove(identity: String, name: String) {
        let alert = UIAlertController(title: "Mời \(name) ra khỏi phòng?", message: "Người này sẽ bị ngắt khỏi cuộc họp.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        alert.addAction(UIAlertAction(title: "Mời ra", style: .destructive) { [weak self] _ in
            self?.control("remove", body: ["identity": identity], done: nil)
        })
        topPresenter.present(alert, animated: true)
    }

    /// The open sheet when there is one, otherwise this screen.
    private var topPresenter: UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    /// Organiser controls through the API (the server does them in LiveKit).
    private func control(_ action: String, body: [String: Any], done: String?) {
        #if DEBUG
        if let simulation {
            simulation.control(action, identity: body["identity"] as? String)
            if let done { topPresenter.present(OnlineMeetingJoinUI.alert(done), animated: true) }
            refresh()
            return
        }
        #endif
        Task { @MainActor in
            do {
                try await MeetingControl.post(action, body: body, token: join.token)
                if let done { topPresenter.present(OnlineMeetingJoinUI.alert(done), animated: true) }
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
                try await MeetingControl.post("hand", body: ["raised": raise], token: join.token)
            } catch {
                present(OnlineMeetingJoinUI.alert(error.localizedDescription), animated: true)
            }
            refresh()
        }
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
                    if wantMicro { topPresenter.present(OnlineMeetingJoinUI.alert("Không bật được micro. Hãy cho phép dùng micro trong Cài đặt."), animated: true) }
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
        // The refresh timer hides it; the preview has none, so hide it here.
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

    private func leave() {
        leaving = true
        refreshTimer?.invalidate()
        Task { @MainActor in
            await room.disconnect()
        }
        dismiss(animated: true)
    }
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
        guard let token else { throw NetworkError.unauthorized }
        return try await APIClient.shared.request(
            "me/meeting-bookings/\(bookingID)/join", method: "POST", token: token
        )
    }
}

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
    }
}


/// Chat inside an online meeting: stored by the API and broadcast through
/// LiveKit (topic below). Authorised by the meeting's own LiveKit token.
enum MeetingChat {
    static let topic = "sukavina.chat"

    struct Message: Codable {
        let id: String
        let employeeId: String
        let senderName: String
        let text: String
        let createdAt: String
        /// Broadcast of a long message: `text` is a preview; the history has it all.
        var truncated: Bool? = nil
    }

    private struct ErrorBody: Decodable { let message: String? }

    private static func request(_ method: String, token: String, body: Data? = nil) -> URLRequest? {
        guard let url = URL(string: "meeting-chat", relativeTo: SukavinaServer.api) else { return nil }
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

    static func history(token: String) async throws -> [Message] {
        guard let request = request("GET", token: token) else { return [] }
        let (data, response) = try await NetworkSessions.api.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return try JSONDecoder().decode([Message].self, from: data)
    }

    static func send(token: String, text: String) async throws -> Message {
        let body = try JSONSerialization.data(withJSONObject: ["text": text, "clientId": UUID().uuidString])
        guard let request = request("POST", token: token, body: body) else { throw URLError(.badURL) }
        let (data, response) = try await NetworkSessions.api.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.message ?? "Không gửi được tin nhắn."
            throw NSError(domain: "MeetingChat", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return try JSONDecoder().decode(Message.self, from: data)
    }

    static func clock(_ createdAt: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = formatter.date(from: createdAt) else { return "" }
        return MeetingPresentation.clock.string(from: date)
    }
}

/// "Trò chuyện": a native sheet over the meeting. At half height the video
/// stays visible; typing opens it fully. Messages look like the Messages app.
private final class MeetingChatSheet: UIViewController, UITextViewDelegate {
    var onSend: ((String, @escaping (String?) -> Void) -> Void)?
    private let scroll = UIScrollView()
    private let list = UIStackView()
    private let input = UITextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system)
    private let errorLabel = UILabel()
    private var inputHeight: NSLayoutConstraint?
    private var messages: [MeetingChat.Message] = []
    private var own = ""
    private var sending = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Trò chuyện"
        view.backgroundColor = MeetingStyle.sheet
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))
        list.axis = .vertical
        list.spacing = 4
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(list)

        input.font = .preferredFont(forTextStyle: .body)
        input.adjustsFontForContentSizeCategory = true
        input.textColor = .label
        input.backgroundColor = MeetingStyle.field
        input.textColor = .white
        input.layer.cornerRadius = 19
        input.layer.cornerCurve = .continuous
        input.textContainerInset = UIEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        input.isScrollEnabled = false
        input.delegate = self
        input.accessibilityLabel = "Nội dung tin nhắn"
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
        errorLabel.textColor = .systemRed
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true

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
        [scroll, composer].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; view.addSubview($0) }
        list.translatesAutoresizingMaskIntoConstraints = false
        let height = input.heightAnchor.constraint(equalToConstant: 38)
        inputHeight = height
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: composer.topAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            list.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 14),
            list.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -14),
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
        render()
    }

    @objc private func close() { dismiss(animated: true) }

    func show(_ messages: [MeetingChat.Message], own: String) {
        self.messages = messages
        self.own = own
        if isViewLoaded { render() }
    }

    private func render() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !messages.isEmpty else {
            let icon = UIImageView(image: UIImage(systemName: "bubble.left.and.bubble.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 34)))
            icon.tintColor = .tertiaryLabel
            let label = UILabel()
            label.text = "Chưa có tin nhắn nào.\nTin nhắn được giữ lại cho người vào sau."
            label.font = .preferredFont(forTextStyle: .footnote)
            label.textColor = MeetingStyle.secondaryText
            label.textAlignment = .center
            label.numberOfLines = 0
            let empty = UIStackView(arrangedSubviews: [icon, label])
            empty.axis = .vertical
            empty.spacing = 10
            empty.alignment = .center
            empty.isLayoutMarginsRelativeArrangement = true
            empty.layoutMargins = UIEdgeInsets(top: 36, left: 0, bottom: 0, right: 0)
            list.addArrangedSubview(empty)
            return
        }
        var previousSender: String?
        for message in messages {
            let mine = message.employeeId == own
            let newSender = message.employeeId != previousSender
            if newSender, let last = list.arrangedSubviews.last { list.setCustomSpacing(12, after: last) }
            if !mine && newSender {
                let name = UILabel()
                name.text = message.senderName
                name.font = .systemFont(ofSize: 12, weight: .semibold)
                name.textColor = MeetingStyle.secondaryText
                let nameRow = UIStackView(arrangedSubviews: [name, UIView()])
                nameRow.isLayoutMarginsRelativeArrangement = true
                nameRow.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 0)
                list.addArrangedSubview(nameRow)
                list.setCustomSpacing(3, after: nameRow)
            }
            previousSender = message.employeeId
            let body = UILabel()
            body.text = message.text
            body.numberOfLines = 0
            body.font = .preferredFont(forTextStyle: .body)
            body.textColor = mine ? .white : .label
            let time = UILabel()
            time.text = MeetingChat.clock(message.createdAt)
            time.font = .systemFont(ofSize: 11, weight: .medium)
            time.textColor = mine ? UIColor.white.withAlphaComponent(0.75) : .secondaryLabel
            time.textAlignment = .right
            let bubble = UIStackView(arrangedSubviews: [body, time])
            bubble.axis = .vertical
            bubble.spacing = 1
            bubble.isLayoutMarginsRelativeArrangement = true
            bubble.layoutMargins = UIEdgeInsets(top: 8, left: 13, bottom: 6, right: 13)
            bubble.backgroundColor = mine ? MeetingStyle.red : MeetingStyle.sheetCard
            bubble.layer.cornerRadius = 18
            bubble.layer.cornerCurve = .continuous
            let row = UIStackView(arrangedSubviews: mine ? [UIView(), bubble] : [bubble, UIView()])
            bubble.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.8).isActive = true
            list.addArrangedSubview(row)
        }
        view.layoutIfNeeded()
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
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
        sending = true
        sendButton.isEnabled = false
        errorLabel.isHidden = true
        onSend?(text) { [weak self] failure in
            guard let self else { return }
            self.sending = false
            if let failure {
                self.errorLabel.text = failure
                self.errorLabel.isHidden = false
            } else {
                self.input.text = ""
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
}

/// "Mọi người": hands first; the organiser can mute everyone, mute one
/// person or remove them.
private final class MeetingPeopleSheet: UITableViewController {
    var onMuteAll: (() -> Void)?
    var onMute: ((String) -> Void)?
    var onRemove: ((String, String) -> Void)?
    /// "Mời thêm người" and "Chia sẻ link" (the tapped button, for the iPad popover).
    var onInvite: (() -> Void)?
    var onShare: ((UIView) -> Void)?
    private var showsInvite = false
    private var showsShare = false
    private struct Row { let identity: String; let name: String; let mic: Bool; let hand: Bool; let quality: String?; let isSelf: Bool }
    private var rows: [Row] = []
    private var isOrganizer = false

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "person")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Đóng", style: .plain, target: self, action: #selector(close))
        buildInviteHeader()
    }

    @objc private func close() { dismiss(animated: true) }

    /// Shown to everyone once the meeting's details allow it.
    func setInviteActions(invite: Bool, share: Bool) {
        guard invite != showsInvite || share != showsShare else { return }
        showsInvite = invite
        showsShare = share
        guard isViewLoaded else { return }
        buildInviteHeader()
    }

    private func buildInviteHeader() {
        guard showsInvite || showsShare else {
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
        let row = UIStackView(arrangedSubviews: buttons)
        row.spacing = 10
        row.distribution = .fillEqually
        // Large text: one button per line, so no title is cut.
        row.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        let stack = UIStackView(arrangedSubviews: [row])
        stack.axis = .vertical
        stack.spacing = 8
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

    func reload(people: [MeetingPerson], isOrganizer: Bool) {
        self.isOrganizer = isOrganizer
        rows = people.map { person in
            Row(identity: person.identity, name: person.name, mic: person.micOn,
                hand: person.handRaised, quality: MeetingReactions.qualityText(person.quality),
                isSelf: person.isLocal)
        }
        title = "Người tham gia (\(rows.count))"
        navigationItem.rightBarButtonItem = isOrganizer
            ? {
                // An icon, so the title "Người tham gia (n)" is never cut.
                let item = UIBarButtonItem(image: UIImage(systemName: "mic.slash"), style: .plain, target: self, action: #selector(muteAll))
                item.accessibilityLabel = "Tắt mic tất cả"
                return item
            }()
            : nil
        guard isViewLoaded else { return }
        tableView.reloadData()
    }

    @objc private func muteAll() { onMuteAll?() }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "person", for: indexPath)
        cell.backgroundColor = .clear
        let row = rows[indexPath.row]
        var content = cell.defaultContentConfiguration()
        content.image = MeetingStyle.avatarImage(for: row.name)
        content.imageProperties.cornerRadius = 18
        content.text = row.name + (row.isSelf ? " (Bạn)" : "") + (row.hand ? "  ✋" : "")
        content.textProperties.font = .systemFont(ofSize: 16, weight: .semibold)
        content.secondaryText = [row.mic ? "Micro đang bật" : "Đã tắt micro", row.quality].compactMap { $0 }.joined(separator: " · ")
        content.secondaryTextProperties.color = row.mic ? MeetingStyle.secondaryText : MeetingStyle.mutedMic
        cell.contentConfiguration = content
        // The organiser taps a row for "Tắt mic / Mời ra": a quiet "…" says so
        // (the system ⓘ took the red tint and looked like an error).
        if isOrganizer && !row.isSelf {
            let more = UIImageView(image: UIImage(systemName: "ellipsis.circle"))
            more.tintColor = MeetingStyle.secondaryText
            cell.accessoryView = more
        } else {
            cell.accessoryView = nil
        }
        cell.selectionStyle = isOrganizer && !row.isSelf ? .default : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        showActions(for: indexPath)
    }

    private func showActions(for indexPath: IndexPath) {
        guard isOrganizer, rows.indices.contains(indexPath.row) else { return }
        let row = rows[indexPath.row]
        guard !row.isSelf else { return }
        let sheet = UIAlertController(title: row.name, message: nil, preferredStyle: .actionSheet)
        if row.mic {
            sheet.addAction(UIAlertAction(title: "Tắt mic", style: .default) { [weak self] _ in self?.onMute?(row.identity) })
        }
        sheet.addAction(UIAlertAction(title: "Mời ra", style: .destructive) { [weak self] _ in self?.onRemove?(row.identity, row.name) })
        sheet.addAction(UIAlertAction(title: "Hủy", style: .cancel))
        if let popover = sheet.popoverPresentationController, let cell = tableView.cellForRow(at: indexPath) {
            popover.sourceView = cell
            popover.sourceRect = cell.bounds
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

        var cameraConfig = UIButton.Configuration.tinted()
        cameraConfig.title = "Đổi camera trước / sau"
        cameraConfig.image = UIImage(systemName: "arrow.triangle.2.circlepath.camera")
        cameraConfig.imagePadding = 8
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

#if DEBUG
/// UI tests only (launch argument -UITestOnlineMeetingPreview): a meeting
/// without LiveKit or the network. `-UITestMeetingPeople <n>` puts n people
/// in it (you and n - 1 made-up colleagues; some with the micro off, a raised
/// hand, speaking or a weak connection) and `-UITestMeetingShare` has the
/// first colleague share their screen. Not in Release builds.
private final class MeetingSimulation {
    static let ownIdentity = "sim-self"
    /// "Chia sẻ link" in the simulation (never opened by the tests).
    static let shareURL = "https://sukavinagroup.net/hop/xem-truoc"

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
    }

    var micOn: Bool
    var cameraOn: Bool
    var handTime: Double?
    private(set) var colleagues: [Colleague]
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
                sharing: share && index == 0
            )
        }
    }

    var people: [MeetingPerson] {
        let me = MeetingPerson(
            id: "local", identity: Self.ownIdentity, name: "Trần Minh Tuấn", isLocal: true, micOn: micOn, cameraOn: cameraOn,
            speaking: false, handTime: handTime, quality: .excellent, camera: nil, screen: nil, sharing: false
        )
        return [me] + colleagues.sorted { $0.name < $1.name }.map {
            MeetingPerson(
                id: $0.identity, identity: $0.identity, name: $0.name, isLocal: false, micOn: $0.micOn, cameraOn: false,
                speaking: $0.speaking, handTime: $0.handTime, quality: $0.quality, camera: nil, screen: nil, sharing: $0.sharing
            )
        }
    }

    /// The organiser's controls, done here instead of by the server.
    func control(_ action: String, identity: String?) {
        switch action {
        case "mute-all":
            for index in colleagues.indices { colleagues[index].micOn = false }
        case "mute":
            if let index = colleagues.firstIndex(where: { $0.identity == identity }) { colleagues[index].micOn = false }
        case "remove":
            colleagues.removeAll { $0.identity == identity }
        default:
            break
        }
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
