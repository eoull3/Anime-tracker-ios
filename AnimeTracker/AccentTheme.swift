import SwiftUI
import UIKit

/// User-chosen accent colour (Nexep 2.7). Stored as a hex string
/// in UserDefaults via `Store.accentColorHex`; applied app-wide
/// through `.tint(...)` in ContentView, so every `Color.accentColor`
/// (buttons, badges, progress, episode grid, tab bar) follows it.
enum AccentTheme {
    /// Default purple, matching the pre-2.7 look.
    static let defaultHex = "7C3AED"

    struct Preset: Identifiable {
        let name: String
        let hex: String
        var id: String { hex }
        var color: Color { Color(hex: hex) ?? .purple }
    }

    static let presets: [Preset] = [
        Preset(name: "بنفسجي", hex: "7C3AED"),
        Preset(name: "أزرق", hex: "2563EB"),
        Preset(name: "سماوي", hex: "0891B2"),
        Preset(name: "أخضر", hex: "16A34A"),
        Preset(name: "ليموني", hex: "65A30D"),
        Preset(name: "برتقالي", hex: "EA580C"),
        Preset(name: "أحمر", hex: "DC2626"),
        Preset(name: "وردي", hex: "DB2777"),
        Preset(name: "ذهبي", hex: "CA8A04"),
        Preset(name: "رمادي", hex: "64748B")
    ]
}

extension Color {
    /// Parses "RRGGBB" or "#RRGGBB". Nil for anything else.
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt64(text, radix: 16) else {
            return nil
        }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        self.init(red: red, green: green, blue: blue)
    }

    /// "RRGGBB" for persisting a ColorPicker choice.
    var hexString: String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        return String(format: "%02X%02X%02X", r, g, b)
    }
}
