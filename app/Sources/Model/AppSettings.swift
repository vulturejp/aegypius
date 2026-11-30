import Foundation

/// Keys of app-wide preferences kept in UserDefaults.
enum AppSettings {
    /// Whether the keyboard bar shows completions (default: on).
    static let showCompletionsKey = "showCompletions"
    /// Editor text size (1 = 100%).
    static let fontScaleKey = "editorFontScale"
    static let wrapLinesKey = "wrapLines"
    static let hideLineNumbersKey = "hideLineNumbers"
    /// Hides the row of keys above the keyboard (set on the key settings screen).
    static let hideKeyBarKey = "hideKeyBar"
    /// Keys of the bar above the keyboard, as a JSON array of
    /// `KeyBarKey` ids ("" = the default set).
    static let keyBarKeysKey = "keyBarKeys"

    /// Steps of the text size control (like Safari's page zoom).
    static let fontScales: [Double] = [0.5, 0.75, 0.85, 1, 1.15, 1.25, 1.5, 1.75, 2, 2.5, 3]
}
