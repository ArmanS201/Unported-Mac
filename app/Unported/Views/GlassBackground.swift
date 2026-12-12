// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Liquid Glass on macOS 26 and later, a translucent material on macOS 15.
/// `glassEffect` does not exist before macOS 26; every card and panel goes through
/// this modifier so the app keeps one look per system without `#available` everywhere.
extension View {
    @ViewBuilder
    func glassBackground(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular,
                        in: .rect(cornerRadius: cornerRadius))
        } else {
            background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                }
        }
    }
}

extension View {
    /// `GlassEffectContainer` on macOS 26 and later (glass shapes blend together),
    /// the plain content on macOS 15.
    @ViewBuilder
    func inGlassContainer(spacing: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }

    /// `.glass` / `.glassProminent` button styles on macOS 26 and later,
    /// `.bordered` / `.borderedProminent` on macOS 15.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

extension View {
    /// macOS 26 and later: no toolbar background, a soft fade over the scrolled content
    /// keeps the toolbar controls legible. macOS 15 has no such fade, so the standard
    /// toolbar background stays.
    @ViewBuilder
    func softToolbarEdge() -> some View {
        if #available(macOS 26.0, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}
