// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Adaptive design tokens. Everything resolves automatically for light and dark
/// appearance; a single blue accent carries interaction. The look leans on the
/// system's native Liquid Glass material and stays near-neutral.
enum Theme {
    /// The one accent. Slightly brighter in dark mode so it reads on anthracite.
    static let accent = adaptive(light: 0x0066CC, dark: 0x0A84FF)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)

    // Text: semantic, so it inverts with the system.
    static let textPrimary   = Color.primary
    static let textSecondary = Color.secondary
    static let textTertiary  = Color(nsColor: .tertiaryLabelColor)

    static let separator = Color(nsColor: .separatorColor)

    // Corner radii
    static let rSm: CGFloat = 10
    static let rMd: CGFloat = 14
    static let rLg: CGFloat = 22
    static let rXl: CGFloat = 28
    static let r2xl: CGFloat = 34

    /// The Steam client's icon tile (with the "cart" symbol; no third-party logos).
    static let steamIconGradient = [Color(red: 0.10, green: 0.16, blue: 0.24),
                                    Color(red: 0.10, green: 0.42, blue: 0.66)]
    static let steamIconSymbol = "cart"

    /// Vivid gradient for an app icon, derived deterministically from a seed.
    static func iconGradient(for seed: String) -> [Color] {
        let palettes: [[Color]] = [
            [c(0x5B8DEF), c(0x2A52BE)],
            [c(0xFF7E5F), c(0xFD3A69)],
            [c(0xA86CFF), c(0x6028E0)],
            [c(0x36D1DC), c(0x1582C5)],
            [c(0x7AE582), c(0x12A150)],
            [c(0xFFB75E), c(0xED8F03)],
            [c(0xFF6A88), c(0xC9184A)],
            [c(0x4FACFE), c(0x00C2FF)],
            [c(0xF5A623), c(0xE8590C)],
            [c(0x9D7BFF), c(0x4361EE)],
        ]
        var hash = 5381
        for b in seed.utf8 { hash = ((hash << 5) &+ hash) &+ Int(b) }
        return palettes[abs(hash) % palettes.count]
    }

    // MARK: helpers

    private static func c(_ hex: Int) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }

    /// Builds a Color that resolves differently in light vs dark appearance.
    static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: 1)
        })
    }
}

/// A calm, near-neutral backdrop that adapts to appearance. Just enough tonal
/// movement for the Liquid Glass above it to refract: no rainbow orbs.
struct AppBackground: View {
    var body: some View {
        ZStack {
            // Neutral base gradient (light: paper, dark: anthracite).
            LinearGradient(colors: [Theme.adaptive(light: 0xFBFBFD, dark: 0x1E1E20),
                                    Theme.adaptive(light: 0xF0F0F4, dark: 0x161618)],
                           startPoint: .top, endPoint: .bottom)

            // A single, very faint cool wash so glass has something to bend.
            RadialGradient(colors: [Theme.accent.opacity(0.10), .clear],
                           center: .init(x: 0.85, y: 0.08),
                           startRadius: 0, endRadius: 520)
                .blendMode(.plusLighter)
        }
        .ignoresSafeArea()
    }
}
