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
import UniformTypeIdentifiers

/// The moments still ahead, sorted: what TimelineView(.explicit(_:)) should
/// wait for here (the room list passes only future times too).
func upcomingDates(_ dates: [Date?]) -> [Date] {
    let now = Date()
    return dates.compactMap { $0 }.filter { $0 > now }.sorted()
}

struct MeetingBookingDetailSheet: View {
    // Only calls session methods: must not redraw on every session change.
    @Environment(\.sessionActions) private var sessionActions
    private var session: SessionStore { sessionActions.store }
    @EnvironmentObject private var meetingStore: MeetingStore
    @Environment(\.dismiss) private var dismiss
    let booking: MeetingBooking
    let room: MeetingRoom
    @State private var details: MeetingBookingDetails?
    @State private var isCancelling = false
    @State private var showCancelConfirmation = false
    @State private var cancelError: String?

    // Role color is shared with Android: organiser green, invitee/limited blue.
    private var isLimitedViewer: Bool { details?.isLimitedViewer == true }
    private var accent: Color { booking.isOwner == true ? Color(red: 0.13, green: 0.71, blue: 0.45) : .blue }
    // Texts are shared with the iOS 17 UIKit detail (`MeetingDetailRules`).
    private var roleTitle: String {
        MeetingDetailRules.roleTitle(isOwner: booking.isOwner == true, isLimitedViewer: isLimitedViewer)
    }
    private var roleIcon: String {
        MeetingDetailRules.roleIcon(isOwner: booking.isOwner == true, isLimitedViewer: isLimitedViewer)
    }

    // Read the live schedule copy first so an end/extension redraws this sheet
    // immediately after the mutation endpoint responds.
    private var currentBooking: MeetingBooking {
        meetingStore.bookings.first(where: { $0.id == booking.id }) ?? booking
    }
    private var startDate: Date? { currentBooking.startDate }
    private var endDate: Date? { currentBooking.endDate }

    private var dateTitle: String { MeetingDetailRules.dateTitle(start: startDate) }
    private var durationTitle: String { MeetingDetailRules.durationTitle(start: startDate, end: endDate) }
    private var displayedRoom: MeetingRoom { details?.room ?? room }
    /// The organiser of a confirmed booking can cancel it before it starts
    /// and control it (end, extend) once it has started.
    private var isOrganizerOfLiveBooking: Bool {
        booking.isOwner == true && currentBooking.status == "confirmed"
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 15) {
                        HStack(alignment: .top) {
                            Image(systemName: "calendar.badge.clock")
                                .font(.title2.bold()).foregroundStyle(.white)
                                .frame(width: 54, height: 54).background(accent.gradient)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            Spacer()
                            Label(currentBooking.status == "confirmed" ? "Đã xác nhận" : currentBooking.status, systemImage: "checkmark.seal.fill")
                                .font(.caption.weight(.bold)).foregroundStyle(accent)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(accent.opacity(0.12)).clipShape(Capsule())
                        }
                        Text(currentBooking.title.isEmpty ? "Cuộc họp" : currentBooking.title)
                            .font(.title.bold())
                        Label(roleTitle, systemImage: roleIcon)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                    }
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [accent.opacity(0.18), Color(uiColor: .secondarySystemBackground)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))

                    detailCard(title: "Thời gian", icon: "clock.fill") {
                        if displayedRoom.online {
                            // No planned end online: the start, and the real
                            // end once the organiser has ended it.
                            Text(startDate.map(OnlineMeetingTime.startTitle) ?? MeetingPresentation.time(currentBooking.startsAt))
                                .font(.title3.weight(.bold).monospacedDigit())
                            if let ended = OnlineMeetingTime.endedTitle(endedAt: currentBooking.endedAt ?? details?.endedAt) {
                                Text(ended).font(.subheadline.weight(.semibold).monospacedDigit())
                            }
                        } else {
                            Text(MeetingPresentation.range(currentBooking)).font(.title3.weight(.bold).monospacedDigit())
                        }
                        Text(dateTitle).font(.subheadline).foregroundStyle(.secondary)
                        if !isLimitedViewer {
                            HStack(spacing: 8) {
                                if !displayedRoom.online {
                                    detailPill(durationTitle, icon: "timer")
                                }
                                detailPill("\(currentBooking.attendeeCount) người", icon: "person.2.fill")
                            }
                        }
                    }
                    if !isLimitedViewer {
                        detailCard(title: "Địa điểm", icon: "building.2.fill") {
                            Text(displayedRoom.name).font(.headline)
                            if !displayedRoom.location.isEmpty { Label(displayedRoom.location, systemImage: "mappin.and.ellipse").font(.subheadline).foregroundStyle(.secondary) }
                            Text("Sức chứa phòng: \(displayedRoom.capacity) người").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                        if !displayedRoom.equipment.isEmpty {
                            detailCard(title: "Thiết bị sẵn có", icon: "display.2") {
                                Text(displayedRoom.equipment.joined(separator: "  ·  ")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let details {
                        if isLimitedViewer {
                            detailCard(title: "Thông tin cuộc họp", icon: "lock.shield.fill") {
                                Label("Loại cuộc họp: \(details.title)", systemImage: "tag.fill")
                                    .font(.headline)
                                Label("Người tổ chức: \(details.employee.fullName)", systemImage: "person.crop.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                            }
                        } else {
                            detailCard(title: "Người tổ chức", icon: "person.crop.circle.fill") {
                                Text(details.employee.fullName).font(.headline)
                                Text([details.employee.employeeCode, details.employee.department, details.employee.jobTitle]
                                    .compactMap { $0?.isEmpty == false ? $0 : nil }
                                    .joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            detailCard(title: "Người tham gia (\(details.participants.count))", icon: "person.2.fill") {
                                if details.participants.isEmpty {
                                    Text("Chưa có người được mời thêm.").font(.subheadline).foregroundStyle(.secondary)
                                } else {
                                    ForEach(details.participants) { participant in
                                        Text(participant.employee.fullName)
                                            .font(.subheadline.weight(.medium))
                                    }
                                }
                            }
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Đang tải thông tin người tham gia…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if isOrganizerOfLiveBooking, let startDate {
                        // "Hủy lịch" gives way to the meeting controls at the
                        // start time, also while this sheet stays open.
                        // SwiftUI can pre-render a future TimelineView deadline. Use
                        // the actual current instant to determine booking state.
                        TimelineView(.explicit(upcomingDates([startDate, endDate]))) { _ in
                            if MeetingBookingTime.phase(start: startDate, end: endDate, now: Date()) != .upcoming {
                                MeetingControlCard(
                                    bookingID: currentBooking.id,
                                    roomId: currentBooking.roomId,
                                    roomName: displayedRoom.name,
                                    endDate: endDate,
                                    isOnline: displayedRoom.online,
                                    endedAt: currentBooking.endedAt ?? details?.endedAt
                                )
                            } else {
                                Button(role: .destructive) {
                                    showCancelConfirmation = true
                                } label: {
                                    Label(isCancelling ? "Đang hủy lịch…" : "Hủy lịch", systemImage: "calendar.badge.minus")
                                        .font(.headline)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 14)
                                }
                                .disabled(isCancelling)
                                .buttonStyle(.bordered)
                                .tint(.red)
                            }
                        }
                    }
                    if displayedRoom.online, currentBooking.status != "cancelled", let startDate {
                        JoinOnlineMeetingButton(
                            bookingID: currentBooking.id,
                            title: currentBooking.title.isEmpty ? displayedRoom.name : currentBooking.title,
                            startDate: startDate,
                            endedAt: currentBooking.endedAt ?? details?.endedAt
                        )
                    }
                    if let details, displayedRoom.online, !isLimitedViewer {
                        // AnyView keeps this sheet's view type shallow.
                        AnyView(inviteShareCard(details))
                    }
                    if let details, displayedRoom.online, !isLimitedViewer, let entries = details.attendance,
                       !MeetingAttendanceText.rows(entries).isEmpty {
                        AnyView(MeetingAttendanceSection(entries: entries, accent: accent))
                    }
                    if let details, MeetingMinutesText.showsSection(isOnlineRoom: displayedRoom.online, minutesStatus: details.minutesStatus) {
                        MeetingMinutesSection(bookingID: details.id, accent: accent)
                    }
                    Text("Thông tin được đồng bộ theo thời gian thực.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Chi tiết cuộc họp")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Đóng") { dismiss() } }
            .task(id: booking.id) {
                if let cached = session.cachedMeetingBookingDetails(id: booking.id) {
                    details = cached
                }
                if let loaded = await session.meetingBookingDetails(id: booking.id) {
                    details = loaded
                }
            }
            .alert("Hủy lịch họp?", isPresented: $showCancelConfirmation) {
                Button("Không", role: .cancel) {}
                Button("Hủy lịch", role: .destructive) {
                    Task {
                        isCancelling = true
                        let error = await session.cancelMeeting(id: booking.id, scheduledAt: booking.startsAt)
                        isCancelling = false
                        if let error { cancelError = error } else { dismiss() }
                    }
                }
            } message: {
                Text("Những người được mời sẽ nhận được thông báo lịch họp đã hủy.")
            }
            .alert("Chưa thể hủy lịch", isPresented: Binding(
                get: { cancelError != nil },
                set: { if !$0 { cancelError = nil } }
            )) {
                Button("Đã hiểu", role: .cancel) {}
            } message: {
                Text(cancelError ?? "")
            }
        }
    }

    /// "Mời thêm người" (the organiser and invited people, until it ends) and
    /// "Chia sẻ link" for an online meeting; hidden when the server does not
    /// send `canInvite` / `shareUrl` (older servers).
    @ViewBuilder
    private func inviteShareCard(_ details: MeetingBookingDetails) -> some View {
        let endedAt = currentBooking.endedAt ?? details.endedAt
        let status = currentBooking.status
        let canInvite = MeetingInviteRules.showsInvite(online: true, canInvite: details.canInvite, status: status, endedAt: endedAt)
        let shareURL = MeetingInviteRules.showsShare(online: true, shareUrl: details.shareUrl, status: status, endedAt: endedAt)
            ? MeetingInviteRules.shareURL(details.shareUrl) : nil
        if canInvite || shareURL != nil {
            detailCard(title: "Mời và chia sẻ", icon: "person.badge.plus") {
                if canInvite {
                    Button {
                        guard let presenter = OnlineMeetingLauncher.topViewController() else { return }
                        MeetingInviteUI.presentPicker(
                            session: session, bookingID: details.id, excluded: MeetingInviteUI.excludedIDs(details),
                            from: presenter, dark: false,
                            onInvited: { reloadDetails() }
                        )
                    } label: {
                        Label("Mời thêm người", systemImage: "person.badge.plus")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                }
                if let shareURL {
                    Button {
                        guard let presenter = OnlineMeetingLauncher.topViewController() else { return }
                        MeetingInviteUI.share(url: shareURL, from: presenter)
                    } label: {
                        Label("Chia sẻ link", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(accent)
                }
                // Guest links need the newer server (it also sends `attendance`).
                if canInvite, details.attendance != nil {
                    MeetingGuestInviteButton(accent: accent) { source in
                        guard let presenter = OnlineMeetingLauncher.topViewController() else { return }
                        MeetingInviteUI.inviteGuest(session: session, bookingID: details.id, from: presenter, source: source, dark: false)
                    }
                }
                if shareURL != nil {
                    Text(MeetingInviteRules.shareHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// After "Mời thêm người": the participants with the new people.
    private func reloadDetails() {
        Task { @MainActor in
            if let loaded = await session.meetingBookingDetails(id: booking.id) {
                details = loaded
            }
        }
    }

    private func detailCard<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(title, systemImage: icon).font(.subheadline.weight(.bold)).foregroundStyle(accent)
            content()
        }
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(Color(uiColor: .secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func detailPill(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(accent)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(accent.opacity(0.12)).clipShape(Capsule())
    }
}

/// The organiser's controls for a meeting in progress: extend it in 5-minute
/// steps up to `MeetingExtension`'s limit, or end it now. Shared by the
/// booking detail and the meeting notification (the iOS 17 UIKit detail uses
/// the same `MeetingExtension` rules). Turns into "đã kết thúc" by itself at
/// the end time.
struct MeetingControlCard: View {
    // Only calls session methods: must not redraw on every session change.
    @Environment(\.sessionActions) private var sessionActions
    @EnvironmentObject private var meetingStore: MeetingStore
    let bookingID: String
    let roomId: String
    let roomName: String
    let endDate: Date?
    /// Online meetings run until ended: no automatic end, no extension.
    var isOnline = false
    var endedAt: String?
    @State private var extensionMinutes = MeetingExtension.step
    @State private var submittingAction: String?
    @State private var confirmingEnd = false
    @State private var actionError: String?

    private var isSubmitting: Bool { submittingAction != nil }
    private var nextBooking: MeetingBooking? {
        guard let endDate else { return nil }
        return meetingStore.nextBooking(after: endDate, inRoom: roomId, excluding: bookingID)
    }
    private var maximumExtensionMinutes: Int {
        guard let endDate else { return 0 }
        return MeetingExtension.maximumMinutes(end: endDate, nextStart: nextBooking?.startDate)
    }
    private var extensionBlockMessage: String {
        MeetingDetailRules.extensionBlockMessage(
            roomName: roomName,
            next: nextBooking.map { (title: $0.title, startText: MeetingPresentation.time($0.startsAt)) }
        )
    }

    var body: some View {
        // Redraw exactly when the meeting ends, not every minute. AnyView
        // keeps the type shallow: on iOS 17 this card sits in the SwiftUI
        // notification detail, and iOS 17 SwiftUI aborted building deep
        // meeting view types (see LegacyMeetingRoomsUIKitView).
        TimelineView(.explicit(upcomingDates([endDate]))) { _ in
            // The context date may be a future refresh deadline, not "now".
            AnyView(card(ended: isOnline ? endedAt != nil : MeetingBookingTime.hasEnded(end: endDate, now: Date())))
        }
    }

    private func card(ended: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                ended ? "Cuộc họp đã kết thúc" : "Điều khiển cuộc họp",
                systemImage: ended ? "checkmark.circle.fill" : "slider.horizontal.3"
            )
            .font(.headline.weight(.bold))
            .foregroundStyle(AppTheme.text(.green))

            if ended {
                Text(isOnline ? "Cuộc họp đã kết thúc." : "Cuộc họp đã kết thúc. Bạn không thể gia hạn hoặc kết thúc lại.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                if let actionError {
                    Text(actionError)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if isOnline {
                    // Nothing to extend: the meeting runs until "Kết thúc cuộc họp".
                    EmptyView()
                } else if maximumExtensionMinutes >= MeetingExtension.step {
                    Stepper(
                        value: $extensionMinutes,
                        in: MeetingExtension.step...maximumExtensionMinutes,
                        step: MeetingExtension.step
                    ) {
                        Text("Gia hạn thêm \(min(extensionMinutes, maximumExtensionMinutes)) phút")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(AppTheme.text(.green))
                    }
                    .disabled(isSubmitting)
                    .onValueChange(of: extensionMinutes) { _, _ in actionError = nil }

                    Button {
                        Task { await submit("extend") }
                    } label: {
                        HStack(spacing: 8) {
                            if submittingAction == "extend" {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "checkmark")
                            }
                            Text(submittingAction == "extend" ? "Đang gia hạn…" : "Xác nhận gia hạn")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(isSubmitting)
                } else {
                    // Kept visible, disabled, so the organiser sees why.
                    Button {} label: {
                        Label("Gia hạn không khả dụng", systemImage: "clock.badge.exclamationmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(true)

                    Text(extensionBlockMessage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                }

                Button(role: .destructive) {
                    // Irreversible: ask first.
                    confirmingEnd = true
                } label: {
                    HStack(spacing: 8) {
                        if submittingAction == "end" {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "stop.fill")
                        }
                        Text(submittingAction == "end" ? "Đang kết thúc…" : "Kết thúc cuộc họp")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
                .confirmationDialog("Kết thúc cuộc họp?", isPresented: $confirmingEnd, titleVisibility: .visible) {
                    Button("Kết thúc", role: .destructive) { Task { await submit("end") } }
                    Button("Tiếp tục họp", role: .cancel) {}
                } message: {
                    Text("Phòng sẽ được giải phóng ngay để người khác có thể đặt. Không thể hoàn tác.")
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @MainActor
    private func submit(_ action: String) async {
        guard !isSubmitting else { return }
        submittingAction = action
        actionError = nil
        // A booking added meanwhile can lower the limit below the chosen value.
        let minutes = MeetingDetailRules.extensionToSend(chosen: extensionMinutes, maximum: maximumExtensionMinutes)
        actionError = await sessionActions.store.performMeetingControl(
            bookingID: bookingID,
            action: action,
            extensionMinutes: minutes
        )
        if actionError == nil {
            extensionMinutes = MeetingExtension.step
        }
        submittingAction = nil
    }
}

struct MyMeetingsSheet: View {
    // Only calls session methods: must not redraw on every session change.
    @Environment(\.sessionActions) private var sessionActions
    private var session: SessionStore { sessionActions.store }
    @EnvironmentObject private var meetingStore: MeetingStore
    @Environment(\.dismiss) private var dismiss
    let day: Date
    @State private var showsUpcoming = true
    @State private var selectedMeeting: MeetingBooking?

    private var myBookings: [MeetingBooking] {
        meetingStore.bookings.filter { $0.isMine ?? false }
    }

    private var onlineRoomIDs: Set<String> {
        Set(meetingStore.rooms.filter(\.online).map(\.id))
    }

    /// The meetings of the chosen tab at `now` (bookings are already sorted).
    private func meetings(at now: Date) -> [MeetingBooking] {
        let online = onlineRoomIDs
        return myBookings.filter { meeting in
            // Same boundary as the iOS 17 UIKit list: a room until its end,
            // an online meeting until ended or 12 hours (`OnlineMeetingTime`).
            let upcoming = OnlineMeetingTime.isUpcoming(
                start: meeting.startDate, end: meeting.endDate,
                online: online.contains(meeting.roomId), endedAt: meeting.endedAt, now: now
            )
            return showsUpcoming ? upcoming : !upcoming
        }
    }

    /// When a meeting moves from "Sắp tới" to "Đã qua" by itself.
    private var groupChangeDates: [Date?] {
        let online = onlineRoomIDs
        return myBookings.map {
            OnlineMeetingTime.groupChangeDate(start: $0.startDate, end: $0.endDate, online: online.contains($0.roomId), endedAt: $0.endedAt)
        }
    }

    private var dateLabel: String {
        return VietnamTime.weekdayLongDayMonth.string(from: day).capitalized
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    // A meeting moves from "Sắp tới" to "Đã qua" when it
                    // ends: redraw exactly then.
                    TimelineView(.explicit(upcomingDates(groupChangeDates))) { _ in
                        // Scheduled deadlines only trigger rendering; the
                        // current instant determines upcoming versus past.
                        let shown = meetings(at: Date())
                        VStack(alignment: .leading, spacing: 18) {
                            header(count: shown.count)
                            scheduleFilter

                            if shown.isEmpty {
                                emptyState
                            } else {
                                LazyVStack(spacing: 12) {
                                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, meeting in
                                        Button { selectedMeeting = meeting } label: {
                                            let meetingRoom = meetingStore.rooms.first(where: { $0.id == meeting.roomId })
                                            MeetingSummaryCard(
                                                meeting: meeting,
                                                roomName: meetingRoom?.name ?? "Phòng họp",
                                                color: showsUpcoming ? Self.cardColors[index % Self.cardColors.count] : .gray,
                                                online: meetingRoom?.online == true
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Xem chi tiết cuộc họp \(meeting.title)")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 34)
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 24)
                        .onEnded { value in
                            guard abs(value.translation.width) > abs(value.translation.height), abs(value.translation.width) > 48 else { return }
                            withAnimation(.snappy) { showsUpcoming = value.translation.width > 0 }
                        }
                )
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        if #available(iOS 26.0, *) {
                            // iOS 26 draws every toolbar button as one round
                            // Liquid Glass control; a circle of our own showed
                            // up as a second layer inside it.
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.bold))
                        } else {
                            // Earlier toolbars have no button background.
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color(uiColor: .label))
                                .frame(width: 34, height: 34)
                                .background(Color(uiColor: .secondarySystemBackground))
                                .clipShape(Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .accessibilityLabel("Đóng lịch của tôi")
                }
            }
            .task { await session.refreshMeetingSchedule(date: day) }
            #if DEBUG
            .onAppear {
                // Screenshots (MeetingRoomsPreview, kind mine-past).
                if MeetingRoomsPreview.startsWithPast { showsUpcoming = false }
            }
            #endif
            .sheet(item: $selectedMeeting) { meeting in
                if let room = meetingStore.rooms.first(where: { $0.id == meeting.roomId }) {
                    MeetingBookingDetailSheet(booking: meeting, room: room)
                } else {
                    UnavailableContent("Không tìm thấy thông tin phòng", systemImage: "building.2.crop.circle")
                }
            }
        }
    }

    private func header(count: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Lịch của tôi")
                        .font(.title.bold())
                    Text(dateLabel)
                        .font(.subheadline)
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
                Spacer(minLength: 12)
                VStack(spacing: 1) {
                    Text("\(count)")
                        .font(.title3.weight(.bold).monospacedDigit())
                    Text(showsUpcoming ? "sắp tới" : "đã qua")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(Color.red)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }

        }
    }

    private var scheduleFilter: some View {
        Picker("Trạng thái lịch", selection: $showsUpcoming) {
            Text("Sắp tới").tag(true)
            Text("Đã qua").tag(false)
        }
        .pickerStyle(.segmented)
        .padding(4)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var emptyState: some View {
        UnavailableContent {
            Label(showsUpcoming ? "Chưa có lịch sắp tới" : "Chưa có lịch đã qua", systemImage: "calendar.badge.exclamationmark")
        }
        .frame(maxWidth: .infinity, minHeight: 250)
        .padding(20)
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private static let cardColors: [Color] = [.red, .blue, .green, .orange, .purple, .teal]
}

struct MeetingSummaryCard: View {
    let meeting: MeetingBooking
    let roomName: String
    let color: Color
    /// Online room: only the start (no planned end).
    var online = false

    var body: some View {
        HStack(spacing: 13) {
            VStack(spacing: 3) {
                Text(MeetingPresentation.time(meeting.startsAt))
                    .font(.headline.weight(.bold).monospacedDigit())
                if !online {
                    Text(MeetingPresentation.time(meeting.endsAt))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
            }
            .frame(width: 54)

            Rectangle()
                .fill(color)
                .frame(width: 4)
                .clipShape(Capsule())

            VStack(alignment: .leading, spacing: 5) {
                Text(meeting.title.isEmpty ? "Cuộc họp" : meeting.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color(uiColor: .label))
                    .lineLimit(2)
                Label(roomName, systemImage: "building.2.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .lineLimit(1)
                Text(meeting.isOwner == true ? "Bạn tạo lịch" : "Bạn được mời")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(color.opacity(0.12))
                    .clipShape(Capsule())
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
        }
        .padding(14)
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .stroke(color.opacity(0.14), lineWidth: 1)
        }
        .shadow(color: color.opacity(0.08), radius: 8, y: 3)
    }
}
