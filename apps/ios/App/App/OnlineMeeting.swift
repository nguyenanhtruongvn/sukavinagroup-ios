import AVFoundation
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
}

enum OnlineMeetingRules {
    /// Same rule as the API: the meeting opens 15 minutes before it starts.
    static let joinEarly: TimeInterval = 15 * 60

    /// Online meetings have no fixed end: open until ended, at most this long.
    static let maxDuration: TimeInterval = 12 * 60 * 60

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
            let controller = OnlineMeetingViewController(join: join, fallbackTitle: title)
            controller.modalPresentationStyle = .fullScreen
            presenter.present(controller, animated: true)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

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

/// Forwards LiveKit room callbacks (any thread) to the main thread.
private final class OnlineMeetingRoomEvents: NSObject, RoomDelegate, @unchecked Sendable {
    var onChange: (() -> Void)?
    var onDisconnect: ((LiveKitError?) -> Void)?

    private func change() { DispatchQueue.main.async { [weak self] in self?.onChange?() } }
    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) { change() }
    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) { change() }
    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) { change() }
    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) { change() }
    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        DispatchQueue.main.async { [weak self] in self?.onDisconnect?(error) }
    }
}

/// One person: camera video, or initials when the camera is off.
private final class OnlineMeetingTile: UIView {
    let videoView = VideoView()
    private let avatar = UILabel()
    private let nameLabel = PaddingLabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.14, green: 0.14, blue: 0.17, alpha: 1)
        layer.cornerRadius = 16
        layer.masksToBounds = true
        layer.borderColor = UIColor(red: 0.18, green: 0.83, blue: 0.5, alpha: 1).cgColor
        videoView.layoutMode = .fill
        avatar.textAlignment = .center
        avatar.textColor = .white
        avatar.font = .systemFont(ofSize: 26, weight: .heavy)
        avatar.backgroundColor = UIColor(red: 0.85, green: 0.17, blue: 0.22, alpha: 1)
        avatar.layer.cornerRadius = 36
        avatar.layer.masksToBounds = true
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        nameLabel.layer.cornerRadius = 8
        nameLabel.layer.masksToBounds = true
        [videoView, avatar, nameLabel].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; addSubview($0) }
        NSLayoutConstraint.activate([
            videoView.topAnchor.constraint(equalTo: topAnchor), videoView.bottomAnchor.constraint(equalTo: bottomAnchor),
            videoView.leadingAnchor.constraint(equalTo: leadingAnchor), videoView.trailingAnchor.constraint(equalTo: trailingAnchor),
            avatar.centerXAnchor.constraint(equalTo: centerXAnchor), avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: 72), avatar.heightAnchor.constraint(equalToConstant: 72),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            nameLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { nil }

    func update(_ participant: Participant, isLocal: Bool) {
        let name = participant.name?.isEmpty == false ? participant.name! : (participant.identity?.stringValue ?? "")
        let camera = participant.firstCameraPublication?.isMuted == false ? participant.firstCameraVideoTrack : nil
        if videoView.track !== camera { videoView.track = camera }
        videoView.isHidden = camera == nil
        avatar.isHidden = camera != nil
        avatar.text = OnlineMeetingViewController.initials(name)
        nameLabel.text = (participant.isMicrophoneEnabled() ? "🎙️ " : "🔇 ") + name + (isLocal ? " (Bạn)" : "")
        layer.borderWidth = participant.isSpeaking ? 2 : 0
    }
}

private final class PaddingLabel: UILabel {
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: UIEdgeInsets(top: 3, left: 8, bottom: 3, right: 8))) }
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 16, height: size.height + 6)
    }
}

final class OnlineMeetingViewController: UIViewController {
    private let join: OnlineMeetingJoin
    private let fallbackTitle: String
    private let room = Room()
    private let events = OnlineMeetingRoomEvents()
    private var tiles: [String: OnlineMeetingTile] = [:]
    private var tileOrder: [String] = []
    private var refreshTimer: Timer?
    private var leaving = false
    private var idleTimerWasDisabled = false
    private var mediaWarning: String?

    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let countLabel = UILabel()
    private let bannerLabel = UILabel()
    private let screenView = VideoView()
    private let screenName = PaddingLabel()
    private let screenContainer = UIView()
    private let grid = UIStackView()
    private let scroll = UIScrollView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let micButton = UIButton(type: .system)
    private let cameraButton = UIButton(type: .system)
    private let peopleButton = UIButton(type: .system)
    private let leaveButton = UIButton(type: .system)
    private let controls = UIStackView()

    init(join: OnlineMeetingJoin, fallbackTitle: String) {
        self.join = join
        self.fallbackTitle = fallbackTitle
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    static func initials(_ name: String) -> String {
        let parts = name.split(whereSeparator: \.isWhitespace).suffix(2)
        let letters = parts.compactMap { $0.first.map { String($0).uppercased() } }.joined()
        return letters.isEmpty ? "?" : letters
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
        buildLayout()
        events.onChange = { [weak self] in self?.refresh() }
        events.onDisconnect = { [weak self] error in self?.disconnected(error) }
        room.add(delegate: events)
        idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        connect()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || presentingViewController == nil else { return }
        refreshTimer?.invalidate()
        UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
    }

    private func buildLayout() {
        let header = UIStackView()
        header.axis = .vertical
        header.spacing = 2
        let eyebrow = UILabel()
        eyebrow.text = "HỌP TRỰC TUYẾN"
        eyebrow.font = .systemFont(ofSize: 11, weight: .heavy)
        eyebrow.textColor = UIColor(red: 1, green: 0.54, blue: 0.57, alpha: 1)
        titleLabel.text = join.title?.isEmpty == false ? join.title : fallbackTitle
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .white
        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.textColor = UIColor(white: 0.72, alpha: 1)
        if let ends = join.endsAt.flatMap(Self.parseDate) {
            subtitleLabel.text = "Dự kiến kết thúc \(MeetingPresentation.clock.string(from: ends))"
        }
        [eyebrow, titleLabel, subtitleLabel].forEach(header.addArrangedSubview)
        countLabel.font = .systemFont(ofSize: 13, weight: .bold)
        countLabel.textColor = .white

        bannerLabel.font = .systemFont(ofSize: 13, weight: .bold)
        bannerLabel.textColor = UIColor(red: 1, green: 0.84, blue: 0.4, alpha: 1)
        bannerLabel.textAlignment = .center
        bannerLabel.isHidden = true

        screenContainer.backgroundColor = .black
        screenContainer.layer.cornerRadius = 16
        screenContainer.layer.masksToBounds = true
        screenContainer.isHidden = true
        screenView.layoutMode = .fit
        screenName.font = .systemFont(ofSize: 12, weight: .semibold)
        screenName.textColor = .white
        screenName.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        screenName.layer.cornerRadius = 8
        screenName.layer.masksToBounds = true
        [screenView, screenName].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; screenContainer.addSubview($0) }

        grid.axis = .vertical
        grid.spacing = 8
        scroll.addSubview(grid)
        grid.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.textColor = .white
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .body)
        spinner.color = .white

        configure(micButton, symbol: "mic.fill", title: "Micro") { [weak self] in self?.toggleMicrophone() }
        configure(cameraButton, symbol: "video.fill", title: "Camera") { [weak self] in self?.toggleCamera() }
        configure(peopleButton, symbol: "person.2.fill", title: "Mọi người") { [weak self] in self?.showPeople() }
        configure(leaveButton, symbol: "phone.down.fill", title: "Rời họp") { [weak self] in self?.leave() }
        leaveButton.backgroundColor = UIColor(red: 0.9, green: 0.19, blue: 0.23, alpha: 1)
        [micButton, cameraButton, peopleButton, leaveButton].forEach(controls.addArrangedSubview)
        controls.distribution = .fillEqually
        controls.spacing = 10

        let headerRow = UIStackView(arrangedSubviews: [header, countLabel])
        headerRow.alignment = .center
        [headerRow, bannerLabel, screenContainer, scroll, statusLabel, spinner, controls].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: guide.topAnchor, constant: 10),
            headerRow.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            headerRow.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            bannerLabel.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 6),
            bannerLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            bannerLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            screenContainer.topAnchor.constraint(equalTo: bannerLabel.bottomAnchor, constant: 8),
            screenContainer.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 10),
            screenContainer.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -10),
            screenContainer.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.38),
            screenView.topAnchor.constraint(equalTo: screenContainer.topAnchor),
            screenView.bottomAnchor.constraint(equalTo: screenContainer.bottomAnchor),
            screenView.leadingAnchor.constraint(equalTo: screenContainer.leadingAnchor),
            screenView.trailingAnchor.constraint(equalTo: screenContainer.trailingAnchor),
            screenName.leadingAnchor.constraint(equalTo: screenContainer.leadingAnchor, constant: 8),
            screenName.bottomAnchor.constraint(equalTo: screenContainer.bottomAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: screenContainer.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -10),
            grid.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            grid.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 30),
            statusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -16),
            controls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -10),
            controls.heightAnchor.constraint(equalToConstant: 64),
        ])
        // The shared screen takes space only while someone shares.
        screenCollapsed = screenContainer.heightAnchor.constraint(equalToConstant: 0)
        screenCollapsed?.isActive = true
    }

    private var screenCollapsed: NSLayoutConstraint?

    private func configure(_ button: UIButton, symbol: String, title: String, action: @escaping () -> Void) {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        configuration.imagePlacement = .top
        configuration.imagePadding = 4
        var text = AttributedString(title)
        text.font = .systemFont(ofSize: 11, weight: .bold)
        configuration.attributedTitle = text
        configuration.baseForegroundColor = .white
        button.configuration = configuration
        button.backgroundColor = UIColor.white.withAlphaComponent(0.1)
        button.layer.cornerRadius = 15
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    private static func parseDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    // MARK: Connection

    private func showStatus(_ text: String?, loading: Bool) {
        statusLabel.text = text
        statusLabel.isHidden = text == nil
        loading ? spinner.startAnimating() : spinner.stopAnimating()
        scroll.isHidden = text != nil
        // While joining nothing can be pressed; afterwards "Rời họp" always closes.
        controls.isHidden = loading
        [micButton, cameraButton, peopleButton].forEach { $0.isEnabled = text == nil }
    }

    private func connect() {
        showStatus("Đang vào cuộc họp…", loading: true)
        Task { @MainActor in
            do {
                try await room.connect(url: join.url, token: join.token)
                showStatus(nil, loading: false)
                await enable(camera: false)
                await enable(camera: true)
                refreshTimer?.invalidate()
                // Own-track changes and speaking raise few callbacks: refresh
                // the tiles once a second while in the meeting.
                refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.refresh() }
                }
                refresh()
            } catch {
                showStatus("Không vào được cuộc họp. \(error.localizedDescription)", loading: false)
            }
        }
    }

    /// Microphone first, then camera; one retry, as right after joining the
    /// first publish can fail.
    private func enable(camera: Bool) async {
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

    private var participants: [Participant] {
        [room.localParticipant as Participant] + room.remoteParticipants.values.sorted { ($0.name ?? "") < ($1.name ?? "") }
    }

    private func refresh() {
        guard room.connectionState == .connected || room.connectionState == .reconnecting else { return }
        let people = participants
        countLabel.text = "\(people.count) người"
        let local = room.localParticipant
        let notes = [room.connectionState == .reconnecting ? "Đang kết nối lại…" : nil, mediaWarning].compactMap { $0 }
        bannerLabel.text = notes.joined(separator: " · ")
        bannerLabel.isHidden = notes.isEmpty

        // Others' shared screen goes on top; your own would only mirror itself.
        let sharer = people.first { $0 !== local && $0.firstScreenSharePublication?.isMuted == false && $0.firstScreenShareVideoTrack != nil }
        if let sharer, let track = sharer.firstScreenShareVideoTrack {
            if screenView.track !== track { screenView.track = track }
            screenName.text = "🖥️ \(sharer.name ?? "") đang chia sẻ màn hình"
            screenContainer.isHidden = false
            screenCollapsed?.isActive = false
        } else {
            screenView.track = nil
            screenContainer.isHidden = true
            screenCollapsed?.isActive = true
        }

        let ids = people.map { $0.sid?.stringValue ?? $0.identity?.stringValue ?? UUID().uuidString }
        let columns = sharer != nil ? 3 : (people.count <= 2 ? 1 : (people.count <= 6 ? 2 : 3))
        if ids != tileOrder || grid.arrangedSubviews.first.map({ ($0 as? UIStackView)?.arrangedSubviews.count ?? 0 }) != min(columns, max(1, people.count)) {
            rebuildGrid(ids: ids, columns: columns)
        }
        for (index, person) in people.enumerated() {
            tiles[ids[index]]?.update(person, isLocal: person === local)
        }
        let micOn = local.isMicrophoneEnabled()
        let cameraOn = local.isCameraEnabled()
        micButton.configuration?.image = UIImage(systemName: micOn ? "mic.fill" : "mic.slash.fill")
        micButton.backgroundColor = micOn ? UIColor.white.withAlphaComponent(0.1) : UIColor(red: 0.35, green: 0.13, blue: 0.16, alpha: 1)
        cameraButton.configuration?.image = UIImage(systemName: cameraOn ? "video.fill" : "video.slash.fill")
        cameraButton.backgroundColor = cameraOn ? UIColor.white.withAlphaComponent(0.1) : UIColor(red: 0.35, green: 0.13, blue: 0.16, alpha: 1)
    }

    private func rebuildGrid(ids: [String], columns: Int) {
        tileOrder = ids
        let keep = Set(ids)
        tiles = tiles.filter { keep.contains($0.key) }
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let ratio: CGFloat = columns == 1 ? 0.75 : 1
        var index = 0
        while index < ids.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 8
            row.distribution = .fillEqually
            for column in 0..<columns {
                if index + column < ids.count {
                    let id = ids[index + column]
                    let tile = tiles[id] ?? OnlineMeetingTile()
                    tiles[id] = tile
                    tile.translatesAutoresizingMaskIntoConstraints = false
                    tile.heightAnchor.constraint(equalTo: tile.widthAnchor, multiplier: ratio).isActive = true
                    row.addArrangedSubview(tile)
                } else {
                    row.addArrangedSubview(UIView())
                }
            }
            grid.addArrangedSubview(row)
            index += columns
        }
    }

    // MARK: Actions

    private func toggleMicrophone() {
        let local = room.localParticipant
        Task { @MainActor in
            do { try await local.setMicrophone(enabled: !local.isMicrophoneEnabled()) } catch { present(OnlineMeetingJoinUI.alert("Không đổi được micro. Hãy cho phép dùng micro trong Cài đặt."), animated: true) }
            refresh()
        }
    }

    private func toggleCamera() {
        let local = room.localParticipant
        Task { @MainActor in
            do { try await local.setCamera(enabled: !local.isCameraEnabled()) } catch { present(OnlineMeetingJoinUI.alert("Không đổi được camera. Hãy cho phép dùng camera trong Cài đặt."), animated: true) }
            refresh()
        }
    }

    private func showPeople() {
        let local = room.localParticipant
        let lines = participants.map { person in
            (person.isMicrophoneEnabled() ? "🎙️ " : "🔇 ") + (person.name ?? "") + (person === local ? " (Bạn)" : "")
        }
        present(OnlineMeetingJoinUI.alert(lines.joined(separator: "\n")).withTitle("Người tham gia (\(lines.count))"), animated: true)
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
        return "\(live ? "Đang diễn ra" : "Sắp bắt đầu") · \(MeetingPresentation.range(booking))"
    }
}

/// iOS 18+ card row: "Đang diễn ra 09:00–10:00   [Tham gia ngay]".
struct OnlineQuickJoinRow: View {
    @Environment(\.sessionActions) private var sessionActions
    let booking: MeetingBooking
    let now: Date
    @State private var joining = false
    @State private var errorMessage: String?
    private let green = Color(red: 0.09, green: 0.66, blue: 0.34)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text((booking.startDate ?? now) <= now ? "Đang diễn ra" : "Sắp bắt đầu")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(AppTheme.text(green))
                    Text(MeetingPresentation.range(booking))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button {
                    joining = true
                    Task { @MainActor in
                        errorMessage = await OnlineMeetingLauncher.join(session: sessionActions.store, bookingID: booking.id, title: booking.title)
                        joining = false
                    }
                } label: {
                    Label(joining ? "Đang vào…" : "Tham gia ngay", systemImage: "video.fill")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .foregroundStyle(.white)
                        .background(green)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(joining)
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(10)
        .background(green.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
