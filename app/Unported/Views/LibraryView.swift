// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

enum LibrarySection: String, CaseIterable, Identifiable {
    case all, running, recent, pc, switchGames, retro, tools, steam, astris, controls, updates
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All Apps")
        case .running: String(localized: "Running")
        case .recent: String(localized: "Recent")
        case .pc: "PC"
        case .switchGames: "Switch"
        case .retro: String(localized: "Retro")
        case .tools: String(localized: "Tools")
        case .steam: "Steam"
        case .astris: "Astris"
        case .controls: String(localized: "Controls")
        case .updates: String(localized: "Updates")
        }
    }
    var heading: String {
        switch self {
        case .all: String(localized: "All Applications")
        case .running: String(localized: "Running Apps")
        case .recent: String(localized: "Recently Used")
        case .pc: String(localized: "PC Games")
        case .switchGames: String(localized: "Switch Games")
        case .retro: String(localized: "Retro Games")
        case .tools: String(localized: "Tools")
        case .steam: "Steam"
        case .astris: "Astris"
        case .controls: String(localized: "Controls")
        case .updates: String(localized: "Updates")
        }
    }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .running: "play.circle"
        case .recent: "clock"
        case .pc: "desktopcomputer"
        case .switchGames: "gamecontroller"
        case .retro: "memorychip"
        case .tools: "wrench.and.screwdriver"
        case .steam: "cart"
        case .astris: "gamecontroller.circle"
        case .controls: "gamecontroller.fill"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
}

struct LibraryView: View {
    @Environment(AppLibrary.self) private var library
    @Environment(\.openWindow) private var openWindow

    @State private var section: LibrarySection = .all
    @State private var search = ""
    /// The extension whose page replaces the grid while the section stays "Tools".
    @State private var activeExtensionID: String?
    private var extensions: ExtensionManager { .shared }
    @State private var launching: LaunchSession?
    /// Live launch sessions kept by app id, so the running HUD can re-open the
    /// status/log panel on demand.
    @State private var sessions: [UUID: LaunchSession] = [:]
    /// When each running app started, for the HUD's play-time counter.
    @State private var runStartedAt: [UUID: Date] = [:]
    /// The running app whose live HUD (system load + play time) is shown.
    @State private var hudApp: WindowsApp?
    @State private var showAdd = false
    /// Extension picked in an add sheet. Its confirmation waits for the sheet to close:
    /// an alert raised while a sheet is closing gets lost.
    @State private var pickedExtension: URL?
    /// A file picked in the Add sheet, added once the sheet is gone (an ownership
    /// alert can't show while the sheet is still on screen).
    @State private var pickedApp: URL?
    /// Switch games waiting for the ownership confirmation (SwitchOwnership).
    @State private var pendingSwitchGames: [URL] = []
    @State private var showInstall = false
    @State private var dropTargeted = false
    @State private var quarantineApp: WindowsApp?
    /// A Steam game about to be handed to Steam although it ships a kernel anti-cheat
    /// (BattlEye, EAC…) that cannot load under Wine: asks before letting it fail.
    @State private var antiCheatPrompt: AntiCheatPrompt?
    @State private var settingsApp: WindowsApp?
    @State private var infoApp: WindowsApp?
    /// Result of the last save import: drives a confirmation/error alert.
    @State private var saveImportReport: SaveImportReport?
    @State private var steam = SteamManager()
    @State private var engine = EngineManager()
    /// Polls for the Windows Steam client while it counts as running (see
    /// `watchSteamClient`). nil when no watcher is active.
    @State private var steamWatcher: Task<Void, Never>?
    /// Shared emulator manager (Astris/Dolphin install + update state).
    private var emulators: EmulatorManager { .shared }
    /// Auto-detected Steam library games (transient: re-scanned, never persisted).
    @State private var steamGames: [WindowsApp] = []
    /// Switch games found in the user's Astris library (transient: re-scanned, never
    /// persisted). De-duplicated against manually-added apps by ROM path.
    @State private var astrisGames: [WindowsApp] = []

    var body: some View {
        NavigationSplitView {
            SidebarView(section: sidebarSection, engine: engine, emulators: emulators,
                        steamGames: steamGames, astrisGames: astrisGames)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        } detail: {
            detailContent
                // No toolbar background: macOS otherwise draws a hard-edged band over
                // the scrolled content when the pointer is over the toolbar. A soft
                // fade keeps the toolbar controls legible instead.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .navigationTitle("")
                .toolbar { toolbarContent }
        }
        .task { await emulators.refreshAstrisUpdateStatus() }
        .task { refreshSteamGames() }
        // A Steam client left alive by a previous Unported session shows up as running
        // from the start (and is watched until it quits).
        .task { if WineRunner.isSteamClientRunning() { adoptRunningSteamClient() } }
        // Coming back from Steam (a game was installed or removed there) → re-scan.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshSteamGames()
        }
        .task { refreshAstrisGames() }
        // Extract the embedded icon of every Windows game/app so its tile shows the real
        // icon instead of initials. Cached on disk; re-runs when the library changes.
        .task(id: library.apps.map(\.id)) {
            let paths = library.apps
                .filter { $0.platform == .windows && !$0.isSteamGame }
                .map(\.exePath)
            WindowsIconStore.shared.prefetch(paths)
        }
        .onReceive(NotificationCenter.default.publisher(for: .unportedAddApp)) { _ in
            showAdd = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .unportedInstallApp)) { _ in
            showInstall = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .unportedGoToSection)) { note in
            if let target = note.object as? LibrarySection {
                section = target
                activeExtensionID = nil
            }
        }
        // Leaving a searchable section clears any query so it doesn't linger hidden.
        .onChange(of: section) {
            activeExtensionID = nil
            if !showsSearch { search = "" }
        }
        .modifier(ExtensionPrompts(manager: extensions))
        .overlay { if dropTargeted { dropOverlay } }
        .dropDestination(for: URL.self) { urls, _ in
            addExecutables(urls); return true
        } isTargeted: { dropTargeted = $0 }
        .sheet(item: $launching) { session in
            let canRetry = session.app.platform == .windows
                && session.app.id != SteamManager.appID
                && !session.app.compatibilityRenderer
            LaunchSheet(session: session,
                        onClose: { launching = nil },
                        onRetryCompatibility: canRetry ? {
                            library.setCompatibilityRenderer(session.app, true)
                            library.running.remove(session.app.id)
                            launching = nil
                            performLaunch(library.current(session.app))
                        } : nil)
        }
        .sheet(isPresented: $showAdd, onDismiss: handlePickedFile) {
            if section == .tools {
                AddExtensionSheet { pickedExtension = $0 }
            } else {
                AddAppSheet { url in
                    if url.pathExtension.lowercased() == ExtensionManifest.fileExtension {
                        pickedExtension = url
                    } else {
                        pickedApp = url
                    }
                }
            }
        }
        .sheet(isPresented: $showInstall) {
            InstallAppSheet()
        }
        .sheet(item: $settingsApp) { app in
            GameSettingsSheet(app: library.current(app)) { settingsApp = nil }
        }
        .sheet(item: $infoApp) { app in
            AppInfoSheet(app: library.current(app)) { infoApp = nil }
        }
        .alert(saveImportReport?.title ?? "", isPresented: Binding(
            get: { saveImportReport != nil },
            set: { if !$0 { saveImportReport = nil } })
        ) {
            if let report = saveImportReport, let backup = report.backup {
                Button("Show Old Save") {
                    NSWorkspace.shared.activateFileViewerSelecting([backup])
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveImportReport?.message ?? "")
        }
        .sheet(item: $hudApp) { app in
            let session = sessions[app.id]
            // Force-quit is per-game (kills its prefix's Wine tree); never offer it for
            // Steam (shared prefix → would kill Steam and every Steam game).
            let canForceQuit = !app.isSteamGame && app.id != SteamManager.appID
            RunningGameHUD(app: library.current(app),
                           startedAt: runStartedAt[app.id],
                           onShowLog: session.map { s in { hudApp = nil; launching = s } },
                           onForceQuit: canForceQuit ? { forceQuitGame(app) } : nil,
                           onClose: { hudApp = nil })
        }
        .confirmationDialog(antiCheatPrompt.map { String(localized: "\($0.finding.kind.rawValue) detected") } ?? "",
                            isPresented: Binding(get: { antiCheatPrompt != nil },
                                                 set: { if !$0 { antiCheatPrompt = nil } }),
                            titleVisibility: .visible,
                            presenting: antiCheatPrompt) { prompt in
            if prompt.hasMacVersion == true {
                Button("Play the Native macOS Version (Steam)") {
                    openNativeSteamInstall(appID: prompt.app.steamAppID ?? "")
                    antiCheatPrompt = nil
                }
            }
            Button("Launch Anyway via Steam", role: .destructive) {
                performSteamLaunch(prompt.app); antiCheatPrompt = nil
            }
            Button("Cancel", role: .cancel) { antiCheatPrompt = nil }
        } message: { prompt in
            Text(prompt.message)
        }
        .confirmationDialog("File Downloaded from the Internet",
                            isPresented: Binding(get: { quarantineApp != nil },
                                                 set: { if !$0 { quarantineApp = nil } }),
                            titleVisibility: .visible,
                            presenting: quarantineApp) { app in
            Button("Launch Anyway", role: .destructive) { performLaunch(app); quarantineApp = nil }
            Button("Cancel", role: .cancel) { quarantineApp = nil }
        } message: { app in
            Text("\(app.exeName) was downloaded from the internet. Only launch it if you trust where it came from.")
        }
        .modifier(SwitchOwnershipAlert(pending: $pendingSwitchGames) { urls in
            for url in urls { library.addApp(library.makeApp(from: url)) }
        })
    }

    // MARK: Content pane

    private var activeExtension: InstalledExtension? {
        extensions.installed.first { $0.id == activeExtensionID }
    }

    /// Clicking "Tools" in the sidebar also leaves an extension page.
    private var sidebarSection: Binding<LibrarySection> {
        Binding(get: { section }, set: { activeExtensionID = nil; section = $0 })
    }

    /// The search bar only belongs in the library/category browsing sections: not on
    /// the Steam/Astris/System/Controls destination pages, which aren't a grid of apps.
    private var showsSearch: Bool {
        switch section {
        case .tools: activeExtension == nil
        case .all, .running, .recent, .pc, .switchGames, .retro: true
        default: false
        }
    }

    /// `content` with the toolbar search field attached only in browsing sections.
    @ViewBuilder private var detailContent: some View {
        if showsSearch {
            content.searchable(text: $search, placement: .toolbar,
                               prompt: "Search the library")
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        if section == .tools, let item = activeExtension {
            ExtensionPageView(item: item) { activeExtensionID = nil }
        } else if section == .updates {
            UpdatesView(engine: engine, emulators: EmulatorManager.shared)
        } else if section == .controls {
            InputMappingView()
        } else if section == .steam {
            SteamView(manager: steam,
                      isRunning: library.running.contains(SteamManager.appID),
                      onInstall: installSteam,
                      onLaunch: launchSteam,
                      onLaunchNative: launchNativeSteam,
                      onShow: showSteamClient,
                      onShowNative: SteamManager.showNativeSteam,
                      onInstallNative: installNativeSteam,
                      onRepair: repairSteam,
                      onAllowUpdate: allowSteamUpdate,
                      onRemove: removeSteam)
        } else if section == .astris {
            AstrisView(manager: emulators,
                       onInstall: installAstris,
                       onUpdate: updateAstris,
                       onOpen: openAstris,
                       onRemove: removeAstris)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    // "Tools" always shows the grid: it carries the built-in
                    // speedrun-chrono tile even when no tool app was added yet.
                    if visibleApps.isEmpty && section != .tools {
                        emptyState
                    } else {
                        grid
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(.clear)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Library")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(Theme.accent)
            Text(section.heading)
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var subtitle: String {
        // "Tools" carries the built-in Speedrun Timer and the extension tiles on top of
        // any added tools, so count them too: otherwise the header understates the grid.
        let n = visibleApps.count + (section == .tools ? 1 + extensions.installed.count : 0)
        var s = n == 1 ? String(localized: "1 item") : String(localized: "\(n) items")
        if !library.running.isEmpty { s += " · " + String(localized: "\(library.running.count) running") }
        return s
    }

    /// "Add a Game" / "Add an Extension" / "Add an App" depending on the section.
    private var addTitle: String {
        switch section {
        case .pc, .switchGames, .retro: String(localized: "Add a Game")
        case .tools: String(localized: "Add an Extension")
        default:     String(localized: "Add an App")
        }
    }

    /// Drop hint under the add tile, matching `addTitle`'s wording.
    private var addSubtitle: String {
        switch section {
        case .pc, .switchGames, .retro: String(localized: "Drag a game here")
        case .tools:                    String(localized: "Drag a .unportedext file here")
        default:                        String(localized: "Drag an app or a game here")
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            // The speedrun chrono lives in "Tools": its ONLY dedicated entry
            // point. Per-game chronos open from each game tile's context menu.
            if section == .tools {
                SpeedrunTile { openWindow(id: "speedrun", value: SpeedrunLaunch.general) }
                ForEach(extensions.installed) { item in
                    ExtensionTile(item: item,
                                  onOpen: { activeExtensionID = item.id },
                                  onUninstall: { extensions.uninstall(item) })
                }
            }
            ForEach(visibleApps) { app in
                AppTileView(app: app,
                            isRunning: library.running.contains(app.id),
                            onLaunch: { launch(app) },
                            onRemove: { library.removeApp(app) },
                            onToggleCompat: { library.setCompatibilityRenderer(app, !app.compatibilityRenderer) },
                            onToggleDesktop: { library.setVirtualDesktop(app, !app.virtualDesktop) },
                            onShowSaves: {
                                // Retro saves live in our own Saves/<core> folder, not
                                // in a Wine prefix: reveal whichever applies.
                                let url = app.platform == .console
                                    ? (try? RetroSaveImport.slots(for: app).directory)
                                        ?? EmulatorCoreManager.savesDir
                                    : library.savesURL(for: app)
                                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(url)
                            },
                            onChooseEmulator: { chooseEmulator(for: app, thenLaunch: false) },
                            onOpenSettings: { settingsApp = app },
                            onShowInfo: { infoApp = app },
                            onSpeedrun: { openWindow(id: "speedrun",
                                                     value: SpeedrunLaunch.forGame(app)) },
                            onImportSave: { url in importSave(url, for: app) })
            }
            AddTile(title: addTitle, subtitle: addSubtitle) {
                if section == .tools { showAdd = true; return }
                AddChoice.popUp(onAddFile: { showAdd = true }, onInstall: { showInstall = true })
            }
        }
    }

    /// Contextual empty-state copy: the message must fit the section (a "running" or
    /// "recent" view isn't about dragging files in, a "retro" view wants ROMs, etc.).
    private var emptyStateText: (icon: String, title: String, subtitle: String) {
        switch section {
        case .running:
            return ("play.slash", String(localized: "No Running Apps"), String(localized: "Games and apps you launch appear here while they run."))
        case .recent:
            return ("clock", String(localized: "Nothing Recent"), String(localized: "Recently used apps will appear here."))
        case .retro:
            return ("opticaldisc", String(localized: "No Retro Games"), String(localized: "Drag a ROM or a disc image (.cue, .iso…) to add it."))
        case .pc:
            return ("desktopcomputer", String(localized: "No PC Games"), String(localized: "Drag a Windows executable (.exe, .msi) to add it."))
        case .switchGames:
            return ("gamecontroller", String(localized: "No Switch Games"), String(localized: "Drag a Switch ROM (.nsp, .xci…), or install Astris to detect your library."))
        default:
            return ("square.grid.2x2", String(localized: "No Apps Here"), String(localized: "Drag a Windows app or a console / Switch game to add it."))
        }
    }

    private var emptyState: some View {
        let text = emptyStateText
        return VStack(spacing: 6) {
            Image(systemName: text.icon)
                .font(.system(size: 40)).foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 8)
            Text(text.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            Text(text.subtitle)
                .font(.system(size: 13)).foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        // Only on the app-grid sections: the "+" adds a library app, which makes no
        // sense on the Steam/Astris/System/Controls destination pages (same rule as
        // the search field, `showsSearch`).
        if showsSearch {
            ToolbarItem(placement: .primaryAction) {
                // Tools: the "+" adds an extension. Elsewhere: add a file or run an installer.
                if section == .tools {
                    Button { showAdd = true } label: { Label("Add", systemImage: "plus") }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                } else {
                    Menu {
                        AddMenuItems(onAddFile: { showAdd = true }, onInstall: { showInstall = true })
                    } label: { Label("Add", systemImage: "plus") }
                        .menuStyle(.button)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                }
            }
        }
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: Theme.rLg)
            .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8]))
            .background(Theme.accent.opacity(0.06))
            .overlay(
                Text(section == .tools ? "Release to install the extension" : "Release to add the application")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 28).padding(.vertical, 18)
                    .glassEffect(.regular, in: .rect(cornerRadius: Theme.rMd))
            )
            .padding(10)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    // MARK: Data

    /// Astris library games minus any the user already added manually (matched by ROM
    /// path), so a hand-added Switch game isn't duplicated by the auto-detected tile.
    private var dedupedAstrisGames: [WindowsApp] {
        let manualPaths = Set(library.apps.map(\.exePath))
        return astrisGames.filter { !manualPaths.contains($0.exePath) }
    }

    private var visibleApps: [WindowsApp] {
        // Manually-added apps + auto-detected Steam & Astris games. The Steam *client*
        // itself is synthetic and only surfaces in the running section while it's
        // running (it lives in `library.running`, never in `library.apps`).
        var source = library.apps + steamGames + dedupedAstrisGames
        if section == .running, library.running.contains(SteamManager.appID) {
            source.append(SteamManager.syntheticApp())
        }
        let filtered = source.filter { app in
            switch section {
            case .running:     if !library.running.contains(app.id) { return false }
            case .pc:          if !(app.platform == .windows && app.category == .game) { return false }
            case .switchGames: if app.platform != .nintendoSwitch { return false }
            case .retro:       if app.platform != .console { return false }
            case .tools:       if app.category != .tool { return false }
            case .recent:      if app.lastUsedDate == nil { return false }
            case .steam, .astris, .updates, .controls: return false
            case .all:         break
            }
            return search.isEmpty || app.name.localizedCaseInsensitiveContains(search)
        }
        // "Recent" reads best most-recent-first.
        if section == .recent {
            return filtered.sorted { ($0.lastUsedDate ?? .distantPast) > ($1.lastUsedDate ?? .distantPast) }
        }
        return filtered
    }

    // MARK: Actions

    /// True when the user explicitly set their own emulator for this game.
    private func hasCustomEmulator(_ app: WindowsApp) -> Bool {
        app.needsEmulator && !app.emulatorMissing
    }

    private func launch(_ app: WindowsApp) {
        // Already running → open its live HUD (system load + play time) instead of
        // relaunching or, for the Steam client, doing nothing.
        if library.running.contains(app.id) {
            hudApp = app
            return
        }
        // The Steam client tile only appears while Steam is already running: it's a
        // status indicator, not a launch button (clicking would spawn a 2nd Steam).
        if app.id == SteamManager.appID { return }
        // Auto-detected Steam game → hand off to the running Steam client.
        if app.isSteamGame {
            launchSteamGame(app)
            return
        }
        // Built-in libretro core handles this ROM format → open the integrated
        // native player window. Phase 1: GB/GBC/GBA via mGBA. Skips entirely
        // when the user picked their own emulator for this game.
        if !hasCustomEmulator(app),
           let spec = EmulatorCoreManager.core(forExtension: app.exeURL.pathExtension) {
            library.markUsed(app)
            openWindow(id: "emulator",
                       value: EmulatorLaunch(romPath: app.exePath, coreID: spec.id, appID: app.id))
            return
        }
        // A built-in (external `.app`) emulator handles this format → run straight
        // away (auto-installs on first use). A user-set custom emulator always
        // takes priority.
        if !hasCustomEmulator(app), EmulatorManager.canAutoEmulate(app) {
            performLaunch(app)
            return
        }
        // Switch / unsupported console formats with no emulator → ask for one.
        if app.emulatorMissing {
            chooseEmulator(for: app, thenLaunch: true)
            return
        }
        // Warn before running Windows executables that came from the internet.
        if app.platform == .windows, app.isFromInternet {
            quarantineApp = app
        } else {
            performLaunch(app)
        }
    }

    /// Kill the whole Wine process tree for this game (closes any sibling left over,
    /// e.g. the virtual-desktop `explorer` host), then clear its running state.
    private func forceQuitGame(_ app: WindowsApp) {
        if let winePath = library.environment?.winePath {
            WineRunner.forceQuitPrefix(library.prefixURL(for: app), winePath: winePath)
        }
        library.running.remove(app.id)
        runStartedAt[app.id] = nil
        hudApp = nil
    }

    private func performLaunch(_ app: WindowsApp) {
        guard let env = library.environment else { return }
        library.markUsed(app)
        let id = app.id
        let session: LaunchSession
        if !hasCustomEmulator(app), EmulatorManager.canAutoEmulate(app) {
            session = WineRunner.shared.launchConsoleAuto(app) { [library] in
                library.running.remove(id)
            }
        } else {
            session = WineRunner.shared.launch(app, env: env) { [library] in
                library.running.remove(id)
            }
        }
        if case .failed = session.phase {
            // Never started: no running indicator, no HUD session/start time.
        } else {
            library.running.insert(id)
            sessions[id] = session
            runStartedAt[id] = Date()
        }
        launching = session
    }

    private func handlePickedFile() {
        if let url = pickedExtension {
            pickedExtension = nil
            extensions.requestInstall(url)
        }
        if let url = pickedApp {
            pickedApp = nil
            addExecutables([url])
        }
    }

    private func addExecutables(_ urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == ExtensionManifest.fileExtension {
            extensions.requestInstall(url)
        }
        let supported = urls.filter { WindowsApp.supportedExtensions.contains($0.pathExtension.lowercased()) }
        let split = SwitchOwnership.split(supported, switchExtensions: WindowsApp.nintendoSwitchExtensions)
        for url in split.others { library.addApp(library.makeApp(from: url)) }
        // Switch games are added only once the player confirms they own them.
        if !split.switchGames.isEmpty { pendingSwitchGames = split.switchGames }
        dropTargeted = false
    }

    /// Prompt for the emulator that should open this console/Switch game: either a
    /// native macOS app (.app, recommended, far faster) or a Windows emulator (.exe).
    private func chooseEmulator(for app: WindowsApp, thenLaunch: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.applicationBundle]
        if let exe = UTType(filenameExtension: "exe") { types.append(exe) }
        panel.allowedContentTypes = types + [.data]
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Emulator for your \(app.platform.label) games: a native macOS app (.app, recommended) or a Windows emulator (.exe)")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        library.setEmulator(app, path: url.path)
        if thenLaunch { performLaunch(library.current(app)) }
    }

    // MARK: Save import

    /// Import a save from another emulator into a retro game's slot. `source` is nil
    /// when the user picked the menu item (we open a panel); non-nil when they dropped
    /// a file on the tile.
    private func importSave(_ source: URL?, for app: WindowsApp) {
        guard let url = source ?? pickSaveFile(for: app) else { return }
        do {
            let outcome = try RetroSaveImport.importSave(from: url,
                                                         into: app,
                                                         isRunning: library.running.contains(app.id))
            saveImportReport = .success(outcome, gameName: app.name)
        } catch {
            saveImportReport = .failure(error)
        }
    }

    private func pickSaveFile(for app: WindowsApp) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        // OpenEmu's .oesavestate is a directory bundle, so directories must be
        // selectable, but not traversable, or picking one would open it instead.
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Import")
        panel.message = String(localized: "Save to import for “\(app.name)”: .srm, .sav, .state, .oesavestate…")
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    // MARK: Astris (Nintendo Switch)

    /// Download & install the managed Astris copy (no-op if one is already present).
    /// Mirrors the Steam "install" action: a one-click setup from its destination page.
    private func installAstris() {
        Task { await emulators.ensure(EmulatorManager.astris) { _ in } }
    }

    /// Update the managed Astris copy to the latest GitHub release.
    private func updateAstris() {
        Task { await emulators.updateAstris() }
    }

    /// Open Astris as a standalone app (no ROM): its own library/UI, like launching
    /// Steam. Brought to the front if already running (LaunchServices won't duplicate it).
    private func openAstris() {
        guard let url = EmulatorManager.resolvedApp(for: EmulatorManager.astris) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    /// Delete the Astris copy Unported downloaded; its Switch games leave the library.
    private func removeAstris() {
        Task {
            if await emulators.removeManaged(EmulatorManager.astris) { refreshAstrisGames() }
        }
    }

    // MARK: Steam

    /// Delete the Windows client's prefix (client, games, local saves); its games
    /// leave the library.
    private func removeSteam() {
        Task {
            guard await steam.removeWindowsClient(winePath: library.environment?.winePath) else { return }
            steamWatcher?.cancel()
            steamWatcher = nil
            library.running.remove(SteamManager.appID)
            sessions[SteamManager.appID] = nil
            refreshSteamGames()
        }
    }

    private func installSteam() {
        guard let env = library.environment else { return }
        Task { await steam.install(env: env) }
    }

    /// Download and install Valve's native macOS Steam, then launch it.
    private func installNativeSteam() {
        Task {
            if await steam.installNative() { launchNativeSteam() }
        }
    }

    /// Launch the user's existing native macOS Steam (used by default when present).
    private func launchNativeSteam() {
        guard let url = SteamManager.nativeSteamURL() else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }

    private func launchSteam() {
        if let session = startSteamClient() {
            launching = session
        } else if library.running.contains(SteamManager.appID) {
            // Already up, or just adopted from a previous Unported session: show it.
            showSteamClient()
        }
    }

    /// "Show Steam (Windows)": activates the running client's window. While it has
    /// none yet (Steam takes 1 to 2 min to show it under Unported), shows the live launch
    /// sheet instead of silently ignoring the click.
    private func showSteamClient() {
        if SteamManager.showWindowsClient() { return }
        if let current = sessions[SteamManager.appID] { launching = current }
    }

    /// Un-stick a Steam client self-update frozen at a percentage: force-quit the whole
    /// Steam prefix (kills the stalled bootstrapper + its hung download thread), then
    /// **inhibit the self-update bootstrapper** (`steam.cfg`) so the relaunch boots with
    /// the client it already has instead of looping on the same stuck download: the
    /// standard Wine fix. Logins and game downloads are unaffected; reversible from the
    /// Steam page. Safe here because a *stuck updating* Steam has no games running to lose.
    private func repairSteam() {
        restartSteamClient { SteamManager.inhibitClientAutoUpdate() }
    }

    /// Re-enable Steam's client self-update (removes `steam.cfg`), then relaunch so it
    /// updates to the latest client. The inverse of `repairSteam`'s inhibit.
    private func allowSteamUpdate() {
        restartSteamClient { SteamManager.allowClientAutoUpdate() }
    }

    /// Stop the Steam client, apply `change` to its prefix, then start it again:
    /// only once every Steam process is really gone. `wineserver -k` is asynchronous:
    /// relaunching on a fixed delay used to race it and start a second `steam.exe`
    /// next to the dying one (two IPC servers, webhelper relaunch loop, no window).
    private func restartSteamClient(change: @escaping () -> Void) {
        guard let env = library.environment, let winePath = env.winePath else { return }
        steamWatcher?.cancel()
        steamWatcher = nil
        library.running.remove(SteamManager.appID)
        sessions[SteamManager.appID] = nil
        Task {
            let stopped = await WineRunner.forceQuitSteamAndWait(winePath: winePath)
            change()
            guard stopped else { return }   // still alive: never stack a 2nd client
            if let session = startSteamClient() { launching = session }
        }
    }

    /// Start the Windows Steam client and track it. Returns the launch session, or nil
    /// if the environment is missing or a Steam client is already alive: a second
    /// `steam.exe` in the same prefix collides with the first one's IPC objects and
    /// neither shows a window. Steam takes 1–2 minutes to show its window under Unported,
    /// so "Launch" during that wait must be a no-op, not a second launch.
    @discardableResult
    private func startSteamClient() -> LaunchSession? {
        guard let env = library.environment else { return nil }
        if library.running.contains(SteamManager.appID) { return nil }
        if WineRunner.isSteamClientRunning() {
            adoptRunningSteamClient()
            return nil
        }
        let app = SteamManager.syntheticApp()
        let session = WineRunner.shared.launchSteam(app: app, env: env) { [self] in
            steamClientDidExit()
        }
        if case .failed = session.phase {
            // Never started: no running indicator, no HUD session/start time.
        } else {
            library.running.insert(SteamManager.appID)
            sessions[SteamManager.appID] = session
            runStartedAt[SteamManager.appID] = Date()
            // The spawned `steam.exe` is only the bootstrapper: the real client is a
            // process Unported doesn't own, so its end is detected by polling. Steam needs
            // a moment to appear in the process list after the spawn.
            watchSteamClient(graceSeconds: 30)
        }
        return session
    }

    /// A Steam client alive from a previous Unported session (the wineserver outlives us):
    /// adopt it as running so the tile and the game hand-off know about it, and watch
    /// it so the running state clears when it quits; otherwise "Launch Steam" stayed a
    /// no-op forever after the user closed Steam.
    private func adoptRunningSteamClient() {
        guard !library.running.contains(SteamManager.appID) else { return }
        library.running.insert(SteamManager.appID)
        runStartedAt[SteamManager.appID] = runStartedAt[SteamManager.appID] ?? Date()
        watchSteamClient(graceSeconds: 0)
    }

    /// Clears the Steam client's running state once it is really gone.
    private func steamClientDidExit() {
        steamWatcher?.cancel()
        steamWatcher = nil
        library.running.remove(SteamManager.appID)
        sessions[SteamManager.appID] = nil
        runStartedAt[SteamManager.appID] = nil
        // Steam may have installed/removed games while it was open → re-scan.
        refreshSteamGames()
    }

    /// Polls `isSteamClientRunning` every few seconds; two consecutive misses (Steam's
    /// bootstrapper relaunches itself, so a single one could be that gap) end the
    /// client's running state. One watcher at a time.
    private func watchSteamClient(graceSeconds: Int) {
        guard steamWatcher == nil else { return }
        steamWatcher = Task { [self] in
            try? await Task.sleep(for: .seconds(graceSeconds))
            var misses = 0
            while !Task.isCancelled {
                let alive = await Task.detached(operation: { WineRunner.isSteamClientRunning() }).value
                if alive {
                    misses = 0
                } else {
                    misses += 1
                    if misses >= 2 { break }
                }
                try? await Task.sleep(for: .seconds(3))
            }
            if !Task.isCancelled { steamClientDidExit() }
        }
    }

    /// Launch an auto-detected Steam game from Unported in one click. If Steam isn't running
    /// yet, Unported starts it automatically (the game launch then waits until Steam is
    /// logged in before handing off the `-applaunch`).
    private func launchSteamGame(_ app: WindowsApp) {
        guard let appID = app.steamAppID else { return }
        // A game that ships a kernel anti-cheat fails inside Steam with a driver error
        // (it cannot load under Wine): explain and offer the native macOS build first.
        if let dir = SteamLibrary.installDir(appID: appID, steamPrefix: SteamManager.prefixURL) {
            Task {
                let finding = await Task.detached(priority: .userInitiated) { AntiCheat.detect(installDir: dir) }.value
                guard let finding else { performSteamLaunch(app); return }
                // Already installed in the native macOS Steam: that build runs with its
                // anti-cheat, start it instead of the Windows one.
                if SteamManager.hasNativeSteam, NativeSteamLibrary.isInstalled(appID: appID),
                   let url = URL(string: "steam://rungameid/\(appID)") {
                    library.markSteamUsed(appID: appID)
                    NSWorkspace.shared.open(url)
                    return
                }
                let mac = await SteamStore.hasMacVersion(appID: appID)
                antiCheatPrompt = AntiCheatPrompt(app: app, finding: finding, hasMacVersion: mac)
            }
            return
        }
        performSteamLaunch(app)
    }

    /// Installs (or shows) the game in the native macOS Steam client, the way to play
    /// an anti-cheat game on a Mac: natively, outside Wine. Without a native Steam,
    /// the Steam page offers to install it.
    private func openNativeSteamInstall(appID: String) {
        guard DownloadValidation.isValidSteamAppID(appID) else { return }
        if SteamManager.hasNativeSteam, let url = URL(string: "steam://install/\(appID)") {
            NSWorkspace.shared.open(url)
        } else {
            section = .steam
        }
    }

    private func performSteamLaunch(_ app: WindowsApp) {
        guard let appID = app.steamAppID, let env = library.environment else { return }
        // Record the play so the game shows up in "Recent", then re-stamp the tiles.
        library.markSteamUsed(appID: appID)
        refreshSteamGames()
        // `library.running` only knows about a Steam started in THIS app session; the
        // wineserver (and Steam with it) can outlive a previous one. Check the actual
        // process too, so we neither spawn a second Steam client nor wait for a
        // login marker that an already-logged-in Steam will never re-emit.
        let steamRunning = library.running.contains(SteamManager.appID)
            || WineRunner.isSteamClientRunning()
        if !steamRunning {
            // Auto-start in the background; its own window opens. If it can't even
            // start (engine missing, Rosetta…), that's the error to show, not a
            // five-minute wait for a login that will never come.
            if let steamSession = startSteamClient(), case .failed = steamSession.phase {
                launching = steamSession
                return
            }
        }
        let id = app.id
        let onExit: @MainActor () -> Void = { [self] in
            library.running.remove(id)
            runStartedAt[id] = nil
        }
        // Every Steam game goes through Steam's own launch, publisher launchers included:
        // what breaks one under Wine is fixed in the engine, not worked around per game.
        let session = WineRunner.shared.launchSteamGame(app: app, appID: appID, env: env,
                                                        steamRunning: steamRunning,
                                                        onExit: onExit)
        if case .failed = session.phase {
            // Never started: no running indicator, no HUD session/start time.
        } else {
            library.running.insert(id)
            sessions[id] = session
            runStartedAt[id] = Date()
        }
        launching = session
    }

    /// Re-scan the Steam prefix for installed games and refresh their tiles. The
    /// VDF parse is file I/O + string work, so it runs off the main actor; only the
    /// resulting tile array hops back. Called on appear and after Steam exits: no
    /// longer on every section switch (those navigations don't change what's installed).
    private func refreshSteamGames() {
        guard SteamManager.isInstalled else {
            if !steamGames.isEmpty { steamGames = [] }
            return
        }
        let prefix = SteamManager.prefixURL
        Task {
            let games = await Task.detached(priority: .userInitiated) {
                SteamLibrary.installedGames(steamPrefix: prefix).map(WindowsApp.steamGame)
            }.value
            // Stamp each tile with its persisted last-played date so it can appear
            // in "Recent" (the tiles themselves are transient).
            steamGames = library.applyingSteamLastUsed(games)
        }
    }

    /// Scan the user's Astris library (the folders Astris is configured to watch) for
    /// Switch ROMs and surface them as tiles. Like Steam, the scan is file I/O + string
    /// work, so it runs off the main actor; only the resulting tile array hops back.
    /// Best-effort: if Astris isn't installed or has no library, this clears the tiles.
    private func refreshAstrisGames() {
        guard EmulatorManager.isAvailable(EmulatorManager.astris) else {
            if !astrisGames.isEmpty { astrisGames = [] }
            return
        }
        Task {
            let games = await Task.detached(priority: .userInitiated) {
                AstrisLibrary.installedGames().map(WindowsApp.astrisGame)
            }.value
            astrisGames = games
            // Kick off icon extraction for every Switch game on screen (auto-detected +
            // manually added). Cached on disk after the first time; tiles fill in live.
            let switchGames = (games + library.apps).filter { $0.platform == .nintendoSwitch }
            let items = switchGames.compactMap { app -> (titleID: String, romPath: String)? in
                guard let id = app.switchTitleID else { return nil }
                return (id, app.exePath)
            }
            SwitchIconStore.shared.prefetch(items)
        }
    }
}

/// What the anti-cheat dialog needs: the game, what was found, and whether the Steam
/// store sells a native macOS build (nil when the store couldn't be reached).
struct AntiCheatPrompt {
    let app: WindowsApp
    let finding: AntiCheat.Finding
    let hasMacVersion: Bool?

    var message: String {
        var lines = [AntiCheat.explanation(for: finding, gameName: app.name)]
        lines.append(String(localized: "Files found: \(finding.markers.prefix(4).joined(separator: ", "))."))
        switch hasMacVersion {
        case true: lines.append(String(localized: "Steam offers a native macOS version of this game: that is the way to play it on a Mac."))
        case false: lines.append(String(localized: "Steam does not offer a macOS version of this game."))
        default: break
        }
        return lines.joined(separator: "\n\n")
    }
}

/// Built-in tool tile in the "Tools" section: opens the floating speedrun timer.
private struct SpeedrunTile: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: "stopwatch.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 14)
                        .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.16, blue: 0.20),
                                                      Color(red: 0.05, green: 0.05, blue: 0.07)],
                                             startPoint: .top, endPoint: .bottom)))
                Text("Speedrun Timer")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("LiveSplit-style timer · splits & records")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 176)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Theme.rLg))
        }
        .buttonStyle(.plain)
    }
}

/// The trailing "add" placeholder tile in the grid.
private struct AddTile: View {
    var title: String = String(localized: "Add an App")
    var subtitle: String = String(localized: "Drag a file here")
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(Theme.accent.opacity(0.12)))
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 176)
            .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(.quaternary.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: Theme.rLg)
                .strokeBorder(Theme.separator, style: StrokeStyle(lineWidth: 1, dash: [6])))
        }
        .buttonStyle(.plain)
    }
}

/// Outcome of a save import, rendered as an alert.
///
/// Save-states get a deliberately hedged message: they're serialized by whichever
/// core wrote them, so one made in OpenEmu or RetroArch is often refused by ours.
/// Promising success there would send the user hunting for a bug that isn't one.
struct SaveImportReport {
    let title: String
    let message: String
    let backup: URL?

    static func success(_ outcome: RetroSaveImport.Outcome, gameName: String) -> SaveImportReport {
        var lines = [outcome.kind == .saveState
                     ? String(localized: "The save state was imported for “\(gameName)”.")
                     : String(localized: "The game save was imported for “\(gameName)”.")]
        if outcome.mayBeIncompatible {
            lines.append(String(localized: "Note: save states depend on the emulator that created them. If this one is refused when loading, open it in your previous emulator, save from the game's menu, then import the resulting .srm or .sav file. That format is reliable."))
        }
        if outcome.backup != nil {
            lines.append(String(localized: "The previous save was kept next to it, as .bak."))
        }
        return SaveImportReport(title: String(localized: "Save Imported"),
                                message: lines.joined(separator: "\n\n"),
                                backup: outcome.backup)
    }

    static func failure(_ error: Error) -> SaveImportReport {
        SaveImportReport(title: String(localized: "Import Failed"),
                         message: error.localizedDescription,
                         backup: nil)
    }
}

/// Asks whether the Switch games about to be added are copies of games the player
/// owns (texts in SwitchOwnership). Nothing is added on refusal.
private struct SwitchOwnershipAlert: ViewModifier {
    @Binding var pending: [URL]
    let onConfirm: ([URL]) -> Void

    func body(content: Content) -> some View {
        content.alert(SwitchOwnership.title(count: pending.count),
                      isPresented: Binding(get: { !pending.isEmpty },
                                           set: { if !$0 { pending = [] } })) {
            Button(SwitchOwnership.confirmLabel(count: pending.count)) {
                let urls = pending
                pending = []
                onConfirm(urls)
            }
            Button(SwitchOwnership.refuseLabel(count: pending.count), role: .cancel) { pending = [] }
        } message: {
            Text(SwitchOwnership.message(names: pending.map(\.lastPathComponent)))
        }
    }
}
