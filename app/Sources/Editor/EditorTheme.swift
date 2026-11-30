import UIKit
import Runestone

/// Light/dark editor colors in the spirit of Swift Playgrounds / Xcode's default theme.
final class EditorTheme: Theme {
    static let baseFontSize: CGFloat = 15

    let fontSize: CGFloat
    let font: UIFont
    let lineNumberFont: UIFont

    /// scale: the user's text size (1 = 100%).
    init(scale: CGFloat = 1) {
        fontSize = (Self.baseFontSize * scale).rounded()
        font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        lineNumberFont = UIFont.monospacedDigitSystemFont(ofSize: max(fontSize - 3, 8), weight: .regular)
    }

    let textColor = UIColor.label
    let gutterBackgroundColor = UIColor.systemBackground
    let gutterHairlineColor = UIColor.clear
    let lineNumberColor = UIColor.tertiaryLabel
    let selectedLineBackgroundColor = UIColor.dynamic(light: 0xECF5FF, dark: 0x23252B)
    let selectedLinesLineNumberColor = UIColor.label
    let selectedLinesGutterBackgroundColor = UIColor.clear
    let invisibleCharactersColor = UIColor.tertiaryLabel
    let pageGuideHairlineColor = UIColor.separator
    let pageGuideBackgroundColor = UIColor.secondarySystemBackground
    let markedTextBackgroundColor = UIColor.systemYellow.withAlphaComponent(0.2)

    func textColor(for highlightName: String) -> UIColor? {
        // Capture names may be dotted ("function.method"); match most specific first.
        var name = highlightName
        while true {
            if let c = Self.colors[name] { return c }
            guard let dot = name.lastIndex(of: ".") else { return nil }
            name = String(name[..<dot])
        }
    }

    func fontTraits(for highlightName: String) -> FontTraits {
        highlightName == "keyword" ? .bold : []
    }

    private static let colors: [String: UIColor] = [
        "keyword": .dynamic(light: 0xAD3DA4, dark: 0xFF7AB2),
        "string": .dynamic(light: 0xC41A16, dark: 0xFF8170),
        "escape": .dynamic(light: 0x9A2B13, dark: 0xFFA14F),
        "comment": .dynamic(light: 0x5D6C79, dark: 0x7F8C98),
        "number": .dynamic(light: 0x1C00CF, dark: 0xD9C97C),
        "constant.builtin": .dynamic(light: 0xAD3DA4, dark: 0xFF7AB2),
        "type": .dynamic(light: 0x0B4F79, dark: 0x6BDFFF),
        "function": .dynamic(light: 0x326D74, dark: 0x67B7A4),
        "function.method": .dynamic(light: 0x326D74, dark: 0x67B7A4),
        "property": .dynamic(light: 0x3E8087, dark: 0x78C2B3),
        "operator": .label,
        "variable": .label,
    ]
}

extension UIColor {
    static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
    }

    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
