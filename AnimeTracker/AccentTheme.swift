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

// MARK: - Nexep design system (4.5 redesign)
//
// Direction approved by Ghazoul on 2026-12-14: deep purple
// night background, large rounded glowing cards, poster rows in
// rounded cards, and a pill tab bar with a filled purple active
// item. Adaptive: light mode gets a pale lavender version.

enum NexepTheme {
    static let violet = Color(hex: "8B5CF6") ?? .purple
    static let deepViolet = Color(hex: "7C3AED") ?? .purple
    // 4.6 palette (Claude design note): background and cards
    // were the same darkness, so nothing stood out. Cards now
    // sit clearly above the background, with only two vivid
    // accents: coral for actions, teal for progress/completed.
    static let background = Color(hex: "14122B") ?? .black
    static let card = Color(hex: "221F45") ?? .gray
    static let textPrimary = Color(hex: "F5F3FF") ?? .white
    static let textSecondary = Color(hex: "B4AFD6") ?? .gray
    static let coral = Color(hex: "FF5C7A") ?? .pink
    static let teal = Color(hex: "3DDCC8") ?? .teal
    // Spacing scale 8/16/24.
    static let spaceS: CGFloat = 8
    static let spaceM: CGFloat = 16
    static let spaceL: CGFloat = 24

    static func backgroundGradient(dark: Bool) -> LinearGradient {
        if dark {
            return LinearGradient(
                colors: [Color(hex: "14122B")!, Color(hex: "100E24")!, Color(hex: "181435")!],
                startPoint: .top, endPoint: .bottom)
        }
        return LinearGradient(
            colors: [Color(hex: "F3EEFF")!, Color(hex: "E9E2FB")!, Color(hex: "F7F4FF")!],
            startPoint: .top, endPoint: .bottom)
    }

    static func cardFill(dark: Bool) -> Color {
        dark ? Color(hex: "221F45")!.opacity(0.95) : Color.white.opacity(0.85)
    }

    static func cardStroke(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.08) : violet.opacity(0.25)
    }
}

private struct NexepBackgroundModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(
                ZStack {
                    NexepTheme.backgroundGradient(dark: colorScheme == .dark)
                    // Soft violet glow at the top, like the mockup.
                    RadialGradient(
                        colors: [NexepTheme.violet.opacity(colorScheme == .dark ? 0.28 : 0.18), .clear],
                        center: .top, startRadius: 10, endRadius: 420)
                }
                .ignoresSafeArea()
            )
    }
}

private struct NexepCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 22
    var glow: Bool = false
    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        return content
            .background(NexepTheme.cardFill(dark: dark),
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(NexepTheme.cardStroke(dark: dark), lineWidth: 1))
            .shadow(color: NexepTheme.deepViolet.opacity(glow ? 0.45 : 0.18),
                    radius: glow ? 18 : 8, x: 0, y: glow ? 6 : 3)
    }
}

extension View {
    /// App-wide purple night background (4.5).
    func nexepBackground() -> some View { modifier(NexepBackgroundModifier()) }

    /// Rounded glowing card surface (4.5).
    func nexepCard(cornerRadius: CGFloat = 22, glow: Bool = false) -> some View {
        modifier(NexepCardModifier(cornerRadius: cornerRadius, glow: glow))
    }
}

/// Section title in the new style: bold title with a violet icon
/// chip, matching the approved mockup's «أكمل المشاهدة» header.
struct NexepSectionHeader: View {
    let title: String
    let systemImage: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.subheadline.bold())
                .foregroundColor(.white)
                .frame(width: 32, height: 32)
                .background(
                    LinearGradient(colors: [NexepTheme.coral, NexepTheme.violet],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title)
                .font(.title3.weight(.heavy))
            Spacer()
        }
    }
}
