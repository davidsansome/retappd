import Observation
import SwiftUI
import UIKit

/// Coordinates the shrink-to-toast dismissal animation when a check-in (or edit) is submitted
/// asynchronously. Captures the presented check-in sheet, dismisses it without the default
/// slide-down, and smoothly shrinks & morphs it into the exact `CheckinQueueBanner` card above
/// the tab bar.
@Observable @MainActor
final class CheckinDismissTransition {
    static let shared = CheckinDismissTransition()

    /// The queued job currently being morphed into the banner. While non-nil, `CheckinQueueBanner`
    /// still lays out that card so we can read its exact global frame, but hides it at opacity 0
    /// until the overlay lands.
    private(set) var animatingJobID: UUID?

    /// Measured global frame of the animating job's card inside `CheckinQueueBanner`.
    @ObservationIgnored var targetFrame: CGRect? {
        didSet {
            retargetActiveAnimationIfNeeded()
        }
    }
    /// Latest bottom offset used by `RootTabs` for the banner, as a fallback if the job completes
    /// before its card can report a measured frame.
    @ObservationIgnored var fallbackBottomOffset: CGFloat = 0

    @ObservationIgnored private var activeBackdrop: UIView?
    @ObservationIgnored private var activeWrapper: UIView?
    @ObservationIgnored private var activeToastHost: UIViewController?
    @ObservationIgnored private var activeAnimator: UIViewPropertyAnimator?
    @ObservationIgnored private var animatedTargetFrame: CGRect?
    @ObservationIgnored private var pendingStartWorkItem: DispatchWorkItem?
    @ObservationIgnored private var activeToken = UUID()

    /// Captures the currently presented check-in sheet, dismisses it without animation, and
    /// animates it shrinking down into the bottom check-in toast.
    ///
    /// Returns `true` if the custom transition took over dismissal; `false` if the caller should
    /// fall back to a normal `dismiss()` (e.g., when Reduce Motion is on or no window is found).
    @discardableResult
    func dismissSheetToToast(
        jobID: UUID,
        statusText: String,
        colorScheme: ColorScheme,
        dismissWithoutAnimation: () -> Void
    ) -> Bool {
        guard !UIAccessibility.isReduceMotionEnabled else { return false }
        guard let window = TaproomKeyboard.activeKeyWindow,
              let presentedVC = Self.topmostPresentedViewController(in: window),
              // Only morph when the check-in sheet is presented directly over the root tabs;
              // a nested sheet would shrink toward a banner hidden behind the outer modal.
              presentedVC.presentingViewController === window.rootViewController,
              let presentedView = presentedVC.view else {
            return false
        }

        let sourceFrame = presentedView.convert(presentedView.bounds, to: window)
        guard !sourceFrame.isEmpty else { return false }

        // Clean up any in-flight transition only after all guards pass so a rejected second call
        // can never leave a prior job hidden at opacity 0.
        cleanupActiveOverlay()

        let snapshotView: UIView
        if let snap = presentedView.snapshotView(afterScreenUpdates: false) {
            snapshotView = snap
        } else {
            let renderer = UIGraphicsImageRenderer(bounds: presentedView.bounds)
            let image = renderer.image { _ in
                presentedView.drawHierarchy(in: presentedView.bounds, afterScreenUpdates: false)
            }
            let imageView = UIImageView(image: image)
            imageView.contentMode = .scaleToFill
            snapshotView = imageView
        }

        let uiStyle: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let traitCollection = UITraitCollection(userInterfaceStyle: uiStyle)
        let cardColor = UIColor(Taproom.card).resolvedColor(with: traitCollection)
        let borderColor = UIColor(Taproom.border).resolvedColor(with: traitCollection)

        // Is this a full-screen iPhone cover or a centered iPad modal sheet?
        let isFullScreen = abs(sourceFrame.width - window.bounds.width) < 2
            && abs(sourceFrame.height - window.bounds.height) < 2
        let initialCornerRadius: CGFloat = isFullScreen ? 38 : 16

        // Subtle dimming backdrop behind the shrinking card so it lifts off the underlying page.
        let backdrop = UIView(frame: window.bounds)
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(colorScheme == .dark ? 0.28 : 0.14)
        backdrop.isUserInteractionEnabled = false

        // Outer wrapper carries the shadow (since `cardContainer` clips to bounds).
        let shadowWrapper = UIView(frame: sourceFrame)
        shadowWrapper.backgroundColor = .clear
        shadowWrapper.isUserInteractionEnabled = false
        shadowWrapper.layer.shadowColor = UIColor.black.cgColor
        shadowWrapper.layer.shadowOffset = CGSize(width: 0, height: 4)
        shadowWrapper.layer.shadowRadius = 12
        shadowWrapper.layer.shadowOpacity = 0

        let cardContainer = UIView(frame: shadowWrapper.bounds)
        cardContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cardContainer.backgroundColor = cardColor
        cardContainer.clipsToBounds = true
        cardContainer.layer.cornerCurve = .continuous
        cardContainer.layer.cornerRadius = initialCornerRadius
        cardContainer.layer.borderColor = borderColor.cgColor
        cardContainer.layer.borderWidth = 0
        shadowWrapper.addSubview(cardContainer)

        // Place the CheckInSheet snapshot inside `cardContainer`. It stays centered and scales
        // proportionally rather than squashing vertically while `cardContainer` collapses.
        snapshotView.frame = CGRect(origin: .zero, size: sourceFrame.size)
        snapshotView.center = CGPoint(x: cardContainer.bounds.midX, y: cardContainer.bounds.midY)
        snapshotView.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        cardContainer.addSubview(snapshotView)

        // Render the exact shared active row inside the morphing container so it cross-fades in
        // seamlessly as the sheet shrinks into the toast slot. Disable safe-area insets and use
        // `.environment(\.colorScheme, ...)` (not `.preferredColorScheme`) so the detached host
        // never shifts downward or overrides the window's appearance.
        let toastHost = UIHostingController(
            rootView: LiveCheckinToastRow(jobID: jobID, fallbackText: statusText)
                .environment(\.colorScheme, colorScheme)
        )
        toastHost.overrideUserInterfaceStyle = uiStyle
        toastHost.safeAreaRegions = []
        toastHost.view.backgroundColor = .clear
        toastHost.view.isUserInteractionEnabled = false
        toastHost.view.alpha = 0
        toastHost.view.translatesAutoresizingMaskIntoConstraints = false
        cardContainer.addSubview(toastHost.view)

        window.addSubview(backdrop)
        window.addSubview(shadowWrapper)
        window.endEditing(true)

        let token = UUID()
        activeToken = token
        animatingJobID = jobID
        targetFrame = nil
        activeBackdrop = backdrop
        activeWrapper = shadowWrapper
        activeToastHost = toastHost

        // Dismiss the presented CheckInSheet without animation; the snapshot overlay already
        // covers the exact same pixels, so there is zero flicker.
        dismissWithoutAnimation()

        // Wait briefly (two runloop turns / ~32ms) so SwiftUI can:
        // 1. Fire `onDismiss` (e.g. popping `BeerView` back to Discover/Venue),
        // 2. Lay out `CheckinQueueBanner` at its exact final position above the tab bar,
        // 3. Report `targetFrame` via `onGeometryChange`.
        let startWork = DispatchWorkItem { [weak self] in
            guard let self, self.activeToken == token else { return }
            self.beginShrinkAnimation(
                token: token,
                window: window,
                backdrop: backdrop,
                shadowWrapper: shadowWrapper,
                cardContainer: cardContainer,
                snapshotView: snapshotView,
                toastHost: toastHost,
                sourceFrame: sourceFrame
            )
        }
        pendingStartWorkItem = startWork
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(32), execute: startWork)
        return true
    }

    /// Cancels the in-flight morph early if its job completed, failed, or was cancelled before
    /// the animation finished, so the live banner can show the updated state immediately.
    func cancelIfAnimating(jobID: UUID) {
        guard animatingJobID == jobID else { return }
        cleanupActiveOverlay()
    }

    private func beginShrinkAnimation(
        token: UUID,
        window: UIWindow,
        backdrop: UIView,
        shadowWrapper: UIView,
        cardContainer: UIView,
        snapshotView: UIView,
        toastHost: UIHostingController<some View>,
        sourceFrame: CGRect
    ) {
        let finalFrame = resolvedTargetFrame(in: window)
        animatedTargetFrame = finalFrame

        // Pin the toast preview dead-center inside `cardContainer` at its exact final size so it
        // never shifts, clips, or reflows while `cardContainer` shrinks around it.
        NSLayoutConstraint.activate([
            toastHost.view.centerXAnchor.constraint(equalTo: cardContainer.centerXAnchor),
            toastHost.view.centerYAnchor.constraint(equalTo: cardContainer.centerYAnchor),
            toastHost.view.widthAnchor.constraint(equalToConstant: finalFrame.width),
            toastHost.view.heightAnchor.constraint(equalToConstant: finalFrame.height),
        ])
        cardContainer.layoutIfNeeded()

        // Scale the sheet snapshot down noticeably so the whole page feels like it is shrinking
        // into the toast, without distorting its aspect ratio.
        let proportionalScale = max(0.72, min(0.80, finalFrame.width / max(sourceFrame.width, 1)))

        let timing = UISpringTimingParameters(
            mass: 1.0,
            stiffness: 220,
            damping: 26,
            initialVelocity: .zero
        )
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: timing)
        activeAnimator = animator

        // Smoothly animate CALayer properties that UIView animation blocks don't interpolate,
        // matching the live banner's 1pt border and 0.10 shadow opacity.
        let shadowAnim = CABasicAnimation(keyPath: "shadowOpacity")
        shadowAnim.fromValue = 0.0
        shadowAnim.toValue = 0.10
        shadowAnim.duration = 0.28
        shadowAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shadowWrapper.layer.shadowOpacity = 0.10
        shadowWrapper.layer.add(shadowAnim, forKey: "shadowOpacity")

        let borderAnim = CABasicAnimation(keyPath: "borderWidth")
        borderAnim.fromValue = 0.0
        borderAnim.toValue = 1.0
        borderAnim.duration = 0.24
        borderAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        cardContainer.layer.borderWidth = 1
        cardContainer.layer.add(borderAnim, forKey: "borderWidth")

        animator.addAnimations {
            shadowWrapper.frame = finalFrame
            cardContainer.layer.cornerRadius = 14
            snapshotView.transform = CGAffineTransform(scaleX: proportionalScale, y: proportionalScale)
            cardContainer.layoutIfNeeded()
        }

        // Smooth overlapping cross-fade: the sheet dissolves out while the live-matched toast
        // row materializes inside the shrinking card well before it settles.
        UIView.animate(withDuration: 0.26, delay: 0.0, options: [.curveEaseOut, .allowUserInteraction]) {
            backdrop.alpha = 0
        }
        UIView.animate(withDuration: 0.24, delay: 0.02, options: [.curveEaseInOut, .allowUserInteraction]) {
            snapshotView.alpha = 0
        }
        UIView.animate(withDuration: 0.18, delay: 0.08, options: [.curveEaseOut, .allowUserInteraction]) {
            toastHost.view.alpha = 1
        }

        animator.addCompletion { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeToken == token else { return }
                self.cleanupActiveOverlay()
            }
        }
        animator.startAnimation()
    }

    private func resolvedTargetFrame(in window: UIWindow) -> CGRect {
        if let measured = targetFrame, !measured.isEmpty {
            return measured
        }
        let maxWidth: CGFloat = .readableContentWidth
        let availableWidth = max(0, window.bounds.width - Taproom.margin * 2)
        let width = min(availableWidth, maxWidth)
        let height = CheckinQueueActiveRowContent.minimumHeight
        let x = (window.bounds.width - width) / 2
        let y = window.bounds.height - window.safeAreaInsets.bottom - fallbackBottomOffset - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func retargetActiveAnimationIfNeeded() {
        guard let newFrame = targetFrame, !newFrame.isEmpty,
              let currentTarget = animatedTargetFrame,
              let wrapper = activeWrapper,
              let animator = activeAnimator,
              animator.isRunning else { return }
        let moved = abs(newFrame.minX - currentTarget.minX) > 1
            || abs(newFrame.minY - currentTarget.minY) > 1
            || abs(newFrame.width - currentTarget.width) > 1
            || abs(newFrame.height - currentTarget.height) > 1
        guard moved else { return }
        animatedTargetFrame = newFrame
        animator.addAnimations {
            wrapper.frame = newFrame
            wrapper.layoutIfNeeded()
        }
    }

    private func cleanupActiveOverlay() {
        animatingJobID = nil
        targetFrame = nil
        pendingStartWorkItem?.cancel()
        pendingStartWorkItem = nil
        activeAnimator?.stopAnimation(true)
        activeAnimator = nil
        animatedTargetFrame = nil
        activeBackdrop?.removeFromSuperview()
        activeBackdrop = nil
        activeWrapper?.removeFromSuperview()
        activeWrapper = nil
        activeToastHost = nil
    }

    private static func topmostPresentedViewController(in window: UIWindow) -> UIViewController? {
        var vc = window.rootViewController
        while let presented = vc?.presentedViewController, !presented.isBeingDismissed {
            vc = presented
        }
        return vc === window.rootViewController ? nil : vc
    }
}

/// Observes `CheckinQueue.shared` inside the morphing overlay so phase changes (e.g. moving from
/// submitting to uploading a photo) stay in sync with the live banner card underneath.
private struct LiveCheckinToastRow: View {
    let jobID: UUID
    let fallbackText: String
    @State private var queue = CheckinQueue.shared

    var body: some View {
        let text = queue.jobs.first(where: { $0.id == jobID })?.activeStatusText ?? fallbackText
        CheckinQueueActiveRowContent(text: text)
    }
}
