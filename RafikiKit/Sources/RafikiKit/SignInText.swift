import Foundation

/// The wording around browser sign-in.
public enum BrowserSignInText {
    /// The line shown when a browser sign-in result carries an expiry date.
    public static func expiresLine(
        _ date: Date,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let style = Date.FormatStyle(
            date: .abbreviated,
            time: .shortened,
            locale: locale,
            calendar: .autoupdatingCurrent,
            timeZone: timeZone)
        return "The token expires \(date.formatted(style))."
    }
}
