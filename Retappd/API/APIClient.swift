import Foundation
import UIKit

enum APIError: LocalizedError {
    case http(Int)
    case server(code: Int, detail: String?)
    case unauthorized
    case decoding
    /// The user has turned on offline mode, so nothing was sent.
    case offline

    var errorDescription: String? {
        switch self {
        case .http(let c): "The server returned HTTP \(c)."
        case .server(_, let d): d ?? "Untappd returned an error."
        case .unauthorized: "Your session has expired. Please sign in again."
        case .decoding: "Couldn't read the server's response."
        case .offline: "Offline mode is on."
        }
    }
}

extension Error {
    var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }

    var isOfflineError: Bool {
        if case .offline = self as? APIError { return true }
        return false
    }
}

/// A request to any backend we talk to. `cacheKey` identifies its response in `ResponseCache`.
struct APIRequest: Sendable {
    enum Method: String, Sendable { case get = "GET", post = "POST" }

    var method: Method = .get
    var path: String
    var query: [String: String] = [:]
    var form: [String: String]? = nil

    var cacheKey: String {
        let q = query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let f = (form ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return "\(method.rawValue) \(path)?\(q)#\(f)"
    }
}

/// Talks to api.untappd.com, presenting itself the way the docs describe the official app.
final class UntappdAPI: @unchecked Sendable {
    static let shared = UntappdAPI()

    static let clientID = "20B24F8EF10B1A76BBF23B39528B7AB770FFB264"
    static let clientSecret = "10E493969C8A985966F106DC1542E85230B53A26"
    static let appVersion = "4.7.13"
    private let base = URL(string: "https://api.untappd.com")!

    private let lock = NSLock()
    private var _token: String?
    var token: String? {
        get { lock.withLock { _token } }
        set { lock.withLock { _token = newValue } }
    }

    private var _onUnauthorized: (@Sendable () -> Void)?
    /// Called (on any thread) when the server rejects our token.
    var onUnauthorized: (@Sendable () -> Void)? {
        get { lock.withLock { _onUnauthorized } }
        set { lock.withLock { _onUnauthorized = newValue } }
    }

    private var _onUnreadCounts: (@Sendable (UnreadCounts, Int) -> Void)?
    private var sequence = 0

    /// Called (on any thread) with the unread counts in each successful response's envelope,
    /// except `GET /v4/notifications`, whose own envelope still shows the counts from before it
    /// cleared them. The second argument is the number `currentSequence` had when that request
    /// *started*: responses finish out of order, so a receiver uses it to drop counts that were
    /// already old when something (opening the Notifications screen) cleared them. Set to nil at
    /// sign-out.
    var onUnreadCounts: (@Sendable (UnreadCounts, Int) -> Void)? {
        get { lock.withLock { _onUnreadCounts } }
        set { lock.withLock { _onUnreadCounts = newValue } }
    }

    private var _isOffline = false
    /// Mirrors `Connectivity.offlineMode`: while it's true, `data(_:)` and Algolia searches throw
    /// `APIError.offline` without sending anything.
    var isOffline: Bool {
        get { lock.withLock { _isOffline } }
        set { lock.withLock { _isOffline = newValue } }
    }

    private var _onRequestOutcome: (@Sendable (RequestOutcome) -> Void)?
    /// Called (on any thread) after every request: whether a response arrived, and how fast.
    /// Feeds `Connectivity`. A cancelled request reports nothing.
    var onRequestOutcome: (@Sendable (RequestOutcome) -> Void)? {
        get { lock.withLock { _onRequestOutcome } }
        set { lock.withLock { _onRequestOutcome = newValue } }
    }

    #if DEBUG
    private var _testStub: (@Sendable (APIRequest) async throws -> Data)?
    /// In-memory response stub for snapshot/unit tests; bypasses `URLSession` when non-nil.
    var testStub: (@Sendable (APIRequest) async throws -> Data)? {
        get { lock.withLock { _testStub } }
        set { lock.withLock { _testStub = newValue } }
    }
    #endif

    /// How many requests have started so far; each takes the next number as it starts.
    var currentSequence: Int { lock.withLock { sequence } }
    private func nextSequence() -> Int { lock.withLock { sequence += 1; return sequence } }

    let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.requestCachePolicy = .reloadIgnoringLocalCacheData  // we cache ourselves
        c.urlCache = nil
        c.timeoutIntervalForRequest = 20
        c.httpMaximumConnectionsPerHost = 6
        #if DEBUG
        if ScreenshotDemo.isEnabled {
            c.protocolClasses = [ScreenshotDemoURLProtocol.self] + (c.protocolClasses ?? [])
        }
        #endif
        return URLSession(configuration: c)
    }()

    func urlRequest(_ r: APIRequest) -> URLRequest {
        var comps = URLComponents(url: base.appendingPathComponent(r.path), resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: Self.clientID),
            URLQueryItem(name: "client_secret", value: Self.clientSecret),
            URLQueryItem(name: "utv", value: "4.0.0"),
        ]
        items += r.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        comps.queryItems = items
        var req = URLRequest(url: comps.url!)
        req.httpMethod = r.method.rawValue
        req.setValue("Untappd/\(Self.appVersion) (android; Android 35)", forHTTPHeaderField: "User-Agent")
        req.setValue(Self.appVersion, forHTTPHeaderField: "X-Untappd-App-Version")
        req.setValue("android", forHTTPHeaderField: "X-Untappd-App")
        req.setValue("1", forHTTPHeaderField: "X-React-Native")
        req.setValue("en", forHTTPHeaderField: "Accept-Language")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let form = r.form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Self.formEncode(form).data(using: .utf8)
        }
        return req
    }

    static func formEncode(_ form: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return form.sorted { $0.key < $1.key }.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(v.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
    }

    /// Fetches raw bytes and validates the envelope. Only valid responses are returned (and so cached).
    func data(_ r: APIRequest) async throws -> Data {
        if isOffline { throw APIError.offline }
        #if DEBUG
        if let stub = testStub {
            return try await stub(r)
        }
        #endif
        let started = nextSequence()
        let clock = ContinuousClock()
        let begin = clock.now
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: urlRequest(r))
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled { onRequestOutcome?(.noResponse) }
            throw error
        }
        onRequestOutcome?(.response(latency: Self.seconds(clock.now - begin)))
        let (data, resp) = result
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let envelope = try? JSONDecoder().decode(Envelope<Ignored>.self, from: data)
        let meta = envelope?.meta
        if token != nil, status == 401 || meta?.code == 401 || meta?.errorType == "invalid_auth" {
            onUnauthorized?()
            throw APIError.unauthorized
        }
        if let meta, meta.code != 200 {
            throw APIError.server(code: meta.code, detail: meta.errorDetail)
        }
        guard (200..<300).contains(status) else { throw APIError.http(status) }
        if let counts = envelope?.notifications, r.path != "/v4/notifications" { onUnreadCounts?(counts, started) }
        return data
    }

    static func seconds(_ d: Duration) -> TimeInterval {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            guard let r = try JSONDecoder().decode(Envelope<T>.self, from: data).response else { throw APIError.decoding }
            return r
        } catch is DecodingError {
            throw APIError.decoding
        }
    }

    func fetch<T: Decodable>(_ r: APIRequest, as type: T.Type = T.self) async throws -> T {
        try Self.decode(T.self, from: try await data(r))
    }

    private struct Ignored: Decodable {}

    /// PUTs a checkin's JPEG to the presigned S3 URL that `checkin/add` or `checkin/edit` returned.
    /// This goes to S3, not Untappd, so it carries none of the API's headers. The photo isn't
    /// attached to the checkin until `photoUploadComplete` is then posted.
    func uploadPhoto(_ jpeg: Data, to url: URL) async throws {
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 60
        let (_, resp) = try await session.upload(for: req, from: jpeg)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw APIError.http(status) }
    }
}

// MARK: - Endpoints

extension APIRequest {
    static func gmtOffsetString(_ hours: Double) -> String {
        hours == hours.rounded() ? String(Int(hours)) : String(hours)
    }

    static func gmtOffsetString(for tz: TimeZone = .current) -> String {
        gmtOffsetString(Double(tz.secondsFromGMT()) / 3600)
    }

    static func xauth(username: String, password: String) -> APIRequest {
        let device = UIDevice.current
        return APIRequest(method: .post, path: "/v4/xauth", form: [
            "app_version": UntappdAPI.appVersion,
            "device_name": device.model,
            "device_platform": "Android",
            "device_udid": DeviceID.value,
            "device_version": device.systemVersion,
            "multi_account": "true",
            "user_name": username,
            "user_password": password,
        ])
    }

    static func friendFeed(maxId: Int? = nil, limit: Int = 25) -> APIRequest {
        var q = ["limit": "\(limit)"]
        if let maxId { q["max_id"] = "\(maxId)" }
        return APIRequest(path: "/v4/checkin/recent", query: q)
    }

    /// The notification feed, newest first, as the official app asks for it. **Reading it marks
    /// the account's notifications as read** (see `GET /v4/notifications` in the API docs). It
    /// pages with `limit`/`offset`, and `response.pagination.next_url` is empty on the last page.
    static func notifications(offset: Int = 0, limit: Int = 25) -> APIRequest {
        APIRequest(path: "/v4/notifications", query: [
            "includes": "commentTag,checkinTag,checkinFriendTag,toast,comment,promo",
            "is_news": "false", "version": "2",
            "limit": "\(limit)", "offset": "\(offset)",
        ])
    }

    static func userCheckins(_ username: String, maxId: Int? = nil, limit: Int = 25) -> APIRequest {
        var q = ["limit": "\(limit)"]
        if let maxId { q["max_id"] = "\(maxId)" }
        return APIRequest(path: "/v4/user/checkins/\(username)", query: q)
    }

    /// Totals for `start`...`end` (YYYY-MM-DD, both inclusive, in the time zone `gmtOffset` hours
    /// from GMT). Always for the signed-in user. The official app sends `v2=true`.
    static func userStats(start: String, end: String, gmtOffset: Double) -> APIRequest {
        APIRequest(path: "/v4/user/stats", query: [
            "start_date": start, "end_date": end, "v2": "true",
            "gmt_offset": gmtOffsetString(gmtOffset),
        ])
    }

    /// The user's Wish List and custom lists (`GET /v4/custom_lists/userlists/{username}`).
    /// `API.md` only captured this with `bid` (which adds `is_in_list` to each list); verified
    /// live on 2026-11-21 that `bid` is optional and the endpoint also works for other users'
    /// usernames (returning their Wish List and public lists).
    static func userLists(_ username: String, bid: Int? = nil, offset: Int = 0, limit: Int = 25) -> APIRequest {
        var q: [String: String] = ["limit": "\(limit)"]
        if let bid { q["bid"] = "\(bid)" }
        if offset > 0 { q["offset"] = "\(offset)" }
        return APIRequest(path: "/v4/custom_lists/userlists/\(username)", query: q)
    }

    /// Items in a Wish List or custom list (`GET /v4/custom_lists/view/{listId}`).
    /// Verified live on 2026-11-21: returns
    /// `{total_count, list, count, items, pagination}` where each beer item carries
    /// `list_item_id`, `item_id`, `item_type`, `beer`, and `brewery`.
    static func customListDetail(_ listId: Int, offset: Int = 0, limit: Int = 25) -> APIRequest {
        var q: [String: String] = ["limit": "\(limit)"]
        if offset > 0 { q["offset"] = "\(offset)" }
        return APIRequest(path: "/v4/custom_lists/view/\(listId)", query: q)
    }

    /// Detailed metadata for a single custom-list item (`GET /v4/custom_lists/viewitemenhanced/{id}`).
    static func customListItem(_ listItemId: Int) -> APIRequest {
        APIRequest(path: "/v4/custom_lists/viewitemenhanced/\(listItemId)")
    }

    /// Adds a beer to a custom list (`POST /v4/custom_lists/additemenhanced/{id}`).
    static func addBeerToList(_ listId: Int, bid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/custom_lists/additemenhanced/\(listId)", form: [
            "item_id": "\(bid)",
            "item_type": "beer",
        ])
    }

    /// Removes a beer from a custom list (`POST /v4/custom_lists/removeitem/{id}`).
    /// Verified live on 2026-11-21: takes `bid` in the
    /// form body and returns `{result: "success", item_id}`.
    static func removeBeerFromList(_ listId: Int, bid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/custom_lists/removeitem/\(listId)", form: [
            "bid": "\(bid)",
        ])
    }

    /// Updates an item's enhanced metadata within a custom list (`POST /v4/custom_lists/upsertitem/{id}`).
    static func upsertListItem(
        _ listItemId: Int,
        quantity: Int = 1,
        notes: String = "",
        containerId: Int? = nil,
        purchaseDate: String = "",
        bottledDate: String = "",
        bestByDate: String = "",
        purchaseLocationId: String = "",
        purchasePrice: String = ""
    ) -> APIRequest {
        APIRequest(method: .post, path: "/v4/custom_lists/upsertitem/\(listItemId)", form: [
            "best_by_date": bestByDate,
            "bottled_date": bottledDate,
            "container": containerId.map(String.init) ?? "",
            "notes": notes,
            "purchase_date": purchaseDate,
            "purchase_location_id": purchaseLocationId,
            "purchase_price": purchasePrice,
            "quantity": "\(quantity)",
        ])
    }

    /// Adds a beer to the signed-in user's Wish List (`POST /v4/user/wishlist/add`).
    /// Verified live on 2026-11-21: takes `bid`,
    /// returns `{result: "success", action: "add", beer: ...}` and updates `beer/info`'s `wish_list`.
    static func addToWishlist(_ bid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/user/wishlist/add", form: ["bid": "\(bid)"])
    }

    /// Removes a beer from the signed-in user's Wish List (`POST /v4/user/wishlist/delete`).
    /// Verified live on 2026-11-21: takes `bid` and
    /// returns `{result: "success", action: "remove", beer: ...}`.
    static func removeFromWishlist(_ bid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/user/wishlist/delete", form: ["bid": "\(bid)"])
    }

    /// Toggles wishlist notification subscription (`POST /v4/beer/subscribewish`).
    static func subscribeWishlist(_ on: Bool) -> APIRequest {
        APIRequest(method: .post, path: "/v4/beer/subscribewish", form: ["toggle_option": on ? "on" : "off"])
    }

    /// Beers the account is subscribed to (`GET /v4/beer/subscribes`), including
    /// `wish_list_subscribe_status`.
    static func beerSubscribes() -> APIRequest {
        APIRequest(path: "/v4/beer/subscribes", query: [
            "breweries": "true", "brewery_id": "", "countries": "true", "country_id": "",
            "q": "", "sort": "date", "styles": "true", "type_id": "",
        ])
    }

    static func userInfo(_ username: String) -> APIRequest {
        APIRequest(path: "/v4/user/info/\(username)", query: ["compact": "true"])
    }

    /// Paginated list of unique beers a user has checked in (`GET /v4/user/beers/{username}`).
    /// Filter params are left empty rather than sending every id (which triggers HTTP 414).
    static func userBeers(_ username: String, query: String = "", sort: String = "date",
                          offset: Int = 0, timezoneOffset: String = gmtOffsetString()) -> APIRequest {
        var q = [
            "brewery_id": "",
            "container_id": "",
            "country_id": "",
            "q": query,
            "rating_score": "",
            "region_id": "",
            "sort": sort,
            "timezoneOffset": timezoneOffset,
            "type_id": "",
        ]
        if offset > 0 { q["offset"] = "\(offset)" }
        return APIRequest(path: "/v4/user/beers/\(username)", query: q)
    }

    /// Summary of a user's badges across categories (`GET /v4/user/badges/{username}?method=index`).
    static func userBadgesIndex(_ username: String, limit: Int = 3) -> APIRequest {
        APIRequest(path: "/v4/user/badges/\(username)", query: [
            "limit": "\(limit)",
            "method": "index",
            "mode": "v2",
        ])
    }

    /// Paginated list of a user's badges in one category (`GET /v4/user/badges/{username}?method=full`).
    static func userBadges(_ username: String, segment: UserBadgeSegment, sort: String = "unlocked",
                           offset: Int = 0, limit: Int = 25) -> APIRequest {
        APIRequest(path: "/v4/user/badges/\(username)", query: [
            "limit": "\(limit)",
            "method": "full",
            "mode": "v2",
            "offset": "\(offset)",
            "segment": segment.rawValue,
            "sort": sort,
        ])
    }

    /// Paginated list of venues a user has checked in at (`GET /v4/user/venues/{username}`).
    static func userVenues(_ username: String, sort: String = "date", verifiedOnly: Bool = false,
                           offset: Int = 0) -> APIRequest {
        var q = [
            "categories": "1",
            "sort": sort,
            "verifiedVenueOnly": verifiedOnly ? "true" : "false",
        ]
        if offset > 0 { q["offset"] = "\(offset)" }
        return APIRequest(path: "/v4/user/venues/\(username)", query: q)
    }

    /// Every beer id the signed-in user has had, in one response (no per-beer details). Behind `HadBeers`.
    static let userBeerList = APIRequest(path: "/v4/user/user_beer_list", query: ["mode": "v3"])

    static func venuesAround(lat: Double, lng: Double, query: String = "", limit: Int = 25) -> APIRequest {
        APIRequest(path: "/v4/venue/around", query: [
            "lat": String(format: "%.6f", lat), "lng": String(format: "%.6f", lng),
            "limit": "\(limit)", "dist_pref": "m", "q": query, "location": "",
        ])
    }

    /// Places to have bought a beer, in `foursquare`: everything nearby, not just shops, unless
    /// `query` narrows it. Same shape as `/venue/around`; what the official app's "Purchased at"
    /// picker calls. Not sent with `recent=true`, which empties the `foursquare` list.
    ///
    /// `location` is a place name ("Melbourne", "Tokyo", "Belgium") for the official app's second,
    /// "search near…" field. The API docs list `location` with no description, only ever captured
    /// empty. Tried live on 2026-11-18, it is geocoded on the server (by Google, echoed in
    /// `response.location.geocode`) and the search moves there:
    /// - `lat`/`lng` are still required (HTTP 500, `invalid_param`, "Your missing the 'lat' and/or
    ///   'lng' parameter." without them, and for 0,0) but are ignored when `location` geocodes, so
    ///   any non-zero pair will do when there's no device fix. Omitting `location` equals "".
    /// - Results come from around the geocoded point: `algolia.aroundLatLng` is the point and
    ///   `aroundRadius` 250 (m) with no `q`, 100000 with one; `distance` is from that point (km).
    ///   `Melbourne` gave Melbourne VIC places, `Tokyo` Tokyo ones, `Belgium` places near Belgium's
    ///   centroid, and with `q=bottle` Melbourne bottle shops.
    /// - `response.location.geocode[0]` echoes the place: `metadata.formatted_address` ("Melbourne
    ///   VIC, Australia"), `lat`/`lng`, `provider`, `metadata.geometry`. (`response.location.lat/lng`
    ///   stay the device values.) `/venue/around` instead echoes `location_query` and the point in
    ///   `location`, and adds `is_too_far_away`.
    /// - An unknown place ("qzxqzx") is still HTTP 200, with `geocode: []`, an empty `foursquare`
    ///   and `algolia.aroundLatLngViaIP`: no error code. (`/venue/around` silently searches near
    ///   the device instead.)
    /// - Case, spacing and extra words ("Melbourne, Victoria") don't matter.
    static func retailVenuesAround(lat: Double, lng: Double, query: String = "", location: String? = nil,
                                   limit: Int = 25) -> APIRequest {
        var q = [
            "lat": String(format: "%.6f", lat), "lng": String(format: "%.6f", lng),
            "limit": "\(limit)", "dist_pref": "m", "q": query,
        ]
        if let place = ShopPlace.normalized(location) { q["location"] = place }
        return APIRequest(path: "/v4/venue/aroundretail", query: q)
    }

    /// Untappd's own venues (with ids and verified flags) inside a box of ±`span` degrees.
    static func venueMap(lat: Double, lng: Double, span: Double = 0.008, limit: Int = 60) -> APIRequest {
        let bounds = String(format: #"{"ne":[%.6f,%.6f],"sw":[%.6f,%.6f]}"#, lat + span, lng + span, lat - span, lng - span)
        return APIRequest(path: "/v4/venue/map", query: [
            "bounds": bounds, "categories": "true", "dist_pref": "m",
            "lat": String(format: "%.6f", lat), "lng": String(format: "%.6f", lng),
            "limit": "\(limit)", "menu_offering_filters": "", "mode": "v3", "sub_category_id": "",
        ])
    }

    static func thePubLocal(lat: Double, lng: Double, limit: Int = 25) -> APIRequest {
        APIRequest(path: "/v4/thepub/local", query: [
            "lat": String(format: "%.5f", lat), "lng": String(format: "%.5f", lng), "limit": "\(limit)",
        ])
    }

    /// A venue's checkins, newest first; `friendsOnly` keeps just the user's friends'. Pages with
    /// `max_id` like the other feeds.
    static func venueCheckins(_ venueId: Int, friendsOnly: Bool = false, maxId: Int? = nil, limit: Int = 25) -> APIRequest {
        var q = ["limit": "\(limit)"]
        if friendsOnly { q["type"] = "friends" }
        if let maxId { q["max_id"] = "\(maxId)" }
        return APIRequest(path: "/v4/venue/checkins/\(venueId)", query: q)
    }

    /// A venue's digital beer menu sections and items. Non-empty `sort` values haven't been
    /// verified against the API, so callers default to `""` and apply client-side sorting when needed.
    static func venueMenu(
        _ venueId: Int,
        limit: Int = 100,
        query: String = "",
        hasNotHadBefore: Bool = false,
        sort: String = "",
        styles: [String] = [],
        servingStyles: [String] = [],
        brewery: String = "",
        countries: [String] = [],
        menuId: Int? = nil,
        flattenWhenFiltering: Bool = true
    ) -> APIRequest {
        APIRequest(method: .post, path: "/v4/menus/sections", form: [
            "brewery": brewery,
            "countries": countries.joined(separator: ","),
            "flatten_when_filtering": flattenWhenFiltering ? "true" : "false",
            "has_not_had_before": hasNotHadBefore ? "true" : "false",
            "limit": "\(limit)",
            "menu_id": menuId.map(String.init) ?? "",
            "q": query,
            "serving_styles": servingStyles.joined(separator: ","),
            "sort": sort,
            "styles": styles.joined(separator: ","),
            "types": "",
            "untappd_community_awards": "false",
            "venue_id": "\(venueId)",
        ])
    }

    /// Available filter options (styles, breweries, countries, menus) for a venue's digital menu.
    static func venueMenuFilters(_ venueId: Int) -> APIRequest {
        APIRequest(path: "/v4/menus/filters", query: ["venue_id": "\(venueId)"])
    }

    /// Venue details. With `compact=venue_menu_compact`, `recently_added` lists the beers on
    /// tap with their tap numbers (the menu endpoint leaves `tap_number` null).
    static func venueInfo(_ id: Int) -> APIRequest {
        APIRequest(path: "/v4/venue/info/\(id)", query: [
            "compact": "venue_menu_compact", "multipleHours": "1",
            "timezone": gmtOffsetString(), "track": "false",
        ])
    }

    /// Toggles the user's toast on a checkin. Not in the captured docs; this is the public v4
    /// API's endpoint (POST /v4/checkin/toast/{id}), which toasts or un-toasts.
    static func toggleToast(_ checkinId: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/checkin/toast/\(checkinId)", form: [:])
    }

    /// Attaches a photo PUT to `photo_upload.url` to its checkin. Not in the Android capture; from
    /// Metabeer (see `POST /v4/photo/uploadComplete` in the API docs). Without it the checkin has
    /// no photo.
    static func photoUploadComplete(checkinId: Int, destination: URL) -> APIRequest {
        APIRequest(method: .post, path: "/v4/photo/uploadComplete", form: [
            "checkin_id": "\(checkinId)",
            "destination_url": destination.absoluteString,
        ])
    }

    static func deleteCheckin(_ id: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/checkin/delete/\(id)", form: [:])
    }

    /// Edits a checkin's rating, comment, serving style, tagged friends, venue, flavours, shop and
    /// photo. Verified live against Untappd on 2026-12-15: sending an empty value for `shout`,
    /// `foursquare_id`, `container_id`, `checkin_tags`, `flavor_profiles` or `purchase_foursquare_id`
    /// (and `0` for `rating`) clears that field on the server, so every field must be sent back with
    /// its desired value.
    static func editCheckin(_ checkin: Checkin, rating: Double, shout: String, containerId: Int?,
                            venueFoursquareId: String? = nil, venueLat: Double? = nil, venueLng: Double? = nil,
                            taggedUserIds: [Int] = [], flavorIds: [Int] = [],
                            purchaseFoursquareId: String?, isPhoto: Bool = false) -> APIRequest {
        editCheckin(
            checkinId: checkin.id,
            beerBid: checkin.beerLite?.bid,
            venueFoursquareId: venueFoursquareId,
            venueLat: venueLat,
            venueLng: venueLng,
            rating: rating,
            shout: shout,
            containerId: containerId,
            taggedUserIds: taggedUserIds,
            flavorIds: flavorIds,
            purchaseFoursquareId: purchaseFoursquareId,
            isPhoto: isPhoto
        )
    }

    static func editCheckin(checkinId: Int, beerBid: Int?, venueFoursquareId: String?,
                            venueLat: Double?, venueLng: Double?, rating: Double, shout: String,
                            containerId: Int?, taggedUserIds: [Int] = [], flavorIds: [Int] = [],
                            purchaseFoursquareId: String?, isPhoto: Bool = false) -> APIRequest {
        let tz = TimeZone.current
        var form = [
            "rating": rating > 0 ? String(format: "%.2f", rating) : "0",
            "shout": shout,
            "checkin_tags": taggedUserIds.map(String.init).joined(separator: ","),
            "flavor_profiles": flavorIds.map(String.init).joined(separator: ","),
            "foursquare_id": venueFoursquareId ?? "",
            "container_id": containerId.map(String.init) ?? "",
            "is_photo": isPhoto ? "true" : "false",
            "photo_file_ext": "jpg",
            "gmt_offset": gmtOffsetString(for: tz),
            "timezone": tz.identifier,
            "purchase_foursquare_id": purchaseFoursquareId ?? "",
        ]
        if let beerBid { form["bid"] = "\(beerBid)" }
        if venueFoursquareId != nil, let venueLat, let venueLng {
            form["geolat"] = String(format: "%.6f", venueLat)
            form["geolng"] = String(format: "%.6f", venueLng)
        }
        return APIRequest(method: .post, path: "/v4/checkin/edit/\(checkinId)", form: form)
    }

    static func addComment(_ text: String, to checkinId: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/checkin/addcomment/\(checkinId)", form: ["comment": text])
    }

    /// Takes the comment's id, not the checkin's.
    static func editComment(_ commentId: Int, text: String) -> APIRequest {
        APIRequest(method: .post, path: "/v4/checkin/editcomment/\(commentId)", form: ["comment": text])
    }

    /// Takes the comment's id, not the checkin's.
    static func deleteComment(_ commentId: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/checkin/deletecomment/\(commentId)", form: [:])
    }

    static func checkinView(_ id: Int) -> APIRequest {
        APIRequest(path: "/v4/checkin/view/\(id)")
    }

    /// The beers Untappd's users have given barcode `upc` (digits as printed), most trusted first.
    /// Matches what the official app calls on a scan.
    static func checkBarcode(_ upc: String) -> APIRequest {
        APIRequest(path: "/v4/beer/checkbarcodemultiple", query: ["upc": upc])
    }

    /// The rating the signed-in user last gave a beer (`rating_score`, 0 if none). The official
    /// app uses this to prefill its check-in screen. It stays 0 for a few minutes after a
    /// beer's first checkin, until Untappd catches up.
    static func userRating(_ bid: Int) -> APIRequest {
        APIRequest(path: "/v4/beer/userrating/\(bid)")
    }

    /// A beer in full. The docs mark `compact`, `dist_pref`, `lat`, `lng` and `radius` as sent by
    /// the app (the location is for "available near you", which this app doesn't show), so the
    /// location is optional here and the rest is sent as captured.
    static func beerInfo(_ bid: Int, lat: Double? = nil, lng: Double? = nil) -> APIRequest {
        var q = ["compact": "enhanced", "dist_pref": "m", "radius": "10"]
        if let lat, let lng { q["lat"] = String(format: "%.5f", lat); q["lng"] = String(format: "%.5f", lng) }
        return APIRequest(path: "/v4/beer/info/\(bid)", query: q)
    }

    /// Which subset of a beer's check-ins `GET /v4/beer/checkins/{bid}` returns.
    enum BeerCheckinFilter: String, Equatable, Sendable {
        /// Friends' check-ins of the beer (`type=friends`).
        case friends = "friends"
        /// Only the signed-in user's own check-ins of the beer (`type=filter`), matching what the
        /// official app sends when opening the "You" check-ins feed; verified live on 2026-12-09.
        case you = "filter"
    }

    /// Recent checkins of a beer, newest first, paged with `max_id`. Pass `filter: nil` for
    /// everyone's public check-ins, `.friends` for friends' (`type=friends`), or `.you` for only
    /// the signed-in user's own check-ins (`type=filter`, verified live on 2026-12-09: returns
    /// standard `pagination` + `checkins` and stops with empty `max_id` or `pagination: null`).
    static func beerCheckins(_ bid: Int, filter: BeerCheckinFilter? = nil, maxId: Int? = nil, limit: Int = 25) -> APIRequest {
        var q = ["limit": "\(limit)"]
        if let filter { q["type"] = filter.rawValue }
        if let maxId { q["max_id"] = "\(maxId)" }
        return APIRequest(path: "/v4/beer/checkins/\(bid)", query: q)
    }

    /// A brewery in full; `collaborations` and the location are as the docs show the app sending.
    static func breweryInfo(_ id: Int) -> APIRequest {
        APIRequest(path: "/v4/brewery/info/\(id)", query: ["collaborations": "true", "dist_pref": "m", "radius": "10"])
    }

    /// A brewery's beers, with optional search, "haven't had" filter, sort key, and style id
    /// (`type_id`). The docs capture the filter parameters but no paging; `offset` is the public
    /// API's parameter for it and is assumed to work here.
    static func breweryBeers(
        _ id: Int,
        offset: Int = 0,
        query: String = "",
        hasNotHadBefore: Bool = false,
        sort: String = "most_popular",
        styleId: Int? = nil,
        showAllBeers: Bool = false
    ) -> APIRequest {
        var q = [
            "hasNotHadBefore": hasNotHadBefore ? "true" : "false",
            "q": query,
            "showAllBeers": showAllBeers ? "true" : "false",
            "sort": sort,
            "styles": "true",
            "type_id": styleId.map(String.init) ?? "",
        ]
        if offset > 0 { q["offset"] = "\(offset)" }
        return APIRequest(path: "/v4/brewery/beer_list/\(id)", query: q)
    }

    /// A brewery's recent checkins by everyone, newest first.
    static func breweryCheckins(_ id: Int, maxId: Int? = nil, limit: Int = 25) -> APIRequest {
        var q = ["limit": "\(limit)"]
        if let maxId { q["max_id"] = "\(maxId)" }
        return APIRequest(path: "/v4/brewery/checkins/\(id)", query: q)
    }

    /// The signed-in user's level on each of these badges (`badge_ids[n]`: the `badge_id`, not the
    /// `user_badge_id`).
    static func badgeStatus(_ badgeIds: [Int]) -> APIRequest {
        var q: [String: String] = [:]
        for (i, id) in badgeIds.enumerated() { q["badge_ids[\(i)]"] = "\(id)" }
        return APIRequest(path: "/v5/badges/status", query: q)
    }

    /// A page of the signed-in user's friends who have a badge (`badge_id`), highest level first.
    /// The docs show the app paging 15 at a time and always sending `q` empty.
    static func friendsBadges(_ badgeId: Int, offset: Int = 0, limit: Int = 15) -> APIRequest {
        var q = ["limit": "\(limit)", "q": "", "sort": "level"]
        if offset > 0 { q["offset"] = "\(offset)" }
        return APIRequest(path: "/v4/badges/friends_badges/\(badgeId)", query: q)
    }

    static let servingTypes = APIRequest(path: "/v4/checkin/serving_types")

    /// The flavour tags people have given a beer most, most used first, with their counts.
    static func beerFlavorProfile(_ bid: Int) -> APIRequest {
        APIRequest(path: "/v4/beer/flavor_profile/\(bid)")
    }

    /// Every flavour tag a checkin can have (about 340), alphabetically. A POST with no fields,
    /// as the official app sends it, though it only reads.
    static let flavorTags = APIRequest(method: .post, path: "/v4/checkin/flavor_profiles", form: [:])


    static func friends(offset: Int = 0, limit: Int = FriendPager.pageSize) -> APIRequest {
        APIRequest(path: "/v4/user/friends", query: ["limit": "\(limit)", "offset": "\(offset)"])
    }

    /// Sends a friend request to a user by id. A POST with no fields. Accounts you follow rather
    /// than befriend (breweries) answer with `request_type: "follow"`. Tried live on 2026-11-18
    /// against a private account that wasn't a friend: `request_type: "request"`,
    /// `friendship_type: "friend"`, and from then on the target's `relationship` reads
    /// `pending_them` (`pending_you` from their side) until they accept.
    static func sendFriendRequest(_ uid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/friend/request/\(uid)", form: [:])
    }

    /// Removes a friend by id, from both sides. Not in the API docs: found by probing on
    /// 2026-11-18 with the old public API's name. A POST with no fields (the first guess; GET was
    /// never tried) answers HTTP 200 `{"meta":{"code":200},"response":{"result":"success"}}`.
    /// Afterwards the person's `relationship` is `none` and `/v4/user/friends` no longer lists
    /// them.
    static func removeFriend(_ uid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/friend/remove/\(uid)", form: [:])
    }

    /// Accepts the incoming friend request from a user, by id (the `uid` in an item of
    /// `GET /v4/user/pending`). Not in the API docs: found by probing on 2026-11-18. A POST with
    /// no fields (the first guess; GET was never tried) answers HTTP 200 with `result: "success"`,
    /// `request_type: "accept"`, `friendship_type: "friend"` and the `target_user`. Afterwards
    /// both sides' `relationship` is `friends`. It also works after a reject (see
    /// `rejectFriendRequest`), though the request is no longer in `/v4/user/pending`.
    static func acceptFriendRequest(_ uid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/friend/accept/\(uid)", form: [:])
    }

    /// Rejects the incoming friend request from a user, by id. Tried live on 2026-11-19 (a POST
    /// with no fields): HTTP 200 `{"result":"success","request_type":"reject",
    /// "friendship_type":"friend","target_user":{…}}`. It is a silent decline: the request leaves
    /// the receiver's `/v4/user/pending` and the receiver then sees the sender's `relationship`
    /// as `ignore`; the sender still sees `pending_them` and can't send another request (HTTP
    /// 500, `invalid_param`, "This request is pending the user's approval."). The receiver can
    /// still `acceptFriendRequest` later.
    static func rejectFriendRequest(_ uid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/friend/reject/\(uid)", form: [:])
    }

    /// Toggles blocking a user by id (`method` in the response is `"block"` or `"unblock"`).
    /// Blocking also unfriends them on the server.
    static func toggleBlockUser(_ uid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/account/block", form: ["target_id": "\(uid)"])
    }

    /// Mutes a friend so their checkins are hidden from the friend feed. `days` is the duration
    /// in days (`1`, `7`), or `0` to mute indefinitely. Only friends can be muted.
    static func muteUser(_ uid: Int, days: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/user/mute/\(uid)", form: ["period_of_time": "\(days)"])
    }

    /// Unmutes a previously muted friend.
    static func unmuteUser(_ uid: Int) -> APIRequest {
        APIRequest(method: .post, path: "/v4/user/unmute/\(uid)", form: [:])
    }

    /// Users the signed-in account has blocked. Verified live on 2026-11-21: returns
    /// `{count, items}` where each item has `created_at` and `user`.
    static let blockedUsers = APIRequest(path: "/v4/user/blockusers")

    /// Friends the signed-in account has muted (`GET /v4/user/muteusers`): returns `{count, items}`
    /// with `created_at`, `expire_date`, `mute_forever`, `period_of_time`, and `user`.
    static let mutedUsers = APIRequest(path: "/v4/user/muteusers")

    /// The signed-in user's incoming friend requests (not the ones they sent): `count` and
    /// `items`, each `created_at` and a `user` (`uid` is what accept and reject take). Checked
    /// live on 2026-11-19. Nothing in the docs about paging; the test accounts never had more
    /// than one.
    static let pendingFriendRequests = APIRequest(path: "/v4/user/pending")

    static let recentlyTagged = APIRequest(path: "/v4/user/recently_tagged", query: ["friendTaggingLimit": "20"])

    static let userSettings = APIRequest(path: "/v4/account/usersettings")

    /// Changes one setting. `name` is the form field: `account_private`, `is_search`,
    /// `oc_privacy` or `public_toasts`.
    static func updateSetting(_ name: String, _ on: Bool) -> APIRequest {
        APIRequest(method: .post, path: "/v4/account/updatesettings", form: [name: on ? "1" : "0"])
    }

    static func setRatingBump(_ on: Bool) -> APIRequest {
        APIRequest(method: .post, path: "/v4/account/toggle_rating_bump", form: ["rating_bump": on ? "1" : "0"])
    }

    static func setRetroactiveBadges(_ on: Bool) -> APIRequest {
        APIRequest(method: .post, path: "/v4/account/retroactive_badges", form: ["is_retro": on ? "1" : "0"])
    }

    static let parentStyleOptOuts = APIRequest(path: "/v4/account/user_parent_style_opt_outs", query: ["mode": "v2"])

    static func setParentStyle(_ id: Int, enabled: Bool) -> APIRequest {
        APIRequest(method: .post, path: "/v4/account/update_parent_style_opt_outs",
                   form: ["parent_id": "\(id)", "is_enabled": enabled ? "true" : "false"])
    }

    /// `purchaseFoursquareId` is where the beer was bought, which can be set without a venue. It
    /// has to be a Foursquare id: Untappd doesn't reject an Untappd venue id there, but saves
    /// some unrelated place instead.
    static func checkin(beer: Int, foursquareId: String?, lat: Double?, lng: Double?,
                        rating: Double, shout: String, containerId: Int? = nil, taggedUserIds: [Int] = [],
                        purchaseFoursquareId: String? = nil, flavorIds: [Int] = [],
                        isPhoto: Bool = false) -> APIRequest {
        let tz = TimeZone.current
        // No `created_at`: Untappd seems to treat a checkin that gives its own time as backdated
        // and keeps it out of every friend feed (`checkin/recent`), even when the time is now.
        // Without it the server uses the current time. No `request_id` either: the official app
        // sends a MongoDB ObjectId, but Untappd doesn't need one (Metabeer never sends it).
        var form = [
            "bid": "\(beer)",
            "rating": rating > 0 ? String(format: "%.2f", rating) : "0",
            "shout": shout,
            "gmt_offset": gmtOffsetString(for: tz),
            "timezone": tz.identifier,
            "platform": "android",
            "app_theme": "light",
            "is_photo": isPhoto ? "true" : "false",
            "photo_file_ext": "jpg",
            // Format not captured (the one sample was empty); comma-separated user ids is a guess.
            "checkin_tags": taggedUserIds.map(String.init).joined(separator: ","),
            // Tag ids; the one captured sample had a single id. Comma-separated, like `checkin_tags`.
            "flavor_profiles": flavorIds.map(String.init).joined(separator: ","),
        ]
        if let foursquareId { form["foursquare_id"] = foursquareId }
        if let purchaseFoursquareId { form["purchase_foursquare_id"] = purchaseFoursquareId }
        if let containerId { form["container_id"] = "\(containerId)" }
        if let lat, let lng {
            form["geolat"] = String(format: "%.6f", lat)
            form["geolng"] = String(format: "%.6f", lng)
        }
        return APIRequest(method: .post, path: "/v4/checkin/add", form: form)
    }

    // MARK: - Global Top Lists

    /// Globally top-rated beers (`GET /v4/beer/top_rated`). Verified live on 2026-11-22:
    /// - `styles=true` and `countries=true` return the full style (~1,450) and country (~223)
    ///   filter lists alongside `beers`; pass them only until cached locally.
    /// - `type_id` filters by numeric style id; `country_id` filters by numeric country id;
    ///   `in_production=true` limits to beers currently in production.
    static func topRatedBeers(
        styleId: Int? = nil,
        countryId: Int? = nil,
        inProduction: Bool = false,
        includeStyles: Bool = false,
        includeCountries: Bool = false
    ) -> APIRequest {
        var q: [String: String] = [:]
        if includeStyles { q["styles"] = "true" }
        if includeCountries { q["countries"] = "true" }
        if let styleId { q["type_id"] = "\(styleId)" }
        if let countryId { q["country_id"] = "\(countryId)" }
        if inProduction { q["in_production"] = "true" }
        return APIRequest(path: "/v4/beer/top_rated", query: q)
    }

    /// Globally top-rated breweries (`GET /v4/brewery/top_rated`). Verified live on 2026-11-22:
    /// - `countries=true` includes the country filter list; `brewery_types` (16 types) is returned
    ///   in the response.
    /// - `brewery_type` MUST be the numeric `brewery_type_id` as a string (e.g. `"2"`); sending a
    ///   slug such as `"micro_brewery"` causes HTTP 500.
    static func topRatedBreweries(
        countryId: Int? = nil,
        breweryTypeId: Int? = nil,
        includeCountries: Bool = false
    ) -> APIRequest {
        var q: [String: String] = [:]
        if includeCountries { q["countries"] = "true" }
        if let countryId { q["country_id"] = "\(countryId)" }
        if let breweryTypeId { q["brewery_type"] = "\(breweryTypeId)" }
        return APIRequest(path: "/v4/brewery/top_rated", query: q)
    }

    /// Globally trending craft (`micro`) and macro (`macro`) beers (`GET /v4/beer/trending`).
    /// Verified live on 2026-11-22: omitting `type=local` returns global trending lists.
    static let trendingBeersGlobal = APIRequest(path: "/v4/beer/trending")

    /// Globally trending venues (`GET /v4/venue/trending?type=global`).
    /// Verified live on 2026-11-22: returns `items` with `total_users`, `your_count`, and `venue`.
    static let trendingVenuesGlobal = APIRequest(path: "/v4/venue/trending", query: ["type": "global"])
}

enum UntappdWebURL {
    /// Opens Untappd's web form for flagging a checkin.
    static func flagCheckin(_ checkinID: Int) -> URL? {
        URL(string: "https://untappd.com/checkin/flag/\(checkinID)")
    }

    /// Opens Untappd's web form for reporting a user.
    static func reportUser(_ username: String) -> URL? {
        var comps = URLComponents(string: "https://untappd.com/report/user")
        comps?.queryItems = [URLQueryItem(name: "username", value: username)]
        return comps?.url
    }
}

enum DeviceID {
    static var value: String {
        let key = "device_udid"
        if let v = UserDefaults.standard.string(forKey: key) { return v }
        let v = (UIDevice.current.identifierForVendor ?? UUID()).uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(v, forKey: key)
        return v
    }
}

