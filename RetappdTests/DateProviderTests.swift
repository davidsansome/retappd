import XCTest
@testable import Retappd

final class DateProviderTests: XCTestCase {
    override func tearDown() {
        AppClock.reset()
        super.tearDown()
    }

    func testFixedDateProviderFormatsConsistentlyAcrossTimeZones() {
        let fixed = Date(timeIntervalSince1970: 1_760_520_600) // 2025-10-15 09:30:00 UTC
        let provider = FixedDateProvider(
            now: fixed,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            locale: Locale(identifier: "en_US_POSIX")
        )
        let f = provider.dateFormatter(template: "yyyyMMddHHmm")
        let normalized = f.string(from: fixed).replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertTrue(normalized.contains("2025"))
        XCTAssertTrue(normalized.contains("15"))
        XCTAssertEqual(provider.calendar.timeZone, TimeZone(secondsFromGMT: 0)!)
    }

    func testRelativeTimeUsesAppClock() {
        let fixed = Date(timeIntervalSince1970: 1_760_520_600) // 2025-10-15 09:30:00 UTC
        AppClock.current = FixedDateProvider(
            now: fixed,
            timeZone: TimeZone(secondsFromGMT: 0)!,
            locale: Locale(identifier: "en_US")
        )

        XCTAssertEqual(RelativeTime.short(fixed.addingTimeInterval(-14 * 60)), "14m")
        XCTAssertEqual(RelativeTime.short(fixed.addingTimeInterval(-3 * 3600)), "3h")
        XCTAssertEqual(RelativeTime.short(fixed.addingTimeInterval(-26 * 3600)), "Yesterday")
        XCTAssertEqual(RelativeTime.string(fixed.addingTimeInterval(-14 * 60)), "14 minutes ago")
        XCTAssertEqual(RelativeTime.Bucket(fixed.addingTimeInterval(-14 * 60)), .lastHour)
        XCTAssertEqual(RelativeTime.Bucket(fixed.addingTimeInterval(-3 * 3600)), .today)
    }

    func testDistanceUsesAppClockLocale() {
        let fixed = Date(timeIntervalSince1970: 1_760_520_600)
        AppClock.current = FixedDateProvider(now: fixed, locale: Locale(identifier: "en_AU"))
        XCTAssertEqual(Distance.string(240), "240 m")
        XCTAssertEqual(Distance.string(1500), "1.5 km")

        AppClock.current = FixedDateProvider(now: fixed, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(Distance.string(240).contains("ft") || Distance.string(240).contains("mi"))

        // Parity with production SystemDateProvider / Locale.current.
        AppClock.reset()
        XCTAssertEqual(Distance.string(240), Distance.string(240, locale: Locale.current))
        XCTAssertEqual(Distance.string(1500), Distance.string(1500, locale: Locale.current))
    }
}
