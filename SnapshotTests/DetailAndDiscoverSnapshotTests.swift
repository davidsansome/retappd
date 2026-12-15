import SwiftUI
import XCTest
@testable import Retappd

@MainActor
final class DetailAndDiscoverSnapshotTests: SnapshotTestCase {
    private static let tabs: [TaproomTab<RootTabs.Page>] = [
        .init(value: .feed, title: "Activity", systemImage: "list.bullet.rectangle"),
        .init(value: .discover, title: "Discover", systemImage: "mappin.and.ellipse"),
        .init(value: .profile, title: "Me", systemImage: "person.crop.circle"),
    ]

    func testBeerDetailLight() async {
        let view = NavigationStack {
            BeerView(beer: ScreenshotDemo.cloudburstBeer)
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(view, named: "light", style: .light)
    }

    func testBeerDetailDark() async {
        let view = NavigationStack {
            BeerView(beer: ScreenshotDemo.cloudburstBeer)
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(view, named: "dark", style: .dark)
    }

    func testVenueDetailLight() async {
        let view = NavigationStack {
            VenueDetailView(venue: ScreenshotDemo.brassTaproom)
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(view, named: "light", style: .light)
    }

    func testDiscoverWithPendingCheckInLight() async {
        seedPendingCheckIn()
        let discover = self.discover!
        let view = NavigationStack {
            DiscoverView(model: discover)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    TaproomTabBar(tabs: Self.tabs, selection: .discover, select: { _ in }) {
                        EmptyView()
                    }
                }
                .beerAndBreweryDestinations()
        }
        .task {
            await discover.update(location: ScreenshotDemo.demoLocation, force: true)
        }
        await assertViewSnapshot(
            view,
            named: "light",
            style: .light,
            settleUntil: { !discover.nearby.isEmpty }
        )
    }

    func testDiscoverDark() async {
        seedPendingCheckIn()
        let discover = self.discover!
        let view = NavigationStack {
            DiscoverView(model: discover)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    TaproomTabBar(tabs: Self.tabs, selection: .discover, select: { _ in }) {
                        EmptyView()
                    }
                }
                .beerAndBreweryDestinations()
        }
        .task {
            await discover.update(location: ScreenshotDemo.demoLocation, force: true)
        }
        await assertViewSnapshot(
            view,
            named: "dark",
            style: .dark,
            settleUntil: { !discover.nearby.isEmpty }
        )
    }

    private func seedPendingCheckIn() {
        var pending = PendingCheckin(
            username: ScreenshotDemo.demoUsername,
            savedAt: Self.fixedNow.addingTimeInterval(-35 * 60),
            beer: ScreenshotDemo.offlineBeer,
            venue: ScreenshotDemo.brassTaproom,
            rating: 4.0,
            shout: "Bright citrus tang, super refreshing."
        )
        pending.setLocation(ScreenshotDemo.demoLocation)
        PendingCheckins.shared.add(pending, photo: nil)
    }
}
