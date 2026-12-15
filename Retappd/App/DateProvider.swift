import Foundation

/// Injectable clock, calendar, time zone, and locale so UI formatting and date math stay
/// deterministic in unit and snapshot tests regardless of host machine settings.
protocol DateProvider: Sendable {
    var now: Date { get }
    var calendar: Calendar { get }
    var timeZone: TimeZone { get }
    var locale: Locale { get }
}

extension DateProvider {
    func dateFormatter(
        dateStyle: DateFormatter.Style = .none,
        timeStyle: DateFormatter.Style = .none
    ) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = timeZone
        f.locale = locale
        f.dateStyle = dateStyle
        f.timeStyle = timeStyle
        return f
    }

    func dateFormatter(template: String) -> DateFormatter {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    func dateComponentsFormatter(
        unitsStyle: DateComponentsFormatter.UnitsStyle = .abbreviated
    ) -> DateComponentsFormatter {
        let f = DateComponentsFormatter()
        f.calendar = calendar
        f.unitsStyle = unitsStyle
        return f
    }

    func formatStyle() -> Date.FormatStyle {
        Date.FormatStyle(calendar: calendar, timeZone: timeZone).locale(locale)
    }
}

struct SystemDateProvider: DateProvider {
    var now: Date { Date() }
    var calendar: Calendar { Calendar.current }
    var timeZone: TimeZone { TimeZone.current }
    var locale: Locale { Locale.current }
}

struct FixedDateProvider: DateProvider {
    var now: Date
    var calendar: Calendar
    var timeZone: TimeZone
    var locale: Locale

    init(
        now: Date,
        timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!,
        locale: Locale = Locale(identifier: "en_US_POSIX")
    ) {
        self.now = now
        self.timeZone = timeZone
        self.locale = locale
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        cal.locale = locale
        self.calendar = cal
    }
}

/// Process-wide clock/locale provider used by default in UI formatters and models.
/// In production this is `SystemDateProvider`; tests override it via `AppClock.current`.
/// Tests that mutate `AppClock.current` must not run in parallel.
enum AppClock {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var provider: DateProvider = SystemDateProvider()
    }

    private static let storage = Storage()

    static var current: DateProvider {
        get { storage.lock.withLock { storage.provider } }
        set { storage.lock.withLock { storage.provider = newValue } }
    }

    static func reset() {
        current = SystemDateProvider()
    }

    /// True when the app is hosted inside an XCTest run (`RetappdTests` or `SnapshotTests`).
    static var isRunningTests: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }
}
