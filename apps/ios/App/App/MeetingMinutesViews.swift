import AVFoundation
import Combine
import SwiftUI
import UIKit

// "Biên bản cuộc họp" in the booking details of an online meeting: the state
// of the automatic minutes, or the summary, the recording and the full
// transcript. `MeetingMinutesSection` is the SwiftUI card (iOS 18+ details and
// meeting notifications), `MeetingMinutesCardView` the UIKit one (iOS 16/17
// details). Both use `MeetingMinutesModel`; texts are in App/Shared.

extension SessionStore {
    /// GET me/meeting-bookings/{id}/minutes (same access as the details).
    func meetingMinutes(bookingID: String) async throws -> MeetingMinutes {
        guard let token else { throw NetworkError.unauthorized }
        return try await APIClient.shared.request("me/meeting-bookings/\(bookingID)/minutes", token: token)
    }
}

/// Loads the minutes and plays the recording (AVPlayer). Every subscription
/// is an AnyCancellable, so nothing outlives the model.
@MainActor
final class MeetingMinutesModel: ObservableObject {
    enum Phase {
        case loading
        case loaded(MeetingMinutes)
        case failed
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var isPlaying = false
    @Published private(set) var elapsed: Double = 0
    /// The recording's length: from the file once known, else the server's.
    @Published private(set) var duration: Double?
    @Published private(set) var playbackFailed = false
    @Published private(set) var downloading = false
    /// "Không tải được biên bản." is shown (reset by the alert).
    @Published var downloadFailed = false

    private var player: AVPlayer?
    private var playerSubscriptions: Set<AnyCancellable> = []
    private var ticker: AnyCancellable?
    private var activatedAudioSession = false
    private var loading = false
    private var downloadTask: Task<Void, Never>?

    var minutes: MeetingMinutes? {
        if case .loaded(let minutes) = phase { return minutes }
        return nil
    }

    func load(session: SessionStore, bookingID: String) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if minutes == nil { phase = .loading }
        do {
            let fresh = try await session.meetingMinutes(bookingID: bookingID)
            phase = .loaded(fresh)
            if duration == nil, let seconds = fresh.durationSec, seconds > 0 { duration = Double(seconds) }
        } catch {
            // Leaving the screen cancels the request: not a failure to show.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
            ConnectionDiagnostics.record("Meeting minutes load failed: \(error.localizedDescription)")
            if minutes == nil { phase = .failed }
        }
    }

    func togglePlay() {
        if isPlaying {
            player?.pause()
            isPlaying = false
            ticker = nil
            tick()
            return
        }
        guard let url = minutes?.audioURL else { return }
        if player == nil { prepare(url) }
        // Spoken audio that plays with the silent switch on, like a voice memo.
        let audio = AVAudioSession.sharedInstance()
        if (try? audio.setCategory(.playback, mode: .spokenAudio)) != nil, (try? audio.setActive(true)) != nil {
            activatedAudioSession = true
        }
        if let duration, elapsed >= duration - 0.5 {
            player?.seek(to: .zero)
            elapsed = 0
        }
        playbackFailed = false
        player?.play()
        isPlaying = true
        ticker = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.tick() }
    }

    /// Downloads the Word file, then hands it to `present` (on the main
    /// thread). Ignored while a download runs.
    func downloadDocument(present: @escaping (URL) -> Void) {
        guard !downloading, let url = minutes?.documentURL else { return }
        downloading = true
        downloadFailed = false
        downloadTask = Task { [weak self] in
            do {
                let file = try await MeetingMinutesDocument.download(url)
                guard let self, !Task.isCancelled else {
                    MeetingMinutesDocument.discard(file)
                    return
                }
                self.downloading = false
                present(file)
            } catch {
                guard let self else { return }
                self.downloading = false
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                ConnectionDiagnostics.record("Meeting minutes download failed: \(error.localizedDescription)")
                self.downloadFailed = true
            }
        }
    }

    /// Stops playing and lets the audio of other apps resume; cancels a download.
    func stop() {
        downloadTask?.cancel()
        downloadTask = nil
        downloading = false
        player?.pause()
        player = nil
        playerSubscriptions.removeAll()
        ticker = nil
        isPlaying = false
        elapsed = 0
        if activatedAudioSession {
            activatedAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func prepare(_ url: URL) {
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        self.player = player
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.finished() }
            .store(in: &playerSubscriptions)
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .failed {
                    self.stop()
                    self.playbackFailed = true
                } else if status == .readyToPlay {
                    self.tick()
                }
            }
            .store(in: &playerSubscriptions)
    }

    private func tick() {
        guard let player else { return }
        let current = player.currentTime().seconds
        elapsed = current.isFinite ? max(0, current) : 0
        if let length = player.currentItem?.duration.seconds, length.isFinite, length > 0, duration != length {
            duration = length
        }
    }

    private func finished() {
        tick()
        isPlaying = false
        ticker = nil
    }
}

private extension MeetingMinutesStatus {
    var icon: String {
        switch self {
        case .recording: return "record.circle"
        case .processing: return "hourglass"
        case .failed: return "exclamationmark.triangle.fill"
        case .ready, .empty: return "doc.text"
        }
    }
}

/// The summary as a Word file: downloaded to a folder of its own in the
/// temporary directory, shared with the system share sheet (save to Files,
/// open in Word, send), and deleted when the sheet closes.
@MainActor
enum MeetingMinutesDocument {
    static func download(_ url: URL) async throws -> URL {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let (temporary, response) = try await NetworkSessions.api.download(for: request)
        let files = FileManager.default
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? files.removeItem(at: temporary)
            throw URLError(.badServerResponse)
        }
        // Without Content-Disposition, suggestedFilename is only the link's path.
        let suggested = http.value(forHTTPHeaderField: "Content-Disposition") != nil ? response.suggestedFilename : nil
        let folder = files.temporaryDirectory.appendingPathComponent("meeting-minutes-\(UUID().uuidString)", isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(MeetingMinutesText.fileName(suggested: suggested))
            try files.moveItem(at: temporary, to: file)
            return file
        } catch {
            try? files.removeItem(at: temporary)
            try? files.removeItem(at: folder)
            throw error
        }
    }

    static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// The share sheet; on iPad a popover from `sourceView`, or centred
    /// without an arrow when there is none.
    static func share(_ file: URL, from presenter: UIViewController, sourceView: UIView?) {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, _, _, _ in discard(file) }
        if let popover = sheet.popoverPresentationController {
            if let sourceView {
                popover.sourceView = sourceView
                popover.sourceRect = sourceView.bounds
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
        }
        presenter.present(sheet, animated: true)
    }

    /// The controller to present from: the top of what is on screen.
    static func presenter(for view: UIView?) -> UIViewController? {
        var top = view?.window?.rootViewController ?? OnlineMeetingLauncher.topViewController()
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

// MARK: - SwiftUI

/// The minutes card in the SwiftUI booking and notification details.
struct MeetingMinutesSection: View {
    @Environment(\.sessionActions) private var sessionActions
    let bookingID: String
    let accent: Color
    @StateObject private var model = MeetingMinutesModel()
    @State private var showsTranscript = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(MeetingMinutesText.title, systemImage: "doc.text").font(.subheadline.weight(.bold)).foregroundStyle(accent)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task(id: bookingID) { await model.load(session: sessionActions.store, bookingID: bookingID) }
        .onDisappear { model.stop() }
        .alert(MeetingMinutesText.downloadFailed, isPresented: $model.downloadFailed) {
            Button("Đã hiểu", role: .cancel) {}
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            HStack(spacing: 8) {
                ProgressView()
                Text("Đang tải biên bản…").font(.caption).foregroundStyle(.secondary)
            }
        case .failed:
            Text("Không tải được biên bản.").font(.subheadline).foregroundStyle(.secondary)
            Button("Thử lại") {
                Task { await model.load(session: sessionActions.store, bookingID: bookingID) }
            }
            .font(.subheadline.weight(.semibold))
        case .loaded(let minutes):
            if let message = MeetingMinutesText.message(for: minutes.status) {
                Label(message, systemImage: minutes.status.icon)
                    .font(.subheadline)
                    .foregroundStyle(minutes.status == .failed ? Color.red : Color.secondary)
            } else {
                if let summary = minutes.summaryText {
                    Text(summary).font(.subheadline).textSelection(.enabled)
                    Label(MeetingMinutesText.machineNote, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if minutes.documentURL != nil {
                    downloadButton
                }
                if minutes.audioURL != nil {
                    player(minutes)
                }
                if !minutes.transcript.isEmpty {
                    DisclosureGroup(isExpanded: $showsTranscript) {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(minutes.transcript.enumerated()), id: \.offset) { _, line in
                                Text(MeetingMinutesText.line(line))
                                    .font(.footnote)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.top, 8)
                        .textSelection(.enabled)
                    } label: {
                        Text("\(MeetingMinutesText.transcriptTitle) (\(minutes.transcript.count))")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(accent)
                }
            }
        }
    }

    private var downloadButton: some View {
        Button {
            model.downloadDocument { file in
                guard let presenter = MeetingMinutesDocument.presenter(for: nil) else {
                    MeetingMinutesDocument.discard(file)
                    return
                }
                MeetingMinutesDocument.share(file, from: presenter, sourceView: nil)
            }
        } label: {
            HStack(spacing: 8) {
                if model.downloading {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: "arrow.down.doc.fill")
                }
                Text(MeetingMinutesText.downloadTitle)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.borderedProminent)
        .tint(accent)
        .disabled(model.downloading)
    }

    private func player(_ minutes: MeetingMinutes) -> some View {
        let total = model.duration ?? minutes.durationSec.map(Double.init)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(accent)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.isPlaying ? "Tạm dừng bản ghi âm" : "Nghe bản ghi âm")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bản ghi âm").font(.subheadline.weight(.semibold))
                    Text(MeetingMinutesText.progress(elapsed: model.elapsed, total: total))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if let total, total > 0 {
                ProgressView(value: min(model.elapsed, total), total: total).tint(accent)
            }
            if model.playbackFailed {
                Text("Không phát được bản ghi âm.").font(.caption).foregroundStyle(.red)
            }
        }
    }
}

// MARK: - UIKit (iOS 16/17 booking details)

/// The same card in UIKit. Made once per detail screen and re-added on each
/// render, so playback and the open transcript survive schedule refreshes.
/// The screen calls `stop()` when it goes away.
@MainActor
final class MeetingMinutesCardView: UIView {
    private let session: SessionStore
    private let bookingID: String
    private let accent: UIColor
    private let model = MeetingMinutesModel()
    private var cancellable: AnyCancellable?
    private var started = false
    private var showsTranscript = false

    private let loadingRow = UIStackView()
    private let messageRow = UIStackView()
    private let messageIcon = UIImageView()
    private let messageLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let summaryLabel = UILabel()
    private let machineNote = UIStackView()
    private let downloadButton = UIButton(type: .system)
    private let playerBox = UIStackView()
    private let playButton = UIButton(type: .system)
    private let progressLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let playbackError = UILabel()
    private let transcriptButton = UIButton(type: .system)
    private let transcriptLabel = UILabel()
    private var renderedTranscriptCount = -1

    init(session: SessionStore, bookingID: String, accent: UIColor) {
        self.session = session
        self.bookingID = bookingID
        self.accent = accent
        super.init(frame: .zero)
        build()
        cancellable = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
        update()
    }
    required init?(coder: NSCoder) { nil }

    /// Loads the minutes once (the screen may render this card many times).
    func start() {
        guard !started else { return }
        started = true
        Task { [weak self] in
            guard let self else { return }
            await self.model.load(session: self.session, bookingID: self.bookingID)
        }
    }

    func stop() { model.stop() }

    private func downloadDocument() {
        model.downloadDocument { [weak self] file in
            guard let self, let presenter = MeetingMinutesDocument.presenter(for: self) else {
                MeetingMinutesDocument.discard(file)
                return
            }
            MeetingMinutesDocument.share(file, from: presenter, sourceView: self.downloadButton)
        }
    }

    private func label(_ style: UIFont.TextStyle, weight: UIFont.Weight? = nil, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        let base = UIFont.preferredFont(forTextStyle: style)
        label.font = weight.map { UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: base.pointSize, weight: $0)) } ?? base
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    private func build() {
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous

        let titleIcon = UIImageView(image: UIImage(systemName: "doc.text", withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)))
        titleIcon.tintColor = accent
        titleIcon.setContentHuggingPriority(.required, for: .horizontal)
        let titleLabel = label(.subheadline, weight: .bold, color: accent)
        titleLabel.text = MeetingMinutesText.title
        let title = UIStackView(arrangedSubviews: [titleIcon, titleLabel])
        title.spacing = 6
        title.alignment = .firstBaseline

        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let loadingLabel = label(.caption1, color: .secondaryLabel)
        loadingLabel.text = "Đang tải biên bản…"
        [spinner, loadingLabel, UIView()].forEach(loadingRow.addArrangedSubview)
        loadingRow.spacing = 8

        messageIcon.setContentHuggingPriority(.required, for: .horizontal)
        messageIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
        messageLabel.font = .preferredFont(forTextStyle: .subheadline)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.numberOfLines = 0
        [messageIcon, messageLabel].forEach(messageRow.addArrangedSubview)
        messageRow.spacing = 6
        messageRow.alignment = .firstBaseline

        retryButton.setTitle("Thử lại", for: .normal)
        retryButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        retryButton.contentHorizontalAlignment = .leading
        retryButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Task { await self.model.load(session: self.session, bookingID: self.bookingID) }
        }, for: .touchUpInside)

        summaryLabel.font = .preferredFont(forTextStyle: .subheadline)
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.numberOfLines = 0

        let noteIcon = UIImageView(image: UIImage(systemName: "info.circle", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)))
        noteIcon.tintColor = .secondaryLabel
        noteIcon.setContentHuggingPriority(.required, for: .horizontal)
        let noteLabel = label(.caption1, color: .secondaryLabel)
        noteLabel.text = MeetingMinutesText.machineNote
        [noteIcon, noteLabel].forEach(machineNote.addArrangedSubview)
        machineNote.spacing = 6
        machineNote.alignment = .firstBaseline

        var download = UIButton.Configuration.filled()
        download.baseBackgroundColor = accent
        download.baseForegroundColor = .white
        download.image = UIImage(systemName: "arrow.down.doc.fill")
        download.imagePadding = 8
        download.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        var downloadText = AttributedString(MeetingMinutesText.downloadTitle)
        downloadText.font = UIFont.preferredFont(forTextStyle: .subheadline).withBoldTrait()
        download.attributedTitle = downloadText
        downloadButton.configuration = download
        downloadButton.addAction(UIAction { [weak self] _ in self?.downloadDocument() }, for: .touchUpInside)

        var play = UIButton.Configuration.filled()
        play.baseBackgroundColor = accent
        play.baseForegroundColor = .white
        play.cornerStyle = .capsule
        play.contentInsets = .zero
        playButton.configuration = play
        playButton.addAction(UIAction { [weak self] _ in self?.model.togglePlay() }, for: .touchUpInside)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            playButton.widthAnchor.constraint(equalToConstant: 44),
            playButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        let recordingLabel = label(.subheadline, weight: .semibold)
        recordingLabel.text = "Bản ghi âm"
        progressLabel.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        progressLabel.textColor = .secondaryLabel
        let texts = UIStackView(arrangedSubviews: [recordingLabel, progressLabel])
        texts.axis = .vertical
        texts.spacing = 2
        let playRow = UIStackView(arrangedSubviews: [playButton, texts, UIView()])
        playRow.spacing = 12
        playRow.alignment = .center
        progressBar.progressTintColor = accent
        playbackError.font = .preferredFont(forTextStyle: .caption1)
        playbackError.textColor = .systemRed
        playbackError.text = "Không phát được bản ghi âm."
        [playRow, progressBar, playbackError].forEach(playerBox.addArrangedSubview)
        playerBox.axis = .vertical
        playerBox.spacing = 8

        transcriptButton.contentHorizontalAlignment = .leading
        transcriptButton.tintColor = accent
        transcriptButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.showsTranscript.toggle()
            self.update()
        }, for: .touchUpInside)
        transcriptLabel.font = .preferredFont(forTextStyle: .footnote)
        transcriptLabel.adjustsFontForContentSizeCategory = true
        transcriptLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [title, loadingRow, messageRow, retryButton, summaryLabel, machineNote, downloadButton, playerBox, transcriptButton, transcriptLabel])
        stack.axis = .vertical
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
        ])
    }

    private func update() {
        var loading = false, message: (String, String, UIColor)?, retry = false
        var minutes: MeetingMinutes?
        switch model.phase {
        case .loading: loading = true
        case .failed:
            message = ("Không tải được biên bản.", "exclamationmark.triangle", .secondaryLabel)
            retry = true
        case .loaded(let loaded):
            if let text = MeetingMinutesText.message(for: loaded.status) {
                message = (text, loaded.status.icon, loaded.status == .failed ? .systemRed : .secondaryLabel)
            } else {
                minutes = loaded
            }
        }
        loadingRow.isHidden = !loading
        messageRow.isHidden = message == nil
        if let message {
            messageLabel.text = message.0
            messageLabel.textColor = message.2
            messageIcon.image = UIImage(systemName: message.1)
            messageIcon.tintColor = message.2
        }
        retryButton.isHidden = !retry

        let summary = minutes?.summaryText
        summaryLabel.text = summary
        summaryLabel.isHidden = summary == nil
        machineNote.isHidden = summary == nil

        downloadButton.isHidden = minutes?.documentURL == nil
        downloadButton.isEnabled = !model.downloading
        downloadButton.configuration?.showsActivityIndicator = model.downloading
        if model.downloadFailed {
            model.downloadFailed = false
            let alert = UIAlertController(title: MeetingMinutesText.downloadFailed, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Đã hiểu", style: .cancel))
            MeetingMinutesDocument.presenter(for: self)?.present(alert, animated: true)
        }

        let hasAudio = minutes?.audioURL != nil
        playerBox.isHidden = !hasAudio
        if hasAudio, let minutes {
            playButton.configuration?.image = UIImage(
                systemName: model.isPlaying ? "pause.fill" : "play.fill",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
            )
            playButton.accessibilityLabel = model.isPlaying ? "Tạm dừng bản ghi âm" : "Nghe bản ghi âm"
            let total = model.duration ?? minutes.durationSec.map(Double.init)
            progressLabel.text = MeetingMinutesText.progress(elapsed: model.elapsed, total: total)
            if let total, total > 0 {
                progressBar.isHidden = false
                progressBar.progress = Float(min(model.elapsed, total) / total)
            } else {
                progressBar.isHidden = true
            }
            playbackError.isHidden = !model.playbackFailed
        }

        let transcript = minutes?.transcript ?? []
        transcriptButton.isHidden = transcript.isEmpty
        transcriptLabel.isHidden = transcript.isEmpty || !showsTranscript
        if !transcript.isEmpty {
            var title = AttributedString("\(MeetingMinutesText.transcriptTitle) (\(transcript.count))")
            title.font = UIFont.preferredFont(forTextStyle: .subheadline).withBoldTrait()
            var configuration = UIButton.Configuration.plain()
            configuration.attributedTitle = title
            configuration.image = UIImage(systemName: showsTranscript ? "chevron.down" : "chevron.right",
                                          withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small))
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 6
            configuration.contentInsets = .zero
            transcriptButton.configuration = configuration
            if showsTranscript, renderedTranscriptCount != transcript.count {
                renderedTranscriptCount = transcript.count
                let style = NSMutableParagraphStyle()
                style.paragraphSpacing = 8
                transcriptLabel.attributedText = NSAttributedString(
                    string: transcript.map(MeetingMinutesText.line).joined(separator: "\n"),
                    attributes: [.paragraphStyle: style, .font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.label]
                )
            }
        }
    }
}

private extension UIFont {
    func withBoldTrait() -> UIFont {
        guard let descriptor = fontDescriptor.withSymbolicTraits(.traitBold) else { return self }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
