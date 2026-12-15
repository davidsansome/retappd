import SwiftUI
import XCTest
@testable import Retappd

@MainActor
final class FeedAndCheckInSnapshotTests: SnapshotTestCase {
    private static let tabs: [TaproomTab<RootTabs.Page>] = [
        .init(value: .feed, title: "Activity", systemImage: "list.bullet.rectangle"),
        .init(value: .discover, title: "Discover", systemImage: "mappin.and.ellipse"),
        .init(value: .profile, title: "Me", systemImage: "person.crop.circle"),
    ]

    private static func decodeJSON<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    func testLoginLight() async {
        await assertViewSnapshot(LoginView(), named: "light", style: .light)
    }

    func testLoginDark() async {
        await assertViewSnapshot(LoginView(), named: "dark", style: .dark)
    }

    func testFeedLight() async {
        let feed = CheckinListModel(source: .friends)
        let view = NavigationStack {
            FeedView(model: feed)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    TaproomTabBar(tabs: Self.tabs, selection: .feed, select: { _ in }) {
                        TaproomBarAction(title: "Search", systemImage: "magnifyingglass") {}
                    }
                }
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(view, named: "light", style: .light)
    }

    func testFeedDark() async {
        let feed = CheckinListModel(source: .friends)
        let view = NavigationStack {
            FeedView(model: feed)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    TaproomTabBar(tabs: Self.tabs, selection: .feed, select: { _ in }) {
                        TaproomBarAction(title: "Search", systemImage: "magnifyingglass") {}
                    }
                }
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(view, named: "dark", style: .dark)
    }

    func testCheckInSheetLight() async {
        await assertViewSnapshot(makeCheckInSheet(), named: "light", style: .light)
    }

    func testCheckInSheetDark() async {
        await assertViewSnapshot(makeCheckInSheet(), named: "dark", style: .dark)
    }

    private func makeCheckInSheet() -> CheckInSheet {
        CheckInSheet(
            demoBeer: ScreenshotDemo.cloudburstBeer,
            venue: ScreenshotDemo.brassTaproom,
            rating: 4.25,
            shout: "Juicy mango, tangerine pith and a pillowy soft finish. Tasting great fresh off the tap.",
            serving: Self.decodeJSON(ServingType.self, #"{"container_id":1,"container_name":"Draft"}"#),
            flavors: [
                Self.decodeJSON(FlavorTag.self, #"{"tag_id":1,"tag_name":"Citrus"}"#),
                Self.decodeJSON(FlavorTag.self, #"{"tag_id":2,"tag_name":"Tropical"}"#),
                Self.decodeJSON(FlavorTag.self, #"{"tag_id":3,"tag_name":"Smooth"}"#),
            ].compactMap { $0 },
            photo: SnapshotImageStub.renderDeterministicPhoto(name: "photo-hazy-ipa.jpg")
        )
    }
}
