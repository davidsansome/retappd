import SwiftUI

/// Persistent status banner floating at the bottom of the screen (above the tab bar on root tabs)
/// whenever check-ins are saving in the background, have failed and need a retry, just finished,
/// or offline mode is turned on. Collapses to nothing when empty.
struct CheckinQueueBanner: View {
    let queue: CheckinQueue
    /// Whether to show the persistent offline-mode card at the base of the stack.
    var showOfflineBanner: Bool = false
    /// Called when the user taps "Go online" on the offline-mode card.
    var onTurnOffOffline: () -> Void = {}
    /// Height of any bottom chrome (such as `TaproomTabBar` or a pushed screen's bottom bar)
    /// the banner should sit above.
    var bottomOffset: CGFloat = 0
    /// Reports the visible stack's height (including its vertical padding, excluding `bottomOffset`)
    /// so scrollable content can add matching bottom safe-area padding and never get trapped under
    /// persistent cards.
    var onHeightChange: ((CGFloat) -> Void)? = nil
    @State private var dismissTransition = CheckinDismissTransition.shared
    @State private var confirmDiscardJob: QueuedCheckin?
    @State private var confirmCancelJob: QueuedCheckin?

    private var isVisible: Bool { !queue.jobs.isEmpty || queue.completedToast != nil || showOfflineBanner }

    var body: some View {
        Group {
            if isVisible {
                VStack(spacing: 8) {
                    ForEach(queue.jobs) { job in
                        let isMorphing = dismissTransition.animatingJobID == job.id
                        jobCard(job)
                            .opacity(isMorphing ? 0 : 1)
                            .accessibilityHidden(isMorphing)
                            .animation(nil, value: isMorphing)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                if dismissTransition.animatingJobID == job.id, !frame.isEmpty {
                                    dismissTransition.targetFrame = frame
                                }
                            }
                    }
                    if let toast = queue.completedToast {
                        toastCard(toast)
                    }
                    if showOfflineBanner {
                        TaproomOfflineBanner(onTurnOff: onTurnOffOffline)
                    }
                }
                .padding(.horizontal, Taproom.margin)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange?($0) }
                .padding(.bottom, bottomOffset)
                .frame(maxWidth: .readableContentWidth)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("checkinQueue.banner")
                .transition(
                    dismissTransition.animatingJobID != nil
                        ? .identity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
            }
        }
        .onChange(of: isVisible, initial: true) { _, visible in
            if !visible { onHeightChange?(0) }
        }
        .onChange(of: queue.jobs) { _, jobs in
            if let animatingID = dismissTransition.animatingJobID {
                let stillActive = jobs.first(where: { $0.id == animatingID }).map { !$0.isFailed } ?? false
                if !stillActive {
                    dismissTransition.cancelIfAnimating(jobID: animatingID)
                }
            }
        }
        .animation(
            dismissTransition.animatingJobID != nil
                ? nil
                : .interactiveSpring(response: 0.25, dampingFraction: 0.85),
            value: queue.jobs
        )
        .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.85), value: queue.completedToast)
        .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.85), value: showOfflineBanner)
        .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.85), value: bottomOffset)
        .confirmationDialog(
            "Discard check-in?",
            isPresented: Binding(
                get: { confirmDiscardJob != nil },
                set: { if !$0 { confirmDiscardJob = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmDiscardJob
        ) { job in
            Button("Discard", role: .destructive) {
                queue.discard(job.id)
                confirmDiscardJob = nil
            }
            Button("Cancel", role: .cancel) {
                confirmDiscardJob = nil
            }
        } message: { job in
            Text("Your check-in for \(job.beerName) hasn't been saved yet.")
        }
        .confirmationDialog(
            confirmCancelJob?.checkinAlreadySaved == true ? "Cancel photo upload?" : "Cancel check-in?",
            isPresented: Binding(
                get: { confirmCancelJob != nil },
                set: { if !$0 { confirmCancelJob = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmCancelJob
        ) { job in
            Button(job.checkinAlreadySaved ? "Cancel photo upload" : "Cancel check-in", role: .destructive) {
                queue.cancel(job.id)
                confirmCancelJob = nil
            }
            Button("Keep waiting", role: .cancel) {
                confirmCancelJob = nil
            }
        } message: { job in
            Text(job.checkinAlreadySaved
                 ? "Your check-in for \(job.beerName) is already saved, and only the photo upload will be cancelled."
                 : "If \(job.beerName) already reached Untappd, it won't be deleted automatically.")
        }
    }

    @ViewBuilder
    private func jobCard(_ job: QueuedCheckin) -> some View {
        switch job.phase {
        case .preparing, .submittingCheckin, .uploadingPhoto, .completingPhoto:
            activeRow(job)
        case .failed(_, let message):
            failedCard(job, message: message)
        }
    }

    private func activeRow(_ job: QueuedCheckin) -> some View {
        CheckinQueueActiveRowContent(
            text: job.activeStatusText,
            cancelAccessibilityLabel: job.checkinAlreadySaved
                ? "Cancel photo upload for \(job.beerName)"
                : "Cancel \(job.beerName)"
        ) {
            if job.phase == .preparing {
                queue.cancel(job.id)
            } else {
                confirmCancelJob = job
            }
        }
        .taproomCard(cornerRadius: 14)
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }

    private func failedCard(_ job: QueuedCheckin, message: String) -> some View {
        let title = job.checkinAlreadySaved
            ? "Photo failed for \(job.beerName)"
            : (job.isEdit ? "Couldn't save \(job.beerName)" : "Couldn't check in \(job.beerName)")

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(Taproom.destructive)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Taproom.ink)
                        .lineLimit(2)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(Taproom.muted)
                        .lineLimit(3)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button("Retry") {
                    queue.retry(job.id)
                }
                .buttonStyle(TaproomPrimaryButton(compact: true))
                .accessibilityIdentifier("checkinQueue.retry")

                Button("Discard", role: .destructive) {
                    if job.checkinAlreadySaved {
                        queue.discard(job.id)
                    } else {
                        confirmDiscardJob = job
                    }
                }
                .buttonStyle(TaproomOutlineButton())
                .accessibilityIdentifier("checkinQueue.discard")
            }
        }
        .padding(14)
        .taproomCard(cornerRadius: 14)
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
    }

    private func toastCard(_ toast: CheckinCompletedToast) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.body)
                .foregroundStyle(Taproom.had)
                .accessibilityHidden(true)
            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Taproom.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .taproomCard(cornerRadius: 14)
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
    }
}

/// Shared layout for an in-progress check-in row, used by both `CheckinQueueBanner` and
/// `CheckinDismissTransition`'s morphing preview so the handoff matches pixel-for-pixel.
struct CheckinQueueActiveRowContent: View {
    static let minimumHeight: CGFloat = 56

    let text: String
    var cancelAccessibilityLabel: String? = nil
    var onCancel: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .tint(Taproom.amber)
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Taproom.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let onCancel {
                Button(action: onCancel) {
                    cancelGlyph
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cancelAccessibilityLabel ?? "Cancel")
                .accessibilityIdentifier("checkinQueue.cancel")
                .padding(.trailing, -10)
            } else {
                cancelGlyph
                    .padding(.trailing, -10)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: Self.minimumHeight)
    }

    private var cancelGlyph: some View {
        Image(systemName: "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(Taproom.muted)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}
