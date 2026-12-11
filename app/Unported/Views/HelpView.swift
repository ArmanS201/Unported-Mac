// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// In-app help shown from the Help menu (⌘?). A real help book replaces macOS's default
/// "Help isn't available for Unported": there's no `.help` bundle, so we ship the
/// guide inside the app. Covers the whole flow: engine, adding games, Steam, Switch,
/// emulators, extensions, updates and the common gotchas (microphone, anti-cheat,
/// external-volume TCC, quarantine).
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header

                section("Getting Started", icon: "sparkles") {
                    para("On first launch, download the engine (Apple's Game Porting Toolkit, Wine + D3DMetal), published with Unported on GitHub and verified before installation. If the engine can't be found online, the welcome screen offers to try again, then to use an engine you built yourself with engine-packager (the ⓘ explains how).")
                    para("The engine is an Intel program: on a Mac with Apple silicon it needs **Rosetta 2**, which Unported offers to install.")
                    para("Once the engine is installed, the library opens. You can then add your games.")
                }

                section("Add a Game", icon: "plus.app") {
                    para("Drag a file into the window, or click **+** then **Add a File…** (also **File ▸ Add App…**, ⌘O). Supported formats:")
                    bullet("Windows: .exe, .msi")
                    bullet("Console / retro: disc images and ROMs (.cue, .iso…)")
                    bullet("Nintendo Switch: .nsp, .xci, .nca, .nro, .nso")
                    para("Each Windows game gets its own isolated Wine prefix. Unported provides no games, ROMs, BIOS, keys or firmware: only add your own games.")
                }

                section("Install a Windows App", icon: "arrow.down.app") {
                    para("For a game that comes as an installer (setup.exe, …) rather than a ready-to-run executable, click **+** then **Install Windows App…** (or **File ▸ Install Windows App…**, ⇧⌘O). “Add a File…”, under the same +, adds an executable or a ROM directly. Unported runs the installer under Wine, then offers the installed executables to add to your library.")
                }

                section("Steam Games", icon: "gamecontroller") {
                    para("The **Steam** section installs the Steam client in a dedicated prefix. Sign in, install your games, and launch them from Unported. Steam artwork appears on the tiles automatically.")
                    para("The **System** page sets the Metal HUD (frames per second), DLSS translated to MetalFX, and where Steam and its games are stored, for example on an external drive.")
                }

                section("Nintendo Switch Games", icon: "n.square") {
                    para("Switch games are launched through **Astris** (installed on demand). Unported reads your Astris library and extracts icons directly from the ROMs.")
                    para("When you add a Switch game by hand, Unported asks you to confirm that it is a copy of a game you own (your cartridge, or an eShop purchase copied from your console).")
                    para("If your ROMs are on an **external volume**, macOS requires access permission (System Settings ▸ Privacy & Security ▸ Files & Folders). Without it, Switch games don't appear.")
                }

                section("Console & Retro Games", icon: "opticaldisc") {
                    para("GameCube / Wii run through **Dolphin**; other systems through a built-in libretro core. Emulators are installed the first time you launch a game that needs them.")
                    para("The **Controls** page customizes the keyboard and controller for each system. To continue a game played elsewhere, right-click the game's tile ▸ **Import a Save…**.")
                    para("**File ▸ Speedrun Timer** (⌘T) opens a speedrun stopwatch.")
                }

                section("Tools and Extensions", icon: "puzzlepiece.extension") {
                    para("The **Tools** section holds Windows apps that aren't games, and extensions. To add an extension, open **Tools**, click **+** and choose a .unportedext file.")
                    para("An extension runs inside Unported with the same rights as the app: only install extensions whose author you know.")
                }

                section("Updates", icon: "arrow.triangle.2.circlepath") {
                    para("The **System** page (also **Unported ▸ Settings…**, ⌘,) keeps the GPTK engine and the emulators up to date. Quit Steam and your Windows games before updating the engine: the previous one is kept as a backup.")
                    para("Unported checks for a new version of itself once a day. When one is out, it shows what changed and offers to install it, then restarts. **Unported ▸ Check for Updates…** checks right away.")
                }

                section("Troubleshooting", icon: "wrench.and.screwdriver") {
                    bullet("Steam hangs without a window: allow microphone access (System Settings ▸ Privacy & Security ▸ Microphone), then relaunch Steam.")
                    bullet("A game protected by a kernel anti-cheat (Easy Anti-Cheat, BattlEye, Vanguard…) does not work under Wine. For a Steam game, Unported warns you before launching it and offers the Mac version when there is one.")
                    bullet("A file downloaded from the internet asks for confirmation before it launches: only launch it if you trust where it came from.")
                    bullet("Switch games gone after an Unported update: allow access to the ROMs volume again.")
                    bullet("To start over: **System ▸ Reconfigure Unported** reinstalls the engine and emulators without touching your library or your saves.")
                }
            }
            .padding(32)
            .frame(maxWidth: 620, alignment: .leading)
        }
        .frame(minWidth: 560, minHeight: 520)
        .background(AppBackground())
    }

    private var header: some View {
        HStack(spacing: 16) {
            if let icon = NSImage(named: "AppIcon") {
                Image(nsImage: icon).resizable().frame(width: 56, height: 56)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Unported Help").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.textPrimary)
                Text("Play your Windows, Steam, Switch and console games on a Mac.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, icon: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            content()
        }
    }

    private func para(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bullet(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(Theme.accent)
            Text(text).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
