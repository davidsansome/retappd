import XCTest
import SwiftUI
@testable import Retappd

final class ToastPartnerTests: XCTestCase {
    func testEveryCombination() {
        for toasts in [0, 3] {
            for friends in [false, true] {
                for purchase in [false, true] {
                    let got = ToastPartner.choose(toasts: toasts, friends: friends, purchase: purchase, hasToastButton: true)
                    let want: ToastPartner = toasts > 0 ? .toasts : friends ? .friends : purchase ? .purchase : .none
                    XCTAssertEqual(got, want, "toasts \(toasts) friends \(friends) purchase \(purchase)")
                }
            }
        }
    }

    func testShopKeepsItsRowWithoutAToastButton() {
        XCTAssertEqual(ToastPartner.choose(toasts: 0, friends: false, purchase: true, hasToastButton: false), .none)
    }

    func testSortedFriendsFirstUsesRelationshipSelfAndFriendIDs() {
        let stranger1 = User(id: 1, userName: "s1", firstName: "Sam", lastName: "A", avatar: nil, relationship: "none")
        let friendByRel = User(id: 2, userName: "f1", firstName: "Fay", lastName: "B", avatar: nil, relationship: "friends")
        let stranger2 = User(id: 3, userName: "s2", firstName: "Stu", lastName: "C", avatar: nil, relationship: nil)
        let friendByID = User(id: 4, userName: "f2", firstName: "Flo", lastName: "D", avatar: nil, relationship: nil)
        let meByRel = User(id: 5, userName: "me", firstName: "Max", lastName: "E", avatar: nil, relationship: "self")
        let meByID = User(id: 6, userName: "me2", firstName: "Mia", lastName: "F", avatar: nil, relationship: nil)

        let sorted = User.sortedFriendsFirst(
            [stranger1, friendByRel, stranger2, friendByID, meByRel, meByID],
            friendIDs: [4],
            selfID: 6
        )
        XCTAssertEqual(sorted.map(\.id), [2, 4, 5, 6, 1, 3])
    }

    /// Runs `ElidingFlowLayout.arrange` deterministically with synthetic item widths and returns
    /// the visible user indices, the visible badge text (if any), and the row count.
    private func arrangeEliding(
        containerWidth: CGFloat,
        prefixWidth: CGFloat? = 20,
        userWidths: [CGFloat],
        extraCount: Int = 0,
        badgeWidth: CGFloat = 24,
        maxLines: Int = 2,
        spacing: CGFloat = 8,
        itemHeight: CGFloat = 20
    ) -> (visibleUsers: [Int], visibleBadge: String?, rowCount: Int, widths: [CGFloat]) {
        var sizes: [Int: CGSize] = [:]
        var prefixIndices: [Int] = []
        var nextIdx = 0
        if let pw = prefixWidth {
            prefixIndices.append(nextIdx)
            sizes[nextIdx] = CGSize(width: pw, height: itemHeight)
            nextIdx += 1
        }
        var userIndices: [Int] = []
        var indexToUser: [Int: Int] = [:]
        for (i, w) in userWidths.enumerated() {
            userIndices.append(nextIdx)
            indexToUser[nextIdx] = i
            sizes[nextIdx] = CGSize(width: w, height: itemHeight)
            nextIdx += 1
        }
        let hasBaseExtra = extraCount > 0
        let badgeCount = hasBaseExtra ? userWidths.count + 1 : userWidths.count
        var badgeIndices: [Int: Int] = [:]
        var indexToBadge: [Int: String] = [:]
        for shown in 0..<badgeCount {
            let hidden = (userWidths.count - shown) + extraCount
            let label = shown == 0 ? "\(hidden)" : "+\(hidden)"
            badgeIndices[shown] = nextIdx
            indexToBadge[nextIdx] = label
            sizes[nextIdx] = CGSize(width: badgeWidth, height: itemHeight)
            nextIdx += 1
        }

        let rows = ElidingFlowLayout.arrange(
            width: containerWidth,
            maxLines: maxLines,
            spacing: spacing,
            prefixIndices: prefixIndices,
            userIndices: userIndices,
            badgeIndices: badgeIndices,
            hasBaseExtra: hasBaseExtra
        ) { sizes[$0] ?? .zero }

        let allPlaced = rows.flatMap(\.indices)
        let visibleUsers = allPlaced.compactMap { indexToUser[$0] }
        let visibleBadges = allPlaced.compactMap { indexToBadge[$0] }
        XCTAssertLessThanOrEqual(visibleBadges.count, 1, "At most one overflow badge should be visible: \(visibleBadges)")
        return (visibleUsers, visibleBadges.first, rows.count, rows.map(\.width))
    }

    func testElidingFlowLayoutFitsWithoutBadge() {
        // Line 1: prefix(20) + 8 + u0(60) + 8 + u1(60) = 156 <= 200.
        // Line 2: u2(60) + 8 + u3(60) = 128 <= 200.
        let r = arrangeEliding(containerWidth: 200, userWidths: [60, 60, 60, 60], extraCount: 0)
        XCTAssertEqual(r.visibleUsers, [0, 1, 2, 3])
        XCTAssertNil(r.visibleBadge)
        XCTAssertEqual(r.rowCount, 2)
    }

    func testElidingFlowLayoutShowsExtraCountWhenAllUsersFit() {
        // Line 1: prefix(20) + u0(60) + u1(60) = 156.
        // Line 2: u2(60) + u3(60) + badge(24) = 160 <= 200.
        let r = arrangeEliding(containerWidth: 200, userWidths: [60, 60, 60, 60], extraCount: 1)
        XCTAssertEqual(r.visibleUsers, [0, 1, 2, 3])
        XCTAssertEqual(r.visibleBadge, "+1")
        XCTAssertEqual(r.rowCount, 2)
    }

    func testElidingFlowLayoutPopsUserWhenExtraCountDoesNotFitOnLine2() {
        // Line 1: prefix(20) + 8 + u0(80) + 8 + u1(80) = 196 <= 200.
        // Line 2: u2(90) + 8 + u3(90) = 188 <= 200, but +badge(24) = 220 > 200!
        // Must pop u3 so Line 2 becomes u2(90) + 8 + badge(24) = 122 <= 200, with "+2" (1 popped + 1 extra).
        let r = arrangeEliding(containerWidth: 200, userWidths: [80, 80, 90, 90], extraCount: 1)
        XCTAssertEqual(r.visibleUsers, [0, 1, 2])
        XCTAssertEqual(r.visibleBadge, "+2")
        XCTAssertEqual(r.rowCount, 2)
    }

    func testElidingFlowLayoutCapsAtTwoLinesAndCombinesHiddenWithExtraCount() {
        // Line 1: prefix(20) + u0(70) + u1(70) = 176 <= 200.
        // Line 2: u2(70) + u3(70) = 148; u4(70) overflows -> stops at 4 shown.
        // Badge(24) fits on line 2: 148 + 8 + 24 = 180 <= 200.
        // Hidden = (6 - 4) + 2 = 4 -> "+4".
        let r = arrangeEliding(containerWidth: 200, userWidths: [70, 70, 70, 70, 70, 70], extraCount: 2)
        XCTAssertEqual(r.visibleUsers, [0, 1, 2, 3])
        XCTAssertEqual(r.visibleBadge, "+4")
        XCTAssertEqual(r.rowCount, 2)
    }

    func testElidingFlowLayoutShowsPlainCountWhenZeroUsersAndExtraCount() {
        let r = arrangeEliding(containerWidth: 200, userWidths: [], extraCount: 3)
        XCTAssertEqual(r.visibleUsers, [])
        XCTAssertEqual(r.visibleBadge, "3")
        XCTAssertEqual(r.rowCount, 1)
    }

    func testElidingFlowLayoutEmptyUsersAndZeroExtraShowsNoBadge() {
        let r = arrangeEliding(containerWidth: 200, userWidths: [], extraCount: 0)
        XCTAssertEqual(r.visibleUsers, [])
        XCTAssertNil(r.visibleBadge)
        XCTAssertEqual(r.rowCount, 1)
    }

    func testElidingFlowLayoutSingleLineWidePrefixDoesNotPopPrefix() {
        // maxLines == 1, prefix(180) + u0(10) fits (198 <= 200), u1 overflows, badge(24) doesn't fit
        // next to u0 -> pops u0 (leaving prefix), then appends badge "2" without popping prefix.
        let r = arrangeEliding(containerWidth: 200, prefixWidth: 180, userWidths: [10, 50], extraCount: 0, maxLines: 1)
        XCTAssertEqual(r.visibleUsers, [])
        XCTAssertEqual(r.visibleBadge, "2")
        XCTAssertEqual(r.rowCount, 1)
    }

    func testElidingFlowLayoutEmptyPrefixAndZeroWidthItem() {
        // No prefix and a 0-width first user: popping the second user must keep spacing accurate.
        let r = arrangeEliding(containerWidth: 100, prefixWidth: nil, userWidths: [0, 80, 80], extraCount: 1, maxLines: 1)
        XCTAssertEqual(r.visibleUsers, [0])
        XCTAssertEqual(r.visibleBadge, "+3")
        XCTAssertEqual(r.rowCount, 1)
        XCTAssertEqual(r.widths, [32]) // 0 + 8 (spacing) + 24 (badge)
    }

    @MainActor
    func testPhotoButtonRowKeepsLabelsAndEqualPadding() {
        // Screen widths: 375 (SE/mini), 390 (14), 393 (16/17), 402 (18 Pro).
        // Hero left column width is screenWidth - 32 (margins) - 14 (spacing) - 112 (glass) = screenWidth - 158.
        for screenWidth: CGFloat in [375, 390, 393, 402] {
            let columnWidth = screenWidth - 158
            var measured: [String: CGFloat] = [:]
            let row = TaproomButtonRow(spacing: 8) {
                Button {} label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Camera", systemImage: "camera").lineLimit(1)
                            .background(GeometryReader { g in Color.clear.onAppear { measured["cameraLabel"] = g.size.width } })
                            .padding(.horizontal, 4)
                        Image(systemName: "camera")
                            .background(GeometryReader { g in Color.clear.onAppear { measured["cameraIcon"] = g.size.width } })
                    }
                }
                .buttonStyle(TaproomOutlineButton())
                .background(GeometryReader { g in Color.clear.onAppear { measured["cameraBtn"] = g.size.width } })
                Button {} label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Last", systemImage: "clock.arrow.circlepath").lineLimit(1)
                            .background(GeometryReader { g in Color.clear.onAppear { measured["lastLabel"] = g.size.width } })
                            .padding(.horizontal, 4)
                        Image(systemName: "clock.arrow.circlepath")
                            .background(GeometryReader { g in Color.clear.onAppear { measured["lastIcon"] = g.size.width } })
                    }
                }
                .buttonStyle(TaproomOutlineButton())
                .background(GeometryReader { g in Color.clear.onAppear { measured["lastBtn"] = g.size.width } })
                Button {} label: {
                    Image(systemName: "photo.on.rectangle")
                }
                .buttonStyle(TaproomOutlineButton())
                .frame(width: 44)
                .fixedInButtonRow()
            }
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: screenWidth, height: 200))
            let host = UIHostingController(rootView: row.frame(width: columnWidth))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))

            XCTAssertNotNil(measured["cameraLabel"], "Camera label missing at \(screenWidth)pt")
            XCTAssertNotNil(measured["lastLabel"], "Last label missing at \(screenWidth)pt")
            XCTAssertNil(measured["cameraIcon"], "Camera fell back to icon at \(screenWidth)pt")
            XCTAssertNil(measured["lastIcon"], "Last fell back to icon at \(screenWidth)pt")
            if let camBtn = measured["cameraBtn"], let camLbl = measured["cameraLabel"],
               let lastBtn = measured["lastBtn"], let lastLbl = measured["lastLabel"] {
                XCTAssertEqual(camBtn - camLbl, lastBtn - lastLbl, accuracy: 0.5, "Unequal padding at \(screenWidth)pt")
            }
        }
    }

    func testKeyboardVisibilityRejectsSpuriousFrames() {
        let portrait = CGRect(x: 0, y: 0, width: 669, height: 951)
        // Real on-screen keyboard overlapping the bottom of the window.
        XCTAssertTrue(TaproomKeyboard.isVisible(
            endFrame: CGRect(x: 0, y: 660, width: 669, height: 291),
            in: portrait,
            isLocal: true,
            hasFirstResponder: true
        ))
        // Missing isLocal key still counts as visible when overlapping with a first responder.
        XCTAssertTrue(TaproomKeyboard.isVisible(
            endFrame: CGRect(x: 0, y: 660, width: 669, height: 291),
            in: portrait,
            isLocal: nil,
            hasFirstResponder: true
        ))
        // Zero-height or nil end frame (common during rotation).
        XCTAssertFalse(TaproomKeyboard.isVisible(endFrame: nil, in: portrait, isLocal: true))
        XCTAssertFalse(TaproomKeyboard.isVisible(endFrame: .zero, in: portrait, isLocal: true))
        XCTAssertFalse(TaproomKeyboard.isVisible(
            endFrame: CGRect(x: 0, y: 951, width: 669, height: 0),
            in: portrait,
            isLocal: true
        ))
        // Off-screen below the window bottom edge.
        XCTAssertFalse(TaproomKeyboard.isVisible(
            endFrame: CGRect(x: 0, y: 951, width: 669, height: 291),
            in: portrait,
            isLocal: true
        ))
        // Non-local keyboard (another app / split view).
        XCTAssertFalse(TaproomKeyboard.isVisible(
            endFrame: CGRect(x: 0, y: 660, width: 669, height: 291),
            in: portrait,
            isLocal: false
        ))
        // Spurious notification during rotation when no text input is first responder.
        XCTAssertFalse(TaproomKeyboard.isVisible(
            endFrame: CGRect(x: 0, y: 669, width: 951, height: 200),
            in: portrait,
            isLocal: true,
            hasFirstResponder: false
        ))
    }

    func testKeyboardVisibleHeightSubtractsSafeAreaAndRejectsSpuriousFrames() {
        let window = CGRect(x: 0, y: 0, width: 402, height: 874)
        // Normal on-screen keyboard overlapping bottom 336pt with 34pt bottom safe area.
        XCTAssertEqual(
            TaproomKeyboard.visibleHeight(
                endFrame: CGRect(x: 0, y: 538, width: 402, height: 336),
                in: window,
                safeAreaBottom: 34,
                isLocal: true,
                hasFirstResponder: true
            ),
            302
        )
        // Off-screen keyboard returns 0.
        XCTAssertEqual(
            TaproomKeyboard.visibleHeight(
                endFrame: CGRect(x: 0, y: 874, width: 402, height: 336),
                in: window,
                safeAreaBottom: 34,
                isLocal: true
            ),
            0
        )
        // Non-local or no first responder returns 0.
        XCTAssertEqual(
            TaproomKeyboard.visibleHeight(
                endFrame: CGRect(x: 0, y: 538, width: 402, height: 336),
                in: window,
                safeAreaBottom: 34,
                isLocal: false
            ),
            0
        )
        XCTAssertEqual(
            TaproomKeyboard.visibleHeight(
                endFrame: CGRect(x: 0, y: 538, width: 402, height: 336),
                in: window,
                safeAreaBottom: 34,
                isLocal: true,
                hasFirstResponder: false
            ),
            0
        )
        // Undocked / floating iPad keyboard leaves the bottom edge clear, so returns 0.
        XCTAssertEqual(
            TaproomKeyboard.visibleHeight(
                endFrame: CGRect(x: 40, y: 300, width: 320, height: 240),
                in: window,
                safeAreaBottom: 34,
                isLocal: true,
                hasFirstResponder: true
            ),
            0
        )
    }
}
