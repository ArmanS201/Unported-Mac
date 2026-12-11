// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// The Liquid-Glass squircle app icon: real cover art when we have it (e.g. a Steam
/// game's local library capsule), otherwise a colored gradient tile with a specular
/// highlight, a light-catching rim and the app initials, plus the signature shadow.
struct AppIconView: View {
    let initials: String
    let gradient: [Color]
    /// Cover art for this game, if available. When set, it replaces the gradient +
    /// initials (aspect-filled and cropped to the squircle).
    var artwork: NSImage? = nil
    var size: CGFloat = 92
    /// SF Symbol drawn instead of the initials (e.g. "cart" for Steam; no third-party logos).
    var symbol: String? = nil

    private var radius: CGFloat { size * 0.226 } // Apple squircle ≈ 22.6%
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    var body: some View {
        ZStack {
            if let artwork {
                // Cover art: fill the square and crop the overflow to the squircle.
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            } else {
                // Base gradient
                shape.fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))

                // Specular highlight + bottom shade
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(0.30), location: 0.0),
                    .init(color: .white.opacity(0.0), location: 0.32),
                    .init(color: .black.opacity(0.12), location: 1.0),
                ], startPoint: .top, endPoint: .bottom))

                // Light-catching rim
                shape.strokeBorder(.white.opacity(0.55), lineWidth: 0.5)

                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.52, weight: .regular))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                } else {
                    Text(initials)
                        .font(.system(size: size * 0.41, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
                }
            }
        }
        .frame(width: size, height: size)
        // The one signature product shadow.
        .shadow(color: .black.opacity(0.18), radius: 7, x: 0, y: 8)
        .shadow(color: .black.opacity(0.12), radius: 2, x: 0, y: 2)
    }
}

extension AppIconView {
    init(app: WindowsApp, artwork: NSImage? = nil, size: CGFloat = 92) {
        // The Steam client gets the same cart tile as the Steam page, not "ST".
        if app.id == SteamManager.appID {
            self.init(initials: app.initials, gradient: Theme.steamIconGradient,
                      artwork: artwork, size: size, symbol: Theme.steamIconSymbol)
        } else {
            self.init(initials: app.initials, gradient: Theme.iconGradient(for: app.name),
                      artwork: artwork, size: size)
        }
    }
}

/// Big header icon for a destination page (Steam, Astris): the app's own icon
/// when we can resolve it (drawn with its own shape + the signature product shadow),
/// otherwise the branded gradient squircle with initials as a fallback.
struct StoreIconView: View {
    let logo: NSImage?
    let initials: String
    let gradient: [Color]
    var size: CGFloat = 88
    /// SF Symbol for the fallback tile instead of the initials.
    var symbol: String? = nil

    var body: some View {
        if let logo {
            Image(nsImage: logo)
                .resizable().interpolation(.high)
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.18), radius: 7, x: 0, y: 8)
                .shadow(color: .black.opacity(0.12), radius: 2, x: 0, y: 2)
        } else {
            AppIconView(initials: initials, gradient: gradient, size: size, symbol: symbol)
        }
    }
}
