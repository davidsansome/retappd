import SwiftUI

/// Pure header display values for `UserBeerCheckinsView`, kept separate from `@State` so they
/// can be unit tested directly.
struct UserBeerCheckinsHeaderState: Equatable {
    let rating: Double?
    let initialCount: Int?
    let loadedCount: Int
    let hasLoadedAll: Bool

    var displayedRating: Double? {
        if hasLoadedAll && loadedCount == 0 { return nil }
        return rating.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Total check-in count: exact from the loaded list once all pages are fetched, otherwise the
    /// count carried from the beer page.
    var displayedCount: Int? {
        if hasLoadedAll { return loadedCount }
        if let initialCount, initialCount > 0 { return initialCount }
        return nil
    }

    var countText: String? {
        guard let n = displayedCount, n > 0 else { return nil }
        return n == 1 ? "1 check-in" : "\(n.formatted()) check-ins"
    }

    var subtitle: String {
        if displayedRating == nil, let countText {
            return "Your check-ins · \(countText)"
        }
        return "Your check-ins"
    }
}

/// The signed-in user's own check-ins of a beer, newest first, from
/// `GET /v4/beer/checkins/{bid}?type=filter`. Pushed from the "You" column of the beer page's
/// ratings card with `BeerBreweryRoute.userBeerCheckins`.
struct UserBeerCheckinsView: View {
    let beer: BeerLite
    let initialCount: Int?
    @State private var model: CheckinListModel
    /// The user's rating for this beer, starting from the beer page's `yourRating` and re-fetched
    /// from `GET /v4/beer/userrating/{bid}` when a check-in of this beer is added, deleted or re-rated.
    @State private var rating: Double?
    @State private var ratingGeneration = 0
    /// Every check-in id loaded by this list so far. `CheckinListModel.delete` removes a row
    /// before posting `.checkinDeleted`, so checking `seenIDs` catches deletions initiated from
    /// this screen's own row menu as well as from `CheckinDetailView`.
    @State private var seenIDs: Set<Int>
    @Environment(DiscoverModel.self) private var discover

    init(
        beer: BeerLite,
        initialRating: Double? = nil,
        initialCount: Int? = nil,
        model: CheckinListModel? = nil
    ) {
        self.beer = beer
        self.initialCount = initialCount
        let list = model ?? CheckinListModel(source: .beer(beer.bid, filter: .you))
        _model = State(initialValue: list)
        _rating = State(initialValue: initialRating.flatMap { $0 > 0 ? $0 : nil })
        _seenIDs = State(initialValue: Set(list.items.map(\.id)))
    }

    private var headerState: UserBeerCheckinsHeaderState {
        UserBeerCheckinsHeaderState(
            rating: rating,
            initialCount: initialCount,
            loadedCount: model.items.count,
            hasLoadedAll: model.hasLoadedAll
        )
    }

    var body: some View {
        CheckinList(
            model: model,
            showUser: false,
            registersDestinations: false,
            emptyText: "You haven't checked in this beer yet.",
            scrollTitle: "Your check-ins"
        ) {
            header
        }
        .tint(Taproom.amber)
        .toolbarBackground(Taproom.background, for: .navigationBar)
        .task { model.me = discover.me }
        .onChange(of: model.items) { _, items in
            seenIDs.formUnion(items.map(\.id))
        }
        .onReceive(NotificationCenter.default.publisher(for: .checkinDeleted)) { n in
            guard let id = n.object as? Int else { return }
            let deletedBid = n.userInfo?["bid"] as? Int
            let belongedHere = seenIDs.remove(id) != nil
                || model.items.contains { $0.id == id }
                || deletedBid == beer.bid
            model.remove(id: id)
            if belongedHere {
                invalidateListCache()
                invalidateBeerInfoCache()
                if !(model.hasLoadedAll && model.items.isEmpty) {
                    Task { await refreshRating() }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .checkinEdited)) { n in
            guard let c = n.object as? Checkin else { return }
            let isInList = model.items.contains { $0.id == c.id }
            let ratingChanged = (n.userInfo?["ratingChanged"] as? Bool) == true
            if isInList {
                model.replace(c)
                invalidateListCache()
            }
            if ratingChanged && (isInList || c.beer?.bid == beer.bid) {
                invalidateBeerInfoCache()
                Task { await refreshRating() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .didCheckIn)) { _ in
            Task {
                let before = seenIDs
                await model.refresh()
                let after = Set(model.items.map(\.id))
                if !after.subtracting(before).isEmpty {
                    invalidateBeerInfoCache()
                    await refreshRating()
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        let state = headerState
        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                if !beer.brewery.isEmpty {
                    Text(beer.brewery).font(.subheadline).foregroundStyle(Taproom.muted).lineLimit(1)
                }
                Text(beer.name)
                    .font(.system(size: 26, weight: .heavy))
                    .tracking(-0.4)
                    .lineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                Text(state.subtitle)
                    .font(.footnote)
                    .foregroundStyle(Taproom.muted)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let r = state.displayedRating {
                VStack(alignment: .trailing, spacing: 2) {
                    TaproomRating(rating: r, size: 34)
                    if let countText = state.countText {
                        Text(countText)
                            .font(.caption)
                            .foregroundStyle(Taproom.muted)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("userBeerCheckins.rating")
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func refreshRating() async {
        ratingGeneration += 1
        let gen = ratingGeneration
        if let r = try? await UntappdAPI.shared.fetch(.userRating(beer.bid), as: UserBeerRating.self),
           gen == ratingGeneration {
            rating = r.rating
        }
    }

    private func invalidateListCache() {
        let key = model.source.request().cacheKey
        Task { await ResponseCache.shared.remove(key) }
    }

    private func invalidateBeerInfoCache() {
        let key = APIRequest.beerInfo(beer.bid).cacheKey
        Task { await ResponseCache.shared.remove(key) }
    }
}
