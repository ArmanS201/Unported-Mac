// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct WelcomeView: View {
    @Environment(AppLibrary.self) private var library
    @State private var engine = EngineManager()

    // Manual-drop validation states (advanced path).
    enum DropPhase: Equatable { case idle, validating, needsWine, error(String) }
    @State private var dropPhase: DropPhase = .idle
    @State private var isTargeted = false
    @State private var showAdvanced = false
    @State private var showOwnEngineHelp = false

    private var homebrewWine: String? { EngineDiscovery.homebrewWine() }
    private var engineBusy: Bool {
        engine.isBusy
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 40)
                panel.frame(width: 540).padding(40)
                Spacer(minLength: 40)
            }
            .frame(maxWidth: .infinity, minHeight: 680)
        }
        .task { await engine.refreshUpdateStatus() }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            appLogo
                .padding(.bottom, 20)

            Text("Welcome to Unported")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.bottom, 6)
            Text("Run your Windows apps and games on your Mac.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 28)

            if engineBusy {
                installProgress
            } else {
                installCTA
                advancedSection.padding(.top, 8)
            }
        }
        .padding(40)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.r2xl))
    }

    /// The bundled app logo (falls back to a generated squircle if missing).
    @ViewBuilder private var appLogo: some View {
        if let logo = NSImage(named: "AppIcon") {
            Image(nsImage: logo)
                .resizable()
                .interpolation(.high)
                .frame(width: 92, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 92 * 0.226, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 7, x: 0, y: 8)
                .shadow(color: .black.opacity(0.12), radius: 2, x: 0, y: 2)
        } else {
            AppIconView(initials: "U",
                        gradient: [Color(red: 0.36, green: 0.55, blue: 0.96), Theme.accent],
                        size: 92)
        }
    }

    // MARK: Primary path (one-click install)

    @ViewBuilder private var installCTA: some View {
        VStack(spacing: 12) {
            // `AppLibrary.load()` drops a managed engine without a valid version marker,
            // so offering it here would loop back to this screen at every launch.
            if EngineManager.isCurrentVersionInstalled {
                Button {
                    library.setEnvironment(EngineManager.environment())
                } label: {
                    Label("Use the Installed GPTK Engine", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)
            } else if let release = engine.latestRelease {
                Button {
                    Task {
                        if let env = await engine.downloadAndInstall(release) { library.setEnvironment(env) }
                    }
                } label: {
                    Label("Download GPTK Engine \(release.version)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

                Text("Apple's Game Porting Toolkit (Wine + D3DMetal), about 240 MB, verified before installation. D3DMetal is distributed under Apple's license, for non-commercial use.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            } else if !engine.hasCheckedOnline {
                Button {} label: {
                    Label("Looking for the engine online…", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(true)
            } else {
                lookupFailed
            }

            if case .failed(let msg) = engine.phase {
                Text(msg).font(.system(size: 12)).foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center).padding(.top, 4)
            }
        }
    }

    /// No engine found online: say so, offer to retry, and once a retry has failed too,
    /// offer to install an engine the user built (with how to build one behind the ⓘ).
    @ViewBuilder private var lookupFailed: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text(engine.lastLookupReachedGitHub
                 ? "No engine has been published online yet. Try again later."
                 : "Can't reach GitHub to download the engine. Check your internet connection, then try again.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }

        // The retry stays in place (spinner in the button) instead of swapping the
        // whole panel for the "searching" state, so the layout doesn't jump.
        Button {
            Task { await engine.refreshUpdateStatus(minimumDuration: .milliseconds(800)) }
        } label: {
            HStack(spacing: 8) {
                if engine.isCheckingUpdate {
                    ProgressView().controlSize(.small)
                    Text("Retrying…")
                } else {
                    Image(systemName: "arrow.clockwise")
                    Text("Try Again")
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)
        .disabled(engine.isCheckingUpdate)

        if engine.lookupFailures >= 2 {
            HStack(spacing: 6) {
                Button("Use My Own Engine…") {
                    Task {
                        if let env = await engine.chooseAndInstall() { library.setEnvironment(env) }
                    }
                }
                .buttonStyle(.bordered)

                Button {
                    showOwnEngineHelp.toggle()
                } label: {
                    Image(systemName: "info.circle").font(.system(size: 14))
                }
                .buttonStyle(.borderless)
                .help("How to build your own engine")
                .popover(isPresented: $showOwnEngineHelp, arrowEdge: .bottom) { ownEngineHelp }
            }
        }
    }

    private var ownEngineHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Build Your Own Engine").font(.system(size: 13, weight: .semibold))
            Text("1. Download the Game Porting Toolkit (.dmg file) from Apple's developer website, with a free developer account.")
            Text("2. In the engine-packager folder of Unported's source code, run ./build.sh followed by the path to the .dmg, then ./verify.sh. You need Homebrew, about 6 GB of free space and roughly fifteen minutes.")
            Text("3. Come back here, click “Use My Own Engine…” and choose the file out/game-porting-toolkit-<version>.tar.xz.")
            Text("Details are in engine-packager/README.md.").foregroundStyle(Theme.textSecondary)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 320, alignment: .leading)
        .padding(16)
    }

    // MARK: Install progress

    private var installProgress: some View {
        VStack(spacing: 14) {
            switch engine.phase {
            case .downloading(let p):
                ProgressView(value: p).frame(width: 280)
                Text("Downloading the engine… \(Int(p * 100))%").font(.system(size: 14, weight: .semibold))
            case .verifying:
                ProgressView().controlSize(.large)
                Text("Verifying integrity…").font(.system(size: 14, weight: .semibold))
            case .extracting:
                ProgressView().controlSize(.large)
                Text("Installing the engine…").font(.system(size: 14, weight: .semibold))
                Text("This may take a moment.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            default:
                ProgressView().controlSize(.large)
                Text("Preparing…").font(.system(size: 14, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30).padding(.horizontal, 24)
        .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(Color.secondary.opacity(0.10)))
    }

    // MARK: Advanced (bring your own GPTK)

    private var advancedSection: some View {
        // A plain DisclosureGroup only toggles on its tiny chevron on macOS (clicking
        // the label text does nothing), so we drive the expansion with a full-width
        // button whose entire row is clickable.
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showAdvanced.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(showAdvanced ? 90 : 0))
                    Text("I already have GPTK installed")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(Theme.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showAdvanced {
                VStack(alignment: .leading, spacing: 14) {
                    if let wine = homebrewWine {
                        Button {
                            let dir = URL(fileURLWithPath: wine).deletingLastPathComponent()
                            let env = EngineDiscovery.inspect(folder: dir)
                            if env.isValid { library.setEnvironment(env) }
                        } label: {
                            Label("Use the Detected Homebrew Installation", systemImage: "checkmark.seal")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.borderless).tint(Theme.accent)
                    }

                    Text("Or drop a folder that already contains `wine64` (Homebrew GPTK, a community build, etc.):")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    dropZone
                }
                .padding(.top, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder private var dropZone: some View {
        let stroke: Color = {
            switch dropPhase {
            case .idle:       return isTargeted ? Theme.accent : Theme.separator
            case .validating: return Theme.accent
            case .needsWine, .error: return Theme.warning
            }
        }()

        VStack(spacing: 10) {
            switch dropPhase {
            case .validating:
                ProgressView()
                Text("Verifying…").font(.system(size: 13, weight: .semibold))
            case .needsWine:
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(Theme.warning)
                Text("Apple folder recognized, but without `wine64`")
                    .font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center)
                Text("Use the engine offered above instead.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                Button("Try Again") { dropPhase = .idle }.buttonStyle(.borderless).tint(Theme.accent)
            case .error(let msg):
                Image(systemName: "xmark.circle.fill").font(.system(size: 24)).foregroundStyle(Theme.warning)
                Text(msg).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                Button("Try Again") { dropPhase = .idle }.buttonStyle(.borderless).tint(Theme.accent)
            case .idle:
                Image(systemName: isTargeted ? "arrow.down.circle.fill" : "folder")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(isTargeted ? Theme.accent : Theme.textSecondary)
                Text(isTargeted ? "Release to Set Up" : "Drag a Folder Here")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isTargeted ? Theme.accent : Theme.textPrimary)
                Text("or click to browse").font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22).padding(.horizontal, 20)
        .background(RoundedRectangle(cornerRadius: Theme.rMd)
            .fill(isTargeted ? Theme.accent.opacity(0.08) : Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: Theme.rMd)
            .strokeBorder(stroke, style: StrokeStyle(lineWidth: 1.5,
                                                     dash: (dropPhase == .idle && !isTargeted) ? [6] : [])))
        .contentShape(Rectangle())
        .onTapGesture { if dropPhase == .idle { browse() } }
        .dropDestination(for: URL.self) { urls, _ in
            if let folder = urls.first { validate(folder); return true }
            return false
        } isTargeted: { t in if dropPhase == .idle { isTargeted = t } }
        .animation(.easeInOut(duration: 0.2), value: isTargeted)
        .animation(.easeInOut(duration: 0.25), value: dropPhase)
    }

    // MARK: Actions

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Select a folder that contains wine64")
        if panel.runModal() == .OK, let url = panel.url { validate(url) }
    }

    private func validate(_ folder: URL) {
        isTargeted = false
        dropPhase = .validating
        Task {
            let env = await Task.detached { EngineDiscovery.inspect(folder: folder) }.value
            if env.isValid {
                library.setEnvironment(env)
            } else if env.toolkitScriptPath != nil {
                dropPhase = .needsWine
            } else {
                dropPhase = .error(String(localized: "This folder does not contain wine64."))
            }
        }
    }
}
