// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Grid tile of an installed extension in "Outils".
struct ExtensionTile: View {
    let item: InstalledExtension
    let onOpen: () -> Void
    let onUninstall: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 12) {
                Image(systemName: item.manifest.symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: Theme.iconGradient(for: item.id),
                                             startPoint: .top, endPoint: .bottom)))
                Text(item.manifest.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(item.manifest.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 176)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Theme.rLg))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Afficher dans le Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
            Divider()
            Button("Désinstaller", action: onUninstall)
        }
    }
}

/// Destination page of an extension: same toolbar as the Steam and Astris pages (the
/// extension adds nothing to it), with the way back inside the page.
struct ExtensionPageView: View {
    let item: InstalledExtension
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onBack) {
                Label("Outils", systemImage: "chevron.left")
                    .frame(minHeight: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 28)
            .padding(.top, 12)

            if let controller = load() {
                ExtensionHost(controller: controller)
            } else {
                ContentUnavailableView {
                    Label("Extension indisponible", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("\(item.manifest.title) n'a pas pu se charger. Installez une version compatible avec ce Mac.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func load() -> NSViewController? {
        try? ExtensionManager.shared.viewController(for: item)
    }
}

/// Embeds the extension's controller. The controller outlives this view, so it goes in a
/// container that gives it back when the page closes.
private struct ExtensionHost: NSViewControllerRepresentable {
    let controller: NSViewController

    func makeNSViewController(context: Context) -> NSViewController {
        let container = NSViewController()
        container.view = NSView()
        container.addChild(controller)
        let view = controller.view
        view.translatesAutoresizingMaskIntoConstraints = false
        container.view.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.view.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.view.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.view.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.view.trailingAnchor),
        ])
        return container
    }

    func updateNSViewController(_ container: NSViewController, context: Context) {}

    static func dismantleNSViewController(_ container: NSViewController, coordinator: ()) {
        container.children.forEach {
            $0.view.removeFromSuperview()
            $0.removeFromParent()
        }
    }
}

/// Confirmation and notices of the extension manager.
struct ExtensionPrompts: ViewModifier {
    @Bindable var manager: ExtensionManager

    func body(content: Content) -> some View {
        content
            .alert(item: $manager.pendingInstall) { pending in
                Alert(title: Text("Installer \(pending.manifest.title) ?"),
                      message: Text("Cette extension s'exécutera dans Unported, avec les mêmes accès que l'app. N'installez que des extensions de confiance."),
                      primaryButton: .default(Text("Installer")) {
                          Task { await manager.confirmInstall(pending) }
                      },
                      secondaryButton: .cancel(Text("Annuler")))
            }
            .alert("Extensions", isPresented: Binding(
                get: { manager.notice != nil },
                set: { if !$0 { manager.notice = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(manager.notice ?? "")
            }
    }
}
