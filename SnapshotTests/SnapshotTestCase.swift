import CoreLocation
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest
@testable import Retappd

/// Fails any unexpected `URLSession.shared` request so snapshot tests never touch the network.
final class OfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let urlString = request.url?.absoluteString ?? "<nil>"
        client?.urlProtocol(
            self,
            didFailWithError: NSError(
                domain: "OfflineURLProtocol",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unexpected network request in snapshot test: \(urlString)"]
            )
        )
    }

    override func stopLoading() {}
}

@MainActor
class SnapshotTestCase: XCTestCase {
    /// Fixed point in time: 2025-10-15 09:30:00 UTC.
    static let fixedNow = Date(timeIntervalSince1970: 1_760_520_600)

    var dateProvider: FixedDateProvider!
    var auth: AuthStore!
    var location: LocationProvider!
    var discover: DiscoverModel!
    var unread: NotificationUnread!

    private var savedDefaults: [String: Any] = [:]
    private static let managedDefaultKeys = [
        "username",
        "statsShowBarValues",
        Appearance.storageKey,
        MetabeerSettings.enabledKey,
        MetabeerSettings.marketKey,
    ]

    private var hostWindow: UIWindow?

    var isRecording: Bool {
        ProcessInfo.processInfo.environment["SNAPSHOT_RECORD"] == "1"
    }

    var platformTag: String {
        if let tag = ProcessInfo.processInfo.environment["SNAPSHOT_DEVICE_TAG"], !tag.isEmpty {
            return tag
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    override func setUp() async throws {
        try await super.setUp()

        URLProtocol.registerClass(OfflineURLProtocol.self)
        UIView.setAnimationsEnabled(false)

        savedDefaults = [:]
        for key in Self.managedDefaultKeys {
            if let existing = UserDefaults.standard.object(forKey: key) {
                savedDefaults[key] = existing
            }
        }
        UserDefaults.standard.set(ScreenshotDemo.demoUsername, forKey: "username")
        UserDefaults.standard.set(true, forKey: "statsShowBarValues")
        UserDefaults.standard.set(Appearance.system.rawValue, forKey: Appearance.storageKey)
        UserDefaults.standard.set(false, forKey: MetabeerSettings.enabledKey)
        UserDefaults.standard.set(MetabeerMarket.au.rawValue, forKey: MetabeerSettings.marketKey)

        dateProvider = FixedDateProvider(
            now: Self.fixedNow,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            locale: Locale(identifier: "en_US")
        )
        AppClock.current = dateProvider

        await ResponseCache.shared.removeAll()

        UntappdAPI.shared.isOffline = false
        UntappdAPI.shared.token = "snapshot-token"
        UntappdAPI.shared.testStub = { request in
            Self.stubAPIResponse(for: request)
        }

        let imageCache = SnapshotImageStub()
        ImagePipeline.shared.stubbedImageProvider = { url in
            imageCache.image(for: url)
        }

        HadBeers.shared.clear()
        for id in ScreenshotDemo.hadBeerIDs {
            HadBeers.shared.add(id)
        }
        for item in PendingCheckins.shared.items {
            PendingCheckins.shared.remove(item.id)
        }

        let suite = "SnapshotTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(ScreenshotDemo.demoUsername, forKey: "username")
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }

        var storedToken: String? = "snapshot-token"
        auth = AuthStore(
            defaults: defaults,
            readToken: { storedToken },
            writeToken: { storedToken = $0 },
            deleteToken: { storedToken = nil },
            readAPIToken: { storedToken },
            setAPIToken: { storedToken = $0 },
            installUnauthorizedHandler: false
        )
        location = LocationProvider()
        discover = DiscoverModel(username: ScreenshotDemo.demoUsername)
        discover.me = User(
            id: 100,
            userName: ScreenshotDemo.demoUsername,
            firstName: "Alex",
            lastName: "Turner",
            avatar: URL(string: "https://demo.retappd.local/avatar/100.png")
        )
        unread = NotificationUnread(username: ScreenshotDemo.demoUsername)
    }

    override func tearDown() async throws {
        if let hostWindow {
            hostWindow.isHidden = true
            hostWindow.rootViewController = nil
            self.hostWindow = nil
        }

        ImagePipeline.shared.stubbedImageProvider = nil
        UntappdAPI.shared.testStub = nil
        UntappdAPI.shared.token = nil

        for item in PendingCheckins.shared.items {
            PendingCheckins.shared.remove(item.id)
        }
        HadBeers.shared.clear()
        await ResponseCache.shared.removeAll()

        for key in Self.managedDefaultKeys {
            if let value = savedDefaults[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        savedDefaults = [:]

        AppClock.reset()
        UIView.setAnimationsEnabled(true)
        URLProtocol.unregisterClass(OfflineURLProtocol.self)

        try await super.tearDown()
    }

    // MARK: - Snapshot Helper

    func assertViewSnapshot<V: View>(
        _ view: V,
        named name: String,
        style: UIUserInterfaceStyle = .light,
        drawHierarchyInKeyWindow: Bool = true,
        settleDuration: TimeInterval = 0.25,
        settleUntil: (() -> Bool)? = nil,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) async {
        let colorScheme: ColorScheme = style == .dark ? .dark : .light
        let wrapped = view
            .environment(auth)
            .environment(location)
            .environment(discover)
            .environment(unread)
            .environment(\.calendar, dateProvider.calendar)
            .environment(\.timeZone, dateProvider.timeZone)
            .environment(\.locale, dateProvider.locale)
            .tint(Taproom.amber)
            .preferredColorScheme(colorScheme)
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            }

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let bounds = windowScene?.screen.bounds ?? UIScreen.main.bounds
        let safeArea = windowScene?.windows.first?.safeAreaInsets ?? .zero

        let vc = UIHostingController(rootView: wrapped)
        vc.overrideUserInterfaceStyle = style
        vc.view.tintColor = UIColor(Taproom.amber)

        let window: UIWindow
        if let windowScene {
            window = UIWindow(windowScene: windowScene)
        } else {
            window = UIWindow(frame: bounds)
        }
        window.frame = bounds
        window.overrideUserInterfaceStyle = style
        window.rootViewController = vc
        window.makeKeyAndVisible()
        self.hostWindow = window

        vc.view.frame = bounds
        // Dismiss any auto-focused text field so blinking carets and software keyboards never flake snapshots.
        window.endEditing(true)
        await settle(for: 0.05)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()

        // Let SwiftUI `.task` loaders run against in-memory stubs and settle layout.
        if let settleUntil {
            await settle(until: settleUntil, timeout: max(3.0, settleDuration))
            await settle(for: 0.15)
        } else {
            await settle(for: settleDuration)
        }
        // Dismiss any auto-focused text field so blinking carets and software keyboards never flake snapshots.
        window.endEditing(true)
        await settle(for: 0.05)
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()

        let scale = windowScene?.screen.scale ?? UIScreen.main.scale
        let resolvedTraits = UITraitCollection { traits in
            traits.userInterfaceStyle = style
            traits.displayScale = scale
        }
        let resolvedConfig = ViewImageConfig(
            safeArea: safeArea,
            size: bounds.size,
            traits: resolvedTraits
        )

        // `perceptualPrecision` absorbs subtle GPU vs. software-Metal shading differences on
        // blur / Liquid Glass surfaces, while a tight `precision` catches localized UI changes
        // (such as a single button or footer row) even on large iPad screens.
        let precision: Float = 0.998
        let perceptualPrecision: Float = 0.98

        assertSnapshot(
            of: vc,
            as: .image(
                on: resolvedConfig,
                drawHierarchyInKeyWindow: drawHierarchyInKeyWindow,
                precision: precision,
                perceptualPrecision: perceptualPrecision,
                traits: resolvedConfig.traits
            ),
            named: "\(platformTag)-\(name)",
            record: isRecording,
            file: file,
            testName: testName,
            line: line
        )
    }

    func settle(for duration: TimeInterval) async {
        let end = Date().addingTimeInterval(duration)
        while Date() < end {
            try? await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
    }

    func settle(until condition: @escaping () -> Bool, timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
    }

    // MARK: - Deterministic API Stubs

    nonisolated private static func stubAPIResponse(for request: APIRequest) -> Data {
        if request.path == "/v4/user/settings" {
            return envelope([
                "user": [
                    "uid": 100,
                    "user_name": ScreenshotDemo.demoUsername,
                    "is_private": 0,
                    "is_search": 1,
                    "allow_public_toasts": 1,
                    "oc_privacy": 0,
                    "is_supporter": 1,
                    "rating_bump": 0,
                    "hide_badge_levels": 0,
                    "is_default_facebook_share": 0,
                    "is_default_twitter_share": 0,
                    "is_default_foursquare_share": 0,
                    "blocked_users_count": 2,
                    "muted_users_count": 1,
                ],
                "opt_out_styles": [
                    ["id": 1, "name": "Cider", "is_opt_out": 0],
                    ["id": 2, "name": "Mead", "is_opt_out": 1],
                ],
            ])
        }

        if request.path.hasPrefix("/v4/user/info/") {
            return envelope([
                "user": [
                    "uid": 100,
                    "user_name": ScreenshotDemo.demoUsername,
                    "first_name": "Alex",
                    "last_name": "Turner",
                    "user_avatar": "https://demo.retappd.local/avatar/100.png",
                    "bio": "Chasing hazy IPAs and crisp Czech pilsners.",
                    "location": "Sydney, Australia",
                    "stats": [
                        "total_badges": 148,
                        "total_friends": 34,
                        "total_checkins": 842,
                        "total_beers": 612,
                        "total_created_beers": 0,
                        "total_followings": 12,
                        "total_photos": 215,
                    ],
                ],
            ])
        }

        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "api.untappd.com"
        comps.path = request.path
        comps.queryItems = request.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return envelope([:]) }
        return ScreenshotDemoURLProtocol.serveAPI(for: url)
    }

    nonisolated private static func envelope(_ responseObj: [String: Any]) -> Data {
        let root: [String: Any] = [
            "meta": ["code": 200],
            "notifications": ["unread_count": ["comments": 0, "toasts": 0, "friends": 0, "messages": 0, "venues": 0]],
            "response": responseObj,
        ]
        return (try? JSONSerialization.data(withJSONObject: root)) ?? Data()
    }
}

// MARK: - Deterministic Synchronous Image Stub

final class SnapshotImageStub: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [URL: UIImage] = [:]

    func image(for url: URL) -> UIImage? {
        if let existing = lock.withLock({ cache[url] }) {
            return existing
        }
        let img = renderImage(for: url)
        if let img {
            lock.withLock { cache[url] = img }
        }
        return img
    }

    private func renderImage(for url: URL) -> UIImage? {
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.first == "photo" {
            return Self.renderDeterministicPhoto(name: parts.dropFirst().first ?? "default")
        }
        let (data, _) = ScreenshotDemoURLProtocol.serveImage(for: url)
        return UIImage(data: data)
    }

    /// Procedural beer-glass photography placeholder so snapshot tests never depend on external JPG files.
    static func renderDeterministicPhoto(name: String) -> UIImage {
        let (bg, liquid, foam): (UIColor, UIColor, UIColor) = switch name {
        case "photo-stout.jpg":
            (UIColor(red: 0.14, green: 0.11, blue: 0.10, alpha: 1),
             UIColor(red: 0.18, green: 0.11, blue: 0.08, alpha: 1),
             UIColor(red: 0.78, green: 0.65, blue: 0.50, alpha: 1))
        case "photo-pilsner.jpg":
            (UIColor(red: 0.20, green: 0.25, blue: 0.22, alpha: 1),
             UIColor(red: 0.94, green: 0.74, blue: 0.22, alpha: 1),
             UIColor(red: 0.99, green: 0.98, blue: 0.94, alpha: 1))
        default:
            (UIColor(red: 0.22, green: 0.17, blue: 0.12, alpha: 1),
             UIColor(red: 0.92, green: 0.62, blue: 0.18, alpha: 1),
             UIColor(red: 0.99, green: 0.95, blue: 0.87, alpha: 1))
        }
        let size = CGSize(width: 600, height: 600)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            bg.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            // Warm tabletop band
            UIColor.black.withAlphaComponent(0.28).setFill()
            ctx.fill(CGRect(x: 0, y: 450, width: 600, height: 150))

            // Glass silhouette
            let glassRect = CGRect(x: 190, y: 120, width: 220, height: 350)
            let glassPath = UIBezierPath(roundedRect: glassRect, cornerRadius: 36)
            liquid.setFill()
            glassPath.fill()

            // Foam head
            let foamRect = CGRect(x: 190, y: 120, width: 220, height: 64)
            let foamPath = UIBezierPath(roundedRect: foamRect, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 36, height: 36))
            foam.setFill()
            foamPath.fill()

            // Highlight stripe
            UIColor.white.withAlphaComponent(0.18).setFill()
            UIBezierPath(roundedRect: CGRect(x: 218, y: 196, width: 22, height: 230), cornerRadius: 11).fill()
        }
    }
}
