import XCTest
import SwiftUI
@testable import Retappd

final class BeerViewTests: XCTestCase {
    @MainActor
    func testBreweryLinkTapTargetIsAtLeast44ptAndFillsColumn() {
        // Hero left column on a 375pt screen: 375 - 32 (margins) - 14 (spacing) - 96 (label) = 233pt.
        let columnWidth: CGFloat = 233
        var labelSize: CGSize = .zero
        var layoutSize: CGSize = .zero

        let view = NavigationStack {
            NavigationLink(value: BeerBreweryRoute.brewery(id: 1, name: "Moo")) {
                TaproomLinkLabel("Moo", font: .subheadline, chevronSize: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { labelSize = g.size }
                    })
            }
            .buttonStyle(TaproomLinkStyle(extend: BeerView.breweryTapExtend))
            .background(GeometryReader { g in
                Color.clear.onAppear { layoutSize = g.size }
            })
            .frame(width: columnWidth, alignment: .leading)
        }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 200))
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let hitTargetHeight = labelSize.height + 2 * BeerView.breweryTapExtend
        XCTAssertGreaterThanOrEqual(hitTargetHeight, 44, "Brewery link hit target height should be >= 44pt, got \(hitTargetHeight)")
        XCTAssertEqual(labelSize.width, columnWidth, accuracy: 0.5, "Brewery link should span the full hero column width")
        XCTAssertEqual(layoutSize.height, labelSize.height, accuracy: 0.5, "Extended hit target should not inflate visual layout height")
    }

    func testBeerInfoDecodesFriendsRatings() throws {
        let json = """
        {"meta":{"code":200},"response":{"beer":{
          "bid": 5826548, "beer_name": "American Amber", "rating_score": 3.72, "rating_count": 120,
          "friends_ratings": {"rating_score": 3.505, "rating_count": 11}
        }}}
        """
        let info = try UntappdAPI.decode(BeerInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.friendsRating ?? 0, 3.505, accuracy: 0.0001)
        XCTAssertEqual(info.friendsRatingCount, 11)

        let zeroJson = """
        {"meta":{"code":200},"response":{"beer":{
          "bid": 5826548, "beer_name": "American Amber",
          "friends_ratings": {"rating_score": 0, "rating_count": 0}
        }}}
        """
        let zeroInfo = try UntappdAPI.decode(BeerInfo.self, from: Data(zeroJson.utf8))
        XCTAssertNil(zeroInfo.friendsRating)
        XCTAssertEqual(zeroInfo.friendsRatingCount, 0)

        let missingJson = """
        {"meta":{"code":200},"response":{"beer":{"bid": 5826548, "beer_name": "American Amber"}}}
        """
        let missingInfo = try UntappdAPI.decode(BeerInfo.self, from: Data(missingJson.utf8))
        XCTAssertNil(missingInfo.friendsRating)
        XCTAssertNil(missingInfo.friendsRatingCount)
    }

    func testCheckinPageDecodesAggregateRating() throws {
        let json = """
        {"meta":{"code":200},"response":{
          "rating": {"rating_score": 3.85, "rating_count": 4},
          "mode": "friends",
          "checkins": {"count": 1, "items": [{"checkin_id": 100, "rating_score": 4.0, "venue": []}]}
        }}
        """
        let page = try UntappdAPI.decode(CheckinPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.ratingScore ?? 0, 3.85, accuracy: 0.0001)
        XCTAssertEqual(page.ratingCount, 4)
        XCTAssertEqual(page.checkins.map(\.id), [100])

        let zeroJson = """
        {"meta":{"code":200},"response":{
          "rating": {"rating_score": 0, "rating_count": 0},
          "checkins": {"count": 0, "items": []}
        }}
        """
        let zeroPage = try UntappdAPI.decode(CheckinPage.self, from: Data(zeroJson.utf8))
        XCTAssertNil(zeroPage.ratingScore)
        XCTAssertEqual(zeroPage.ratingCount, 0)
    }

    func testBeerCheckinSourceRequests() {
        let allReq = CheckinListModel.Source.beer(42, filter: nil).request(maxId: 99)
        XCTAssertEqual(allReq.path, "/v4/beer/checkins/42")
        XCTAssertNil(allReq.query["type"])
        XCTAssertEqual(allReq.query["max_id"], "99")

        let friendsReq = CheckinListModel.Source.beer(42, filter: .friends).request(maxId: 99)
        XCTAssertEqual(friendsReq.path, "/v4/beer/checkins/42")
        XCTAssertEqual(friendsReq.query["type"], "friends")
        XCTAssertEqual(friendsReq.query["max_id"], "99")

        let yourReq = CheckinListModel.Source.beer(42, filter: .you).request(maxId: 99)
        XCTAssertEqual(yourReq.path, "/v4/beer/checkins/42")
        XCTAssertEqual(yourReq.query["type"], "filter")
        XCTAssertEqual(yourReq.query["max_id"], "99")
    }

    @MainActor
    func testCheckinListModelHasLoadedAll() async throws {
        let singlePageJSON = """
        {"meta":{"code":200},"response":{
          "pagination": {"next_url": "", "max_id": ""},
          "checkins": {"count": 2, "items": [
            {"checkin_id": 200, "rating_score": 4.25, "venue": []},
            {"checkin_id": 100, "rating_score": 3.75, "venue": []}
          ]}
        }}
        """
        let singlePage = try UntappdAPI.decode(CheckinPage.self, from: Data(singlePageJSON.utf8))
        let singleList = CheckinListModel(
            source: .beer(42, filter: .you),
            fetchFirstPage: { _ in singlePage }
        )
        XCTAssertFalse(singleList.hasLoadedAll)
        await singleList.loadIfNeeded()
        XCTAssertTrue(singleList.hasLoadedAll)
        XCTAssertEqual(singleList.items.map(\.id), [200, 100])

        let pagedJSON = """
        {"meta":{"code":200},"response":{
          "pagination": {"max_id": 100},
          "checkins": {"count": 1, "items": [{"checkin_id": 200, "rating_score": 4.25, "venue": []}]}
        }}
        """
        let paged = try UntappdAPI.decode(CheckinPage.self, from: Data(pagedJSON.utf8))
        let pagedList = CheckinListModel(
            source: .beer(42, filter: .you),
            fetchFirstPage: { _ in paged }
        )
        await pagedList.loadIfNeeded()
        XCTAssertFalse(pagedList.hasLoadedAll)

        // A failed toast sets `actionError` but must not invalidate `hasLoadedAll`.
        struct ToastBoom: LocalizedError { var errorDescription: String? { "Nope" } }
        let toastFailList = CheckinListModel(
            source: .beer(42, filter: .you),
            fetchFirstPage: { _ in singlePage },
            sendToastToggle: { _ in throw ToastBoom() }
        )
        await toastFailList.loadIfNeeded()
        XCTAssertTrue(toastFailList.hasLoadedAll)
        await toastFailList.toggleToast(toastFailList.items[0])
        XCTAssertNotNil(toastFailList.actionError)
        XCTAssertTrue(toastFailList.hasLoadedAll)
    }

    func testUserBeerCheckinsHeaderState() {
        // Before all pages load: uses initial rating and count carried from the beer page.
        let initial = UserBeerCheckinsHeaderState(rating: 4.25, initialCount: 5, loadedCount: 0, hasLoadedAll: false)
        XCTAssertEqual(initial.displayedRating ?? 0, 4.25, accuracy: 0.0001)
        XCTAssertEqual(initial.displayedCount, 5)
        XCTAssertEqual(initial.countText, "5 check-ins")
        XCTAssertEqual(initial.subtitle, "Your check-ins")

        // After loading all pages: uses exact loaded count.
        let loaded = UserBeerCheckinsHeaderState(rating: 4.25, initialCount: 5, loadedCount: 2, hasLoadedAll: true)
        XCTAssertEqual(loaded.displayedCount, 2)
        XCTAssertEqual(loaded.countText, "2 check-ins")

        // Singular count, unrated: count appears in subtitle instead of under the rating.
        let unrated = UserBeerCheckinsHeaderState(rating: nil, initialCount: 1, loadedCount: 1, hasLoadedAll: true)
        XCTAssertNil(unrated.displayedRating)
        XCTAssertEqual(unrated.countText, "1 check-in")
        XCTAssertEqual(unrated.subtitle, "Your check-ins · 1 check-in")

        // All check-ins deleted: clears both rating and count.
        let empty = UserBeerCheckinsHeaderState(rating: 4.25, initialCount: 5, loadedCount: 0, hasLoadedAll: true)
        XCTAssertNil(empty.displayedRating)
        XCTAssertEqual(empty.displayedCount, 0)
        XCTAssertNil(empty.countText)
        XCTAssertEqual(empty.subtitle, "Your check-ins")
    }

    @MainActor
    func testBeerModelFriendRatingsAndFeedSwitching() async throws {
        let friendsPageJSON = """
        {"meta":{"code":200},"response":{
          "rating": {"rating_score": 4.15, "rating_count": 1},
          "checkins": {"count": 1, "items": [{"checkin_id": 501, "rating_score": 4.15, "venue": []}]}
        }}
        """
        let friendsPage = try UntappdAPI.decode(CheckinPage.self, from: Data(friendsPageJSON.utf8))
        let allPageJSON = """
        {"meta":{"code":200},"response":{
          "checkins": {"count": 1, "items": [{"checkin_id": 901, "rating_score": 3.5, "venue": []}]}
        }}
        """
        let allPage = try UntappdAPI.decode(CheckinPage.self, from: Data(allPageJSON.utf8))

        var allRefreshes = 0
        var friendsRefreshes = 0
        let allList = CheckinListModel(
            source: .beer(42, filter: nil),
            fetchFirstPage: { _ in allRefreshes += 1; return allPage }
        )
        let friendsList = CheckinListModel(
            source: .beer(42, filter: .friends),
            fetchFirstPage: { _ in friendsRefreshes += 1; return friendsPage }
        )

        let model = BeerModel(
            beer: BeerLite(bid: 42, name: "Amber", brewery: "Brew Co"),
            checkins: allList,
            friendsCheckins: friendsList
        )

        XCTAssertEqual(model.checkinScope, .all)
        XCTAssertTrue(model.activeCheckins === allList)
        XCTAssertNil(model.friendsRating)
        XCTAssertNil(model.friendsRatingCaption)

        // Refreshing while on All with no loaded friend checkins only refreshes All.
        await model.refreshCheckins()
        XCTAssertEqual(allRefreshes, 1)
        XCTAssertEqual(friendsRefreshes, 0)

        // Switch to Friends and load: falls back to friendsCheckins aggregate rating.
        model.checkinScope = .friends
        XCTAssertTrue(model.activeCheckins === friendsList)
        await model.activeCheckins.loadIfNeeded()
        XCTAssertEqual(friendsRefreshes, 1)
        XCTAssertEqual(model.friendsRating ?? 0, 4.15, accuracy: 0.0001)
        XCTAssertEqual(model.friendsRatingCount, 1)
        XCTAssertEqual(model.friendsRatingCaption, "1 rating")

        // Refreshing while on Friends refreshes both All and Friends.
        await model.refreshCheckins()
        XCTAssertEqual(allRefreshes, 2)
        XCTAssertEqual(friendsRefreshes, 2)

        // Applying BeerInfo with friends_ratings takes precedence and pluralizes caption.
        let infoJSON = """
        {"meta":{"code":200},"response":{"beer":{
          "bid": 42, "beer_name": "Amber",
          "friends_ratings": {"rating_score": 3.92, "rating_count": 7}
        }}}
        """
        let info = try UntappdAPI.decode(BeerInfo.self, from: Data(infoJSON.utf8))
        model.applyInfo(info)
        XCTAssertEqual(model.friendsRating ?? 0, 3.92, accuracy: 0.0001)
        XCTAssertEqual(model.friendsRatingCount, 7)
        XCTAssertEqual(model.friendsRatingCaption, "7 ratings")
    }
}
