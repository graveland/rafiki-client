import Foundation
import Testing

@testable import RafikiKit

@Suite struct SignInTextTests {
    @Test func anExpiryDateIsNamedInTheLine() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let locale = Locale(identifier: "en_US")
        let timeZone = TimeZone(identifier: "UTC")!
        let line = BrowserSignInText.expiresLine(date, locale: locale, timeZone: timeZone)
        let style = Date.FormatStyle(
            date: .abbreviated,
            time: .shortened,
            locale: locale,
            calendar: .autoupdatingCurrent,
            timeZone: timeZone)
        #expect(line == "The token expires \(date.formatted(style)).")
        #expect(line.hasPrefix("The token expires "))
    }
}
