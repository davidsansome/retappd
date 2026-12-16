import Foundation
import CoreLocation

// MARK: - Envelope

struct Meta: Decodable {
    var code: Int
    var errorDetail: String?
    var errorType: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        code = c.int("code") ?? 0
        errorDetail = c.text("error_detail")
        errorType = c.text("error_type")
    }
}

struct Envelope<T: Decodable>: Decodable {
    var meta: Meta?
    var response: T?
    /// The account's unread counts, which every response carries.
    var notifications: UnreadCounts?

    private enum Keys: String, CodingKey { case meta, response, notifications }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        meta = try? c.decodeIfPresent(Meta.self, forKey: .meta)
        response = try c.decodeIfPresent(T.self, forKey: .response)
        notifications = try? c.decodeIfPresent(UnreadCounts.self, forKey: .notifications)
    }
}

/// `notifications.unread_count` in every response's envelope (see "Response Envelope" in the API
/// docs). Reading `GET /v4/notifications` resets `comments`, `toasts` and `others`; `friends` is
/// the number of pending friend requests and stays until they're answered.
struct UnreadCounts: Decodable, Equatable {
    var comments = 0
    var toasts = 0
    var friends = 0
    var others = 0

    /// Unread activity on checkins (not friend requests).
    var activity: Int { comments + toasts + others }

    init(comments: Int = 0, toasts: Int = 0, friends: Int = 0, others: Int = 0) {
        self.comments = comments
        self.toasts = toasts
        self.friends = friends
        self.others = others
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let n = c.nested("unread_count") else { throw APIError.decoding }
        comments = n.int("comments") ?? 0
        toasts = n.int("toasts") ?? 0
        friends = n.int("friends") ?? 0
        others = n.int("others") ?? 0
    }
}

// MARK: - Users

struct User: Decodable, Hashable, Identifiable {
    var id: Int
    var userName: String
    var firstName: String?
    var lastName: String?
    var avatar: URL?
    var relationship: String?

    static func displayName(firstName: String?, lastName: String?, userName: String) -> String {
        let full = [firstName, lastName].compactMap { $0 }.joined(separator: " ")
        return full.isEmpty ? userName : full
    }
    var displayName: String { Self.displayName(firstName: firstName, lastName: lastName, userName: userName) }
    /// First name plus last initial ("Jamie Curtis" → "Jamie C"), for space-constrained places.
    var shortName: String {
        let first = firstName?.trimmingCharacters(in: .whitespaces) ?? ""
        let last = lastName?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !first.isEmpty else { return displayName }
        guard let initial = last.first else { return first }
        return "\(first) \(initial)"
    }
    var isFriend: Bool { relationship == "friends" }

    init(id: Int, userName: String, firstName: String?, lastName: String?, avatar: URL?, relationship: String? = nil) {
        self.id = id
        self.userName = userName
        self.firstName = firstName
        self.lastName = lastName
        self.avatar = avatar
        self.relationship = relationship
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.int("uid") ?? c.int("id") ?? 0
        userName = c.string("user_name") ?? ""
        firstName = c.text("first_name")
        lastName = c.text("last_name")
        avatar = c.url("user_avatar")
        relationship = c.text("relationship")
    }

    /// Keeps users whose username, first name, last name or full name contains every word of
    /// `query` (ignoring case, accents and a leading "@"). An empty query keeps everyone.
    static func filter(_ users: [User], matching query: String) -> [User] {
        let words = queryWords(query)
        guard !words.isEmpty else { return users }
        return users.filter { $0.matches(words: words) }
    }

    /// Orders friends (and the signed-in user) first, keeping everyone else after, while preserving
    /// relative order within each group.
    static func sortedFriendsFirst(_ users: [User], friendIDs: Set<Int> = [], selfID: Int? = nil) -> [User] {
        func isPreferred(_ u: User) -> Bool {
            u.isFriend || u.relationship == "self" || (selfID != nil && u.id == selfID) || friendIDs.contains(u.id)
        }
        return users.filter(isPreferred) + users.filter { !isPreferred($0) }
    }

    static func queryWords(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { w in
            w.hasPrefix("@") && w.count > 1 ? String(w.dropFirst()) : String(w)
        }
    }

    func matches(words: [String]) -> Bool {
        let haystack = [userName, firstName, lastName, displayName]
            .compactMap { $0 }.joined(separator: " ")
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

// MARK: - Beers & breweries

struct BeerRef: Decodable, Hashable {
    var bid: Int
    var name: String
    var label: URL?
    var labelHD: URL?
    var style: String?
    var abv: Double?
    var hasHad: Bool?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        bid = c.int("bid") ?? 0
        name = c.string("beer_name") ?? ""
        label = c.url("beer_label")
        labelHD = c.url("beer_label_hd")
        style = c.text("beer_style")
        abv = c.double("beer_abv")
        hasHad = c.bool("has_had")
    }
}

struct BreweryRef: Decodable, Hashable {
    var id: Int
    var name: String
    var label: URL?
    var country: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.int("brewery_id") ?? 0
        name = c.string("brewery_name") ?? ""
        label = c.url("brewery_label")
        country = c.text("country_name")
    }
}

/// A compact beer record shared by search, menus, the local index and the check-in sheet.
struct BeerLite: Codable, Hashable, Identifiable {
    var bid: Int
    var name: String
    var brewery: String
    var style: String?
    var abv: Double?
    var label: URL?
    var rating: Double?
    var ratingCount: Int?
    var popularity: Int?
    var hasHad: Bool?
    /// The brewery's logo, shown when the beer has no label of its own.
    var breweryLabel: URL? = nil
    /// The brewery's Untappd id, when the source gave it (menus don't), so its name can link to
    /// the brewery's page.
    var breweryId: Int? = nil

    var id: Int { bid }
}

extension BeerLite {
    init(beer: BeerRef, brewery: BreweryRef?) {
        self.init(bid: beer.bid, name: beer.name, brewery: brewery?.name ?? "", style: beer.style,
                  abv: beer.abv, label: beer.label, hasHad: beer.hasHad, breweryLabel: brewery?.label,
                  breweryId: brewery.flatMap { $0.id > 0 ? $0.id : nil })
    }
}

// MARK: - Barcodes

/// `/v4/beer/checkbarcodemultiple`: the beers Untappd's users have given a barcode. The app
/// gets `items` (a plain list) and `unverified` (`{enabled, count, items}`); metabeer-v2 has also
/// seen a `verified` block. Each may be a list or a `{count, items}` wrapper. Verified beers and
/// `items` come before unverified ones, without duplicates.
struct BarcodeMatches: Decodable {
    var beers: [BeerLite]

    private struct Item: Decodable {
        var beer: BeerLite?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            guard let beer = c.obj("beer", BeerRef.self), beer.bid != 0 else { beer = nil; return }
            // The brewery is usually beside the beer, but some endpoints nest it inside.
            let b = c.nested("beer")
            let brewery = c.obj("brewery", BreweryRef.self) ?? b?.obj("brewery", BreweryRef.self)
            var lite = BeerLite(beer: beer, brewery: brewery)
            lite.rating = b?.double("rating_score")
            lite.ratingCount = b?.int("rating_count")
            self.beer = lite
        }
    }

    init(beers: [BeerLite]) { self.beers = beers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        func block(_ key: String) -> [Item] {
            let list: [Item] = c.list(key)
            return list.isEmpty ? c.items(key) : list
        }
        var seen = Set<Int>()
        beers = (block("verified") + block("items") + block("unverified"))
            .compactMap(\.beer)
            .filter { seen.insert($0.bid).inserted }
    }
}

// MARK: - Venues

struct Venue: Codable, Hashable, Identifiable {
    /// Untappd venue id. Missing for Foursquare-only search results.
    var venueId: Int?
    var foursquareId: String?
    var name: String
    var category: String?
    var address: String?
    var city: String?
    var state: String?
    var lat: Double?
    var lng: Double?
    var isVerified: Bool
    var icon: URL?
    /// Distance in metres from wherever the containing query was made, if the API told us.
    var reportedDistance: Double?
    var isCustom: Bool = false
    /// Untappd's popularity score, from /venue/map. Not persisted.
    var popularity: Int?

    static let atHome = Venue(
        venueId: 9_917_985,
        foursquareId: "5e7b4d99c91df60008e8b168",
        name: "Untappd at Home",
        isVerified: false,
        isCustom: true
    )

    init(venueId: Int? = nil, foursquareId: String? = nil, name: String, category: String? = nil,
         address: String? = nil, city: String? = nil, state: String? = nil, lat: Double? = nil, lng: Double? = nil,
         isVerified: Bool = false, icon: URL? = nil, reportedDistance: Double? = nil, isCustom: Bool = false,
         popularity: Int? = nil) {
        self.venueId = venueId
        self.foursquareId = foursquareId
        self.name = name
        self.category = category
        self.address = address
        self.city = city
        self.state = state
        self.lat = lat
        self.lng = lng
        self.isVerified = isVerified
        self.icon = icon
        self.reportedDistance = reportedDistance
        self.isCustom = isCustom
        self.popularity = popularity
    }

    /// Whether a Foursquare result looks like somewhere that sells beer to take away. Untappd's
    /// nearby "retail" list is really every nearby place (hotels, offices…), so the shop picker
    /// lists these first.
    var looksLikeShop: Bool {
        guard let c = category?.lowercased() else { return false }
        return ["liquor", "bottle", "beer", "wine", "grocery", "supermarket", "convenience", "market", "brew",
                "deli", "off licen", "food and beverage", "retail", "warehouse", "department store", "gourmet"]
            .contains { c.contains($0) }
    }

    /// Whether a Foursquare-only result looks like somewhere you'd drink a beer.
    var looksLikeDrinkingPlace: Bool {
        guard let c = category?.lowercased() else { return false }
        return ["bar", "pub", "brew", "beer", "liquor", "bottle", "wine", "tavern", "hotel", "restaurant", "bistro",
                "café", "cafe", "club", "taproom", "lounge", "dining", "drinking", "food", "eatery", "inn"]
            .contains { c.contains($0) }
    }

    var id: String { venueId.map { "u\($0)" } ?? "f\(foursquareId ?? name)" }

    var coordinate: CLLocation? {
        guard let lat, let lng, lat != 0 || lng != 0 else { return nil }
        return CLLocation(latitude: lat, longitude: lng)
    }

    var subtitle: String {
        [category, address ?? city].compactMap { $0 }.joined(separator: " · ")
    }

    func distance(from loc: CLLocation?) -> Double? {
        guard let loc, let c = coordinate else { return nil }
        return c.distance(from: loc)
    }

    /// Fills in identifiers learned from another sighting of the same venue.
    mutating func merge(_ other: Venue) {
        venueId = venueId ?? other.venueId
        foursquareId = foursquareId ?? other.foursquareId
        category = category ?? other.category
        address = address ?? other.address
        city = city ?? other.city
        state = state ?? other.state
        lat = lat ?? other.lat
        lng = lng ?? other.lng
        icon = icon ?? other.icon
        isVerified = isVerified || other.isVerified
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        venueId = c.int("venue_id")
        name = c.string("venue_name") ?? ""
        guard venueId != nil || !name.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "empty venue"))
        }
        foursquareId = c.nested("foursquare")?.text("foursquare_id")
        let cats: [Category] = c.items("categories")
        category = c.text("primary_category") ?? c.text("primary_category_en")
            ?? (cats.first(where: \.isPrimary) ?? cats.first)?.name
        if let l = c.nested("location") {
            address = l.text("venue_address")
            city = l.text("venue_city")
            state = l.text("venue_state")
            lat = l.double("lat")
            lng = l.double("lng")
        }
        isVerified = c.bool("is_verified") ?? false
        icon = c.nested("venue_icon")?.url("md")
        // Distances from /venue/around are in km when dist_pref=m.
        reportedDistance = c.double("distance").map { $0 * 1000 }
        isCustom = c.bool("is_custom_venue") ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.encodeIfPresent(venueId, forKey: AnyKey("venue_id"))
        try c.encode(name, forKey: AnyKey("venue_name"))
        try c.encodeIfPresent(category, forKey: AnyKey("primary_category"))
        try c.encode(isVerified, forKey: AnyKey("is_verified"))
        try c.encode(isCustom, forKey: AnyKey("is_custom_venue"))
        var l = c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("location"))
        try l.encodeIfPresent(address, forKey: AnyKey("venue_address"))
        try l.encodeIfPresent(city, forKey: AnyKey("venue_city"))
        try l.encodeIfPresent(state, forKey: AnyKey("venue_state"))
        try l.encodeIfPresent(lat, forKey: AnyKey("lat"))
        try l.encodeIfPresent(lng, forKey: AnyKey("lng"))
        if let foursquareId {
            var f = c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("foursquare"))
            try f.encode(foursquareId, forKey: AnyKey("foursquare_id"))
        }
        if let icon {
            var i = c.nestedContainer(keyedBy: AnyKey.self, forKey: AnyKey("venue_icon"))
            try i.encode(icon.absoluteString, forKey: AnyKey("md"))
        }
    }

    private struct Category: Decodable {
        var name: String?
        var isPrimary: Bool
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            name = c.text("category_name") ?? c.text("category_name_en")
            isPrimary = c.bool("is_primary") ?? false
        }
    }
}

// MARK: - Checkins

struct Checkin: Decodable, Hashable, Identifiable {
    var id: Int
    var createdAt: Date?
    var rating: Double?
    var comment: String?
    var user: User?
    var beer: BeerRef?
    var brewery: BreweryRef?
    var venue: Venue?
    /// Where the beer was bought (`retail_venue`, "Purchased at" in the official app); nil if none.
    var retailVenue: Venue?
    /// Whether the response had a `retail_venue` key at all, so a nil `retailVenue` means "none"
    /// rather than "not told". Editing a checkin clears its shop unless it's sent back.
    var retailVenueKnown: Bool
    var toastCount: Int
    var toasters: [User]
    var youToasted: Bool
    var commentCount: Int
    var photo: Photo?
    var taggedFriends: [User]
    /// Whether the response had a `friend_tags` key at all, so an empty `taggedFriends` means
    /// "none" rather than "not told". Editing a checkin clears its tagged friends unless sent back.
    var friendTagsKnown: Bool
    var comments: [Comment]
    var flavors: [String]
    /// Flavour tags with their Untappd `tag_id`s, used when editing a checkin.
    var flavorTags: [FlavorTag]
    /// Whether the response had a `flavor_profile` key at all, so empty `flavors` means "none"
    /// rather than "not told". Editing a checkin clears its flavours unless sent back.
    var flavorProfileKnown: Bool
    var badges: [Badge]
    var servingType: String?
    var servingTypeId: Int?

    struct Photo: Hashable {
        var small: URL?
        var medium: URL?
        var large: URL?
    }

    struct Comment: Decodable, Hashable, Identifiable {
        var id: Int
        var user: User?
        var text: String
        var createdAt: Date?
        /// Whether the signed-in user may delete this comment (`comment_owner`).
        var canDelete: Bool?
        /// Whether the signed-in user may edit this comment (`comment_editor`).
        var canEdit: Bool?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = c.int("comment_id") ?? 0
            user = c.obj("user")
            text = c.string("comment") ?? ""
            createdAt = UntappdDate.parse(c.string("created_at"))
            canDelete = c.bool("comment_owner")
            canEdit = c.bool("comment_editor")
        }
    }

    struct Badge: Decodable, Hashable, Identifiable {
        /// `user_badge_id` (this user's copy of the badge) when there is one, else `badge_id`.
        var id: Int
        /// The badge itself, which `/v5/badges/status` takes. `user_badge_id` is the user's award.
        var badgeId: Int?
        var userBadgeId: Int?
        var name: String
        /// `badge_description`; the docs show it on `local_badges` entries, and not every check-in
        /// carries it.
        var description: String?
        var image: URL?
        /// The `lg` size of `badge_image`, when there is one.
        var largeImage: URL?

        init(id: Int, badgeId: Int?, userBadgeId: Int? = nil, name: String, description: String? = nil,
             image: URL? = nil, largeImage: URL? = nil) {
            self.id = id
            self.badgeId = badgeId
            self.userBadgeId = userBadgeId
            self.name = name
            self.description = description
            self.image = image
            self.largeImage = largeImage
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            badgeId = c.int("badge_id")
            userBadgeId = c.int("user_badge_id")
            id = userBadgeId ?? badgeId ?? 0
            name = c.string("badge_name") ?? ""
            description = c.text("badge_description")
            let img = c.nested("badge_image")
            image = img?.url("md") ?? img?.url("sm")
            largeImage = img?.url("lg")
        }
    }

    var beerLite: BeerLite? { beer.map { BeerLite(beer: $0, brewery: brewery) } }

    /// Optimistically toggles the signed-in user's toast on this checkin.
    mutating func applyToastToggle(me: User?) {
        youToasted.toggle()
        toastCount = max(0, toastCount + (youToasted ? 1 : -1))
        if let me {
            toasters.removeAll { $0.id == me.id }
            if youToasted { toasters.append(me) }
        }
    }

    /// Restores toast state after a failed toggle without clobbering other fields.
    mutating func revertToast(toasted: Bool, count: Int, toasters: [User]) {
        youToasted = toasted
        toastCount = count
        self.toasters = toasters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let id = c.int("checkin_id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no checkin_id"))
        }
        self.id = id
        createdAt = UntappdDate.parse(c.string("created_at"))
        rating = c.double("rating_score").flatMap { $0 > 0 ? $0 : nil }
        comment = c.text("checkin_comment")
        user = c.obj("user")
        beer = c.obj("beer")
        brewery = c.obj("brewery")
        venue = c.obj("venue")  // `[]` when there's no venue; obj() returns nil.
        retailVenue = c.obj("retail_venue")  // also `[]` when there's none
        retailVenueKnown = c.contains(AnyKey("retail_venue"))

        let toasts = c.nested("toasts")
        toastCount = toasts?.int("total_count") ?? toasts?.int("count") ?? 0
        youToasted = toasts?.bool("auth_toast") ?? false
        toasters = (toasts?.list("items", ToastItem.self) ?? []).compactMap(\.user)

        commentCount = c.nested("comments")?.int("total_count") ?? 0

        photo = c.items("media", MediaItem.self).first?.photo
        taggedFriends = c.items("friend_tags", TagItem.self).compactMap(\.user)
        friendTagsKnown = c.contains(AnyKey("friend_tags"))
        comments = c.items("comments")
        flavorTags = c.items("flavor_profile", FlavorTag.self)
        flavors = c.items("flavor_profile", Flavor.self).compactMap(\.name)
        flavorProfileKnown = c.contains(AnyKey("flavor_profile"))
        badges = c.items("badges")
        // Accept serving-type objects, arrays or plain strings.
        let serving = c.obj("serving_types", Flavor.self)
            ?? c.items("serving_types", Flavor.self).first
            ?? c.list("serving_types", Flavor.self).first
            ?? c.obj("serving_type", Flavor.self)
            ?? c.items("serving_type", Flavor.self).first
            ?? c.list("serving_type", Flavor.self).first
        servingType = serving?.name
        servingTypeId = serving?.id
    }

    private struct Flavor: Decodable {
        var id: Int?
        var name: String?
        init(from decoder: Decoder) throws {
            if let s = (try? decoder.singleValueContainer().decode(String.self))?
                .trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                name = s
                return
            }
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = c.int("container_id")
            name = c.text("tag_name") ?? c.text("container_name") ?? c.text("serving_type")
                ?? c.text("serving_name") ?? c.text("serving_type_name") ?? c.text("type_name") ?? c.text("name")
        }
    }

    private struct ToastItem: Decodable { var user: User? }
    private struct TagItem: Decodable { var user: User? }
    private struct MediaItem: Decodable {
        var photo: Photo?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            guard let p = c.nested("photo") else { photo = nil; return }
            photo = Photo(small: p.url("photo_img_sm"), medium: p.url("photo_img_md"), large: p.url("photo_img_lg") ?? p.url("photo_img_og"))
        }
    }
}

struct CheckinView: Decodable {
    var checkin: Checkin?
}

/// The response to adding or deleting a comment: the checkin's comments afterwards.
struct CommentList: Decodable {
    var comments: [Checkin.Comment]
    var totalCount: Int

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        comments = c.items("comments")
        totalCount = c.nested("comments")?.int("total_count") ?? comments.count
    }
}

/// The response to editing a comment.
struct EditedComment: Decodable {
    var comment: Checkin.Comment?
}

struct ServingType: Decodable, Hashable, Identifiable {
    var id: Int
    var name: String
    var position: Int

    init(id: Int, name: String, position: Int) {
        self.id = id
        self.name = name
        self.position = position
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let id = c.int("container_id") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no container_id"))
        }
        self.id = id
        name = c.string("container_name") ?? ""
        position = c.int("container_position") ?? id
    }
}

extension ServingType {
    // `/v4/checkin/serving_types` only ever returns beer's twelve (ids 1–12): it ignored every
    // parameter tried in Nov 2026 (`bid`, `beer_id`, `parent_style_id`, `type`, `drink_type`,
    // `category`, `is_beer`, a path id), so the official app must carry other drinks' lists
    // itself. These lists follow the order the official app shows. Ids above 12 come from real
    // check-ins (`/v4/beer/checkins/<bid>`); none has been verified by posting a check-in.

    /// A spirit's serving styles, as the official app lists a whisky's. Neat, Rocks, Cocktail,
    /// Mixer and Shot were by far the most used in 350 spirit check-ins.
    static let spirits: [ServingType] = [
        ServingType(id: 16, name: "Neat", position: 1),
        ServingType(id: 8, name: "Taster", position: 2),
        ServingType(id: 17, name: "Rocks", position: 3),
        ServingType(id: 13, name: "Cocktail", position: 4),
        ServingType(id: 18, name: "Mixer", position: 5),
        ServingType(id: 19, name: "Shot", position: 6),
    ]

    /// A wine's serving styles, as the official app lists them, minus Spritz and Frozen, whose
    /// ids haven't turned up in any check-in yet. Bottle is beer's id 2 (Untappd draws it as a
    /// wine bottle for wine).
    static let wines: [ServingType] = [
        ServingType(id: 2, name: "Bottle", position: 1),
        ServingType(id: 8, name: "Taster", position: 2),
        ServingType(id: 3, name: "Draft", position: 3),
        ServingType(id: 1, name: "Can", position: 4),
        ServingType(id: 12, name: "Box", position: 5),
        ServingType(id: 13, name: "Cocktail", position: 6),
        // TODO: the official app also offers Spritz and Frozen after Cocktail, in that order.
        // Their ids are unknown: none of ~620 wine check-ins read in Nov 2026 used them (ids
        // 14, 15 and 20+ never appeared). To find them, check a wine in as Spritz or Frozen in
        // the official app and read that check-in's `serving_types.container_id`.
    ]

    /// Whether a drink's style starts with `kind` as a whole word: "Spirit - Whiskey - Scotch"
    /// is a spirit (Untappd's parent style 85), "Wine - Champagne Blend" a wine (87), but a
    /// beer style starting "Spirited" is neither.
    static func style(_ style: String?, isKind kind: String) -> Bool {
        guard let style else { return false }
        let s = style.trimmingCharacters(in: .whitespaces).lowercased()
        guard s.hasPrefix(kind) else { return false }
        return s.dropFirst(kind.count).first.map { !$0.isLetter } ?? true
    }

    static func isSpirit(style: String?) -> Bool { self.style(style, isKind: "spirit") }
    static func isWine(style: String?) -> Bool { self.style(style, isKind: "wine") }

    /// The serving styles to offer for a drink: a spirit's or a wine's own list, otherwise
    /// `beerTypes` (what `/v4/checkin/serving_types` returns), which cider, mead and the rest
    /// use too.
    static func choices(forStyle style: String?, beerTypes: [ServingType]) -> [ServingType] {
        if isSpirit(style: style) { return spirits }
        if isWine(style: style) { return wines }
        return beerTypes
    }
}

struct ServingTypes: Decodable {
    var items: [ServingType]
    init(from decoder: Decoder) throws {
        items = try decoder.container(keyedBy: AnyKey.self).list("items")
    }
}

/// A flavour tag ("Fruity", "Light Bodied") a checkin can be tagged with.
struct FlavorTag: Decodable, Hashable, Identifiable {
    var id: Int
    var name: String

    init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let id = c.int("tag_id"), let name = c.text("tag_name") else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no tag"))
        }
        self.id = id
        self.name = name
    }
}

/// `/v4/beer/flavor_profile/{bid}` (a beer's most-used tags, most used first) and
/// `/v4/checkin/flavor_profiles` (every tag, alphabetically) both list tags as `items`.
struct FlavorTagList: Decodable {
    var items: [FlavorTag]
    init(from decoder: Decoder) throws {
        items = try decoder.container(keyedBy: AnyKey.self).list("items")
    }
}

/// `/v4/user/friends` and `/v4/user/recently_tagged` both wrap users as `items[].user`.
struct UserList: Decodable {
    var users: [User]
    var found: Int?

    private struct Item: Decodable { var user: User? }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        users = c.list("items", Item.self).compactMap(\.user)
        found = c.int("found")
    }
}

/// One entry of `GET /v4/user/friends`: the friend plus when the friendship was made.
struct Friend: Decodable, Hashable, Identifiable {
    var user: User
    var location: String?
    /// When the friendship was made. The only recency field the endpoint has: the user objects
    /// carry no last-active or last-checkin time.
    var createdAt: Date?

    var id: Int { user.id }

    init(user: User, location: String? = nil, createdAt: Date? = nil) {
        self.user = user
        self.location = location
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let u: User = c.obj("user") else { throw APIError.decoding }
        user = u
        location = c.nested("user")?.text("location")
        createdAt = UntappdDate.parse(c.string("created_at"))
    }

    /// Newest friendships first; ones without a date last, then by name.
    static func sortedByRecent(_ friends: [Friend]) -> [Friend] {
        friends.sorted { a, b in
            switch (a.createdAt, b.createdAt) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                return a.user.displayName.localizedCaseInsensitiveCompare(b.user.displayName) == .orderedAscending
            }
        }
    }

    /// Keeps friends whose username, first name, last name or full name contains every word of
    /// `query` (ignoring case, accents and a leading "@"). An empty query keeps everyone.
    static func filter(_ friends: [Friend], matching query: String) -> [Friend] {
        let words = User.queryWords(query)
        guard !words.isEmpty else { return friends }
        return friends.filter { $0.user.matches(words: words) }
    }
}

/// A page of the friends list. `found` is the total, across pages.
struct FriendPage: Decodable {
    var friends: [Friend]
    var found: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        friends = c.list("items", Friend.self)
        found = c.int("found")
    }
}

/// `GET /v4/user/pending`: incoming friend requests. Each item has the same shape as a friends
/// entry (`created_at` is when they asked), so it decodes as a `Friend`.
struct PendingRequestList: Decodable {
    var requests: [Friend]

    init(requests: [Friend]) { self.requests = requests }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        requests = c.list("items", Friend.self)
    }
}

/// The reply to `POST /v4/friend/remove/{id}`: only `result: "success"`.
struct FriendActionResult: Decodable {
    var result: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        result = c.text("result")
    }
}

/// The reply to `POST /v4/friend/request/{id}` (and `friend/accept/{id}` and `friend/reject/{id}`,
/// which have the same shape; `request_type` is "accept" or "reject" for those).
struct FriendRequestResult: Decodable {
    var requestType: String?
    var friendshipType: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        requestType = c.text("request_type")
        friendshipType = c.text("friendship_type")
    }

    /// Brewery and other accounts that you follow rather than befriend answer "follow"; a person
    /// answers `request_type: "request"` (seen live, for a private account), a friend request
    /// awaiting their approval. Anything but "follow" is treated as a friend request.
    var isFollow: Bool { requestType == "follow" || friendshipType == "follow" }

    var confirmation: String { isFollow ? "Following" : "Friend request sent" }
}

struct CheckinPage: Decodable {
    var checkins: [Checkin]
    var nextMaxId: Int?
    /// Aggregate rating returned by beer check-in feeds (`rating.rating_score` / `rating.rating_count`),
    /// notably friends' average rating when `type=friends`.
    var ratingScore: Double?
    var ratingCount: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        checkins = c.items("checkins")
        nextMaxId = c.nested("pagination")?.int("max_id")
        let r = c.nested("rating")
        ratingScore = r?.double("rating_score").flatMap { $0 > 0 ? $0 : nil }
        ratingCount = r?.int("rating_count")
    }
}

// MARK: - Venue endpoints

struct VenueAround: Decodable {
    var lat: Double?
    var lng: Double?
    var recent: [Venue]
    var nearby: [Venue]
    /// For a search with `location`: what the server made of it. `placeFound` is false when
    /// `geocode` came back empty; both are nil when the response has no `geocode` (no `location`).
    var placeName: String?
    var placeFound: Bool?

    private struct Geocode: Decodable {
        var name: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            name = c.nested("metadata")?.text("formatted_address")
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        lat = c.nested("location")?.double("lat")
        lng = c.nested("location")?.double("lng")
        if let geocode = c.nested("location")?.obj("geocode", [Failable<Geocode>].self) {
            let places = geocode.compactMap(\.value)
            placeFound = !places.isEmpty
            placeName = places.first?.name
        }
        recent = c.items("recent")
        nearby = c.items("foursquare")
    }
}

struct VenueMap: Decodable {
    var centerLat: Double?
    var centerLng: Double?
    var venues: [Venue]

    private struct Item: Decodable {
        var venue: Venue?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            venue = c.obj("venue")
            venue?.popularity = c.int("popularity_score")
            if venue?.reportedDistance == nil { venue?.reportedDistance = c.double("distance").map { $0 * 1000 } }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        venues = c.items("venues", Item.self).compactMap(\.venue)
        if let b = c.nested("bounds"), let ne = b.obj("ne", [Double].self), let sw = b.obj("sw", [Double].self),
           ne.count == 2, sw.count == 2 {
            centerLat = (ne[0] + sw[0]) / 2
            centerLng = (ne[1] + sw[1]) / 2
        }
    }
}

struct VenueInfo: Decodable {
    var venue: Venue?
    /// Beers currently listed at the venue, with tap numbers where the venue sets them.
    var onTap: [TapItem]
    var stats: Stats?
    var country: String?
    /// The venue's own website (`contact.venue_url`), if it gave one.
    var website: URL?

    /// Checkin counts. Meanings are read from the field names and the official web page's
    /// "Total / Unique / Monthly / You" boxes; the API docs only capture the types.
    struct Stats: Decodable, Equatable {
        /// Every checkin here (`total_count`).
        var total: Int?
        /// People who've checked in here (`total_user_count`).
        var people: Int?
        /// The signed-in user's checkins here (`user_count`).
        var yours: Int?
        /// Checkins since the start of this calendar month (`monthly_count`).
        var thisMonth: Int?
        /// Checkins since the start of this calendar week (`weekly_count`): 6 against 529 for the
        /// month at a busy pub on a Monday (2026-11-16), so it isn't a rolling seven days.
        var thisWeek: Int?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            total = c.int("total_count")
            people = c.int("total_user_count")
            yours = c.int("user_count")
            thisMonth = c.int("monthly_count")
            thisWeek = c.int("weekly_count")
        }
    }

    struct TapItem: Decodable {
        var beer: BeerLite?
        var tapNumber: String?
        var addedAt: Date?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            tapNumber = c.text("tap_number").flatMap { $0 == "0" ? nil : $0 }  // "0" means unset
            addedAt = UntappdDate.parse(c.string("created_at"))
            if let b: BeerRef = c.obj("beer"), b.bid > 0 {
                beer = BeerLite(beer: b, brewery: c.obj("brewery"))
                beer?.rating = c.nested("beer")?.double("rating_score")
            }
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        let v = c.nested("venue")
        venue = c.obj("venue")
        onTap = v?.items("recently_added") ?? []
        stats = v?.obj("stats")
        country = v?.nested("location")?.text("venue_country")
        website = v?.nested("contact")?.text("venue_url").flatMap(Self.websiteURL)
    }

    /// A website as typed by the venue, with a scheme added when it's left off ("example.com").
    static func websiteURL(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()
        let withScheme: String
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            withScheme = t
        } else {
            let stripped = t.drop(while: { $0 == "/" })
            guard !stripped.isEmpty else { return nil }
            withScheme = "https://\(stripped)"
        }
        guard let url = URL(string: withScheme), url.host?.contains(".") == true else { return nil }
        return url
    }
}

struct MenuSections: Decodable {
    var sections: [Section]

    struct Section: Decodable, Identifiable {
        var id: Int
        var menuName: String?
        var name: String?
        var items: [Item]
        var totalCount: Int?
        var lastPage: Bool?

        /// True when the server has more items in this section than were returned in this response.
        var isTruncated: Bool {
            if lastPage == false { return true }
            if let totalCount, totalCount > items.count { return true }
            return false
        }

        /// Section heading, leaving out a menu name that's just the venue's name again.
        func title(venueName: String? = nil) -> String {
            let m = menuName == venueName ? nil : menuName
            switch (m, name) {
            case let (m?, n?) where m != n: return "\(m) · \(n)"
            case let (m, n): return n ?? m ?? "Menu"
            }
        }

        init(id: Int, menuName: String? = nil, name: String? = nil, items: [Item],
             totalCount: Int? = nil, lastPage: Bool? = nil) {
            self.id = id
            self.menuName = menuName
            self.name = name
            self.items = items
            self.totalCount = totalCount
            self.lastPage = lastPage
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = c.int("section_id") ?? 0
            menuName = c.text("menu_name")
            name = c.text("section_name")
            items = c.list("items")
            totalCount = c.int("total_count")
            lastPage = c.bool("last_page")
        }
    }

    struct Item: Decodable, Identifiable {
        var id: Int
        var beer: BeerLite?
        var tapNumber: String?
        var position: Int?

        /// The number shown on the venue's menu: its tap number, else its 1-based menu position.
        var menuNumber: String? { tapNumber ?? position.map { "\($0 + 1)" } }

        init(id: Int, beer: BeerLite?, tapNumber: String? = nil, position: Int? = nil) {
            self.id = id
            self.beer = beer
            self.tapNumber = tapNumber
            self.position = position
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = c.int("id") ?? 0
            tapNumber = c.text("tap_number").flatMap { $0 == "0" ? nil : $0 }
            position = c.int("position")
            if let bid = c.int("untappd_id"), bid > 0 {
                beer = BeerLite(
                    bid: bid,
                    name: c.text("name") ?? c.text("original_name") ?? "",
                    brewery: c.text("brewery") ?? c.text("original_brewery") ?? "",
                    style: c.text("style") ?? c.text("short_style"),
                    abv: c.double("abv"),
                    // Menu items' brewery logo field hasn't been captured, so they fall back
                    // straight to the placeholder.
                    label: c.url("label_image") ?? c.url("label_image_thumb"),
                    rating: c.double("rating"),
                    ratingCount: c.int("rating_count"),
                    hasHad: c.bool("has_had"))
            }
        }
    }

    init(sections: [Section]) {
        self.sections = sections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        sections = c.list("sections")
    }
}

/// `/v4/menus/filters`: available filter facets (styles, breweries, countries) for a venue's digital menu.
struct VenueMenuFilters: Decodable {
    var totalBeer: Int?
    var styles: [FilterOption]
    var breweries: [FilterOption]
    var countries: [FilterOption]

    struct FilterOption: Identifiable, Hashable, Sendable {
        var id: String { name }
        var name: String
        var count: Int
    }

    init(totalBeer: Int? = nil, styles: [FilterOption] = [], breweries: [FilterOption] = [], countries: [FilterOption] = []) {
        self.totalBeer = totalBeer
        self.styles = styles
        self.breweries = breweries
        self.countries = countries
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        totalBeer = c.int("total_beer")
        let f = c.nested("filters")
        styles = Self.decodeMap(f, key: "styles")
        breweries = Self.decodeMap(f, key: "breweries")
        countries = Self.decodeMap(f, key: "countries")
    }

    private static func decodeMap(_ container: KeyedDecodingContainer<AnyKey>?, key: String) -> [FilterOption] {
        guard let map = try? container?.decodeIfPresent([String: Int].self, forKey: AnyKey(key)) else { return [] }
        return map
            .filter { !$0.key.isEmpty && $0.value > 0 }
            .map { FilterOption(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Login & profile

struct XAuthResponse: Decodable {
    var accessToken: String?
    var username: String?
    var twoFactor: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        accessToken = c.text("access_token")
        username = c.text("username")
        twoFactor = c.bool("two_factor_enabled") ?? false
    }
}

struct UserInfo: Decodable {
    var user: Profile?

    struct Profile: Decodable {
        var id: Int
        var firstName: String?
        var lastName: String?
        var userName: String
        var displayName: String
        var avatar: URL?
        var avatarThumb: URL?
        var location: String?
        var totalCheckins: Int?
        var totalBeers: Int?
        var totalBadges: Int?
        var totalFriends: Int?
        /// The signed-in user's relationship to this person: "friends", "follow", "none", or while
        /// a request is open "pending_them" (you sent it) or "pending_you" (they did), or "ignore" when
        /// they asked and you rejected it.
        var relationship: String?
        /// "none" normally, or "blocked_you" when *you* have blocked this user (the API's name is inverted).
        var blockStatus: String?
        /// "unmute" normally, or "mute" while you have muted this friend.
        var muteStatus: String?

        var isBlocked: Bool { blockStatus == "blocked_you" }
        var isMuted: Bool { muteStatus == "mute" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            id = c.int("uid") ?? c.int("id") ?? 0
            relationship = c.text("relationship")
            blockStatus = c.text("block_status")
            muteStatus = c.text("mute_status")
            firstName = c.text("first_name")
            lastName = c.text("last_name")
            userName = c.string("user_name") ?? ""
            displayName = User.displayName(firstName: firstName, lastName: lastName, userName: userName)
            avatar = c.url("user_avatar_hd") ?? c.url("user_avatar")
            avatarThumb = c.url("user_avatar")
            location = c.text("location")
            let s = c.nested("stats")
            totalCheckins = s?.int("total_checkins")
            totalBeers = s?.int("total_beers")
            totalBadges = s?.int("total_badges")
            totalFriends = s?.int("total_friends")
        }
    }
}

/// Response from `POST /v4/account/block`, which toggles block state and returns `method: "block"`
/// or `"unblock"`.
struct BlockUserResult: Decodable {
    var method: String?
    var isBlocked: Bool { method == "block" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        method = c.text("method")
    }
}

/// Response from `GET /v4/user/blockusers`.
struct BlockedUsersResponse: Decodable {
    var items: [BlockedUser]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        items = c.list("items")
    }
}

struct BlockedUser: Decodable, Identifiable, Equatable {
    var id: Int { user.id }
    var user: User
    var createdAt: Date?

    init(user: User, createdAt: Date? = nil) {
        self.user = user
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let u = c.obj("user", User.self), u.id != 0 else { throw APIError.decoding }
        user = u
        createdAt = UntappdDate.parse(c.text("created_at"))
    }
}

/// Response from `GET /v4/user/muteusers`.
struct MutedUsersResponse: Decodable {
    var items: [MutedUser]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        items = c.list("items")
    }
}

struct MutedUser: Decodable, Identifiable, Equatable {
    var id: Int { user.id }
    var user: User
    var createdAt: Date?
    /// Non-nil only for timed mutes (the API sends the Unix epoch for `mute_forever: 1`).
    var expireDate: Date?
    var muteForever: Bool
    var periodOfTime: Int

    init(user: User, createdAt: Date? = nil, expireDate: Date? = nil, muteForever: Bool = true, periodOfTime: Int = 0) {
        self.user = user
        self.createdAt = createdAt
        self.expireDate = expireDate
        self.muteForever = muteForever
        self.periodOfTime = periodOfTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let u = c.obj("user", User.self), u.id != 0 else { throw APIError.decoding }
        user = u
        createdAt = UntappdDate.parse(c.text("created_at"))
        muteForever = c.bool("mute_forever") ?? (c.int("period_of_time") == 0)
        periodOfTime = c.int("period_of_time") ?? 0
        let rawExpire = UntappdDate.parse(c.text("expire_date"))
        expireDate = (!muteForever && (rawExpire?.timeIntervalSince1970 ?? 0) > 0) ? rawExpire : nil
    }
}

/// `/v4/user/stats?v2=true`: totals for one date range. There is no per-day series in it.
/// Field names are from `docs/openapi.yaml`; the schema types the averages as integers, so
/// they're read as numbers here in case a fraction turns up. `average_beer_distinct` is not
/// documented beyond its name, so it isn't used.
struct UserStatsResponse: Decodable {
    var stats: UserStats

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let s = c.obj("stats", UserStats.self) else { throw APIError.decoding }
        stats = s
    }
}

struct UserStats: Decodable {
    var distinctBeers: Int
    var totalCheckins: Int
    var averageCheckinsPerDay: Double
    var totalVenues: Int
    var newVenues: Int
    var newVenuesPercent: Int
    var newBeers: Int
    var newBeersPercent: Int
    var firstCheckinDate: Date?
    var topBeers: [TopBeer]

    struct TopBeer: Decodable, Identifiable {
        var beer: BeerLite
        var count: Int
        var id: Int { beer.bid }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            guard let b = c.obj("beer", BeerRef.self) else { throw APIError.decoding }
            beer = BeerLite(beer: b, brewery: c.obj("brewery", BreweryRef.self))
            count = c.int("total_count") ?? 0
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        distinctBeers = c.int("distinct_beers") ?? 0
        totalCheckins = c.int("total_checkins") ?? 0
        averageCheckinsPerDay = c.double("average_checkins_per_day") ?? 0
        totalVenues = c.int("total_venues") ?? 0
        newVenues = c.int("new_venues") ?? 0
        newVenuesPercent = c.int("new_venues_perc") ?? 0
        newBeers = c.int("new_beers") ?? 0
        newBeersPercent = c.int("new_beers_perc") ?? 0
        firstCheckinDate = UntappdDate.parse(c.string("first_checkin_date"))
        topBeers = c.nested("top_beers")?.nested("beers")?.list("items") ?? []
    }
}

extension UserInfo.Profile {
    var asUser: User {
        User(id: id, userName: userName, firstName: firstName, lastName: lastName, avatar: avatar,
             relationship: relationship)
    }
}

/// The response to `checkin/add` and `checkin/edit`.
struct CheckinAddResponse: Decodable {
    var result: String?
    var checkinId: Int?
    /// With `is_photo=true`: a presigned S3 URL (valid for 120 seconds) to PUT the photo to.
    var photoUploadURL: URL?
    /// Where the uploaded photo will then be served from.
    var photoDestinationURL: URL?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        result = c.text("result")
        checkinId = c.int("checkin_id")
        let upload = c.nested("photo_upload")
        photoUploadURL = upload?.url("url")
        photoDestinationURL = upload?.url("destination_url")
    }
}

/// `/v4/beer/userrating/{bid}`: the user's own rating of a beer. Untappd sends 0 for a beer
/// they haven't rated, which comes out as nil.
struct UserBeerRating: Decodable {
    var rating: Double?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        rating = c.double("rating_score").flatMap { $0 > 0 ? $0 : nil }
    }
}

// MARK: - Algolia

struct AlgoliaBeerHits: Decodable {
    var hits: [BeerLite]

    private struct Hit: Decodable {
        var beer: BeerLite?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: AnyKey.self)
            guard let bid = c.int("bid") else { beer = nil; return }
            beer = BeerLite(
                bid: bid, name: c.string("beer_name") ?? "", brewery: c.string("brewery_name") ?? "",
                style: c.text("type_name"), abv: c.double("beer_abv"),
                label: c.url("beer_label"),
                rating: c.double("rating_score"), ratingCount: c.int("rating_count"),
                popularity: c.int("popularity"),
                breweryLabel: c.url("brewery_label"),
                breweryId: c.int("brewery_id"))
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        hits = c.list("hits", Hit.self).compactMap(\.beer)
    }
}

// MARK: - Account settings

/// The parts of `/v4/account/usersettings` that the API lets us change, plus the canonical
/// `user_name` for the authenticated token.
struct AccountSettings: Decodable {
    var userName: String?
    var isPrivate: Bool
    var isSearchable: Bool
    var publicToasts: Bool
    /// `is_oc_opt`: stops producers commenting on checkins of their drinks. The official app shows
    /// the opposite, "Allow producers to comment on my check-ins to their drinks".
    var ocOptOut: Bool
    /// "Enable 0.1 Ratings": rate in steps of 0.1 instead of 0.25. Only for Untappd Insiders.
    var ratingBump: Bool
    /// "Earn Core Badges Retroactively": past checkins count towards core badges.
    var retroactiveBadges: Bool
    /// An Untappd Insider (the API's older name is "supporter").
    var isInsider: Bool
    var emailAddress: String?
    var blockedUsersCount: Int
    var mutedUsersCount: Int

    var allowsProducerComments: Bool {
        get { !ocOptOut }
        set { ocOptOut = !newValue }
    }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: AnyKey.self)
        let u = root.nested("user") ?? root
        let s = u.nested("settings")
        userName = u.text("user_name")
        isPrivate = u.bool("is_private") ?? false
        isSearchable = s?.bool("is_search") ?? true
        publicToasts = s?.bool("public_toasts") ?? true
        ocOptOut = s?.bool("is_oc_opt") ?? false
        ratingBump = u.bool("rating_bump") ?? false
        retroactiveBadges = u.bool("retro_status") ?? false
        isInsider = u.bool("is_supporter") ?? false
        emailAddress = s?.text("email_address")
        blockedUsersCount = u.int("user_block_count") ?? 0
        mutedUsersCount = u.int("user_mute_count") ?? 0
    }
}

/// A parent style (Non-Alcoholic, Hard Seltzer, …) that can be hidden from menus and recommendations.
struct ParentStyleOptOut: Decodable, Identifiable {
    var id: Int
    var name: String
    var description: String?
    var isEnabled: Bool
    var isLocked: Bool

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let id = c.int("parent_id") else { throw APIError.decoding }
        self.id = id
        name = c.text("parent_name") ?? "Style \(id)"
        description = c.text("description")
        isEnabled = c.bool("is_enabled") ?? true
        isLocked = c.bool("is_locked") ?? false
    }
}


// MARK: - Had beers

/// `GET /v4/user/user_beer_list?mode=v3`. docs/API.md shows `base64: true` with `bids` as plain
/// comma-separated ids but `lists` as base64, so `bids` is read either way: plain first, then base64.
/// (`lists`, a base64 list of list ids, is ignored.) Observed live (test account): `bids` was plain text
/// despite `base64: true`, with a leading comma (",6755412") and `bids_count` one higher than the ids
/// present, so empty fields are skipped and the count is only used, with slack, to spot a short list.
struct UserBeerList: Decodable {
    var bids: [Int]
    var count: Int?
    /// Whether `bids` arrived base64-encoded rather than as plain text.
    var wasBase64 = false

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        count = c.int("bids_count")
        // A missing or non-string `bids` must fail, not read as "no beers".
        let raw = try c.decode(String.self, forKey: AnyKey("bids")).trimmingCharacters(in: .whitespacesAndNewlines)
        if let ids = Self.parse(raw) {
            bids = ids
        } else if let d = Data(base64Encoded: Self.padded(raw)),
                  let text = String(data: d, encoding: .utf8),
                  let ids = Self.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            bids = ids
            wasBase64 = true
        } else {
            throw APIError.decoding
        }
    }

    init(bids: [Int], count: Int? = nil) { self.bids = bids; self.count = count }

    /// Comma-separated integers (an empty string is an empty list), or nil if it isn't that.
    static func parse(_ s: String) -> [Int]? {
        if s.isEmpty { return [] }
        var out: [Int] = []
        out.reserveCapacity(s.count / 6)
        for part in s.split(separator: ",", omittingEmptySubsequences: true) {
            guard let n = Int(part.trimmingCharacters(in: .whitespaces)) else { return nil }
            out.append(n)
        }
        return out
    }

    private static func padded(_ s: String) -> String {
        s + String(repeating: "=", count: (4 - s.count % 4) % 4)
    }
}
