import SwiftUI
import XCTest
@testable import Retappd

@MainActor
final class StatsAndSettingsSnapshotTests: SnapshotTestCase {
    func testStatsYearLight() async {
        let model = StatsModel(username: ScreenshotDemo.demoUsername)
        let view = NavigationStack {
            StatsView(model: model, initialRange: .year)
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(
            view,
            named: "light",
            style: .light,
            settleUntil: { !model.isLoading && model.stats != nil && !model.points.isEmpty }
        )
    }

    func testStatsYearDark() async {
        let model = StatsModel(username: ScreenshotDemo.demoUsername)
        let view = NavigationStack {
            StatsView(model: model, initialRange: .year)
                .beerAndBreweryDestinations()
        }
        await assertViewSnapshot(
            view,
            named: "dark",
            style: .dark,
            settleUntil: { !model.isLoading && model.stats != nil && !model.points.isEmpty }
        )
    }

    func testSettingsLight() async {
        let view = NavigationStack {
            SettingsView()
        }
        await assertViewSnapshot(view, named: "light", style: .light)
    }
}
