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

            Text("Bienvenue dans Unported")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.bottom, 6)
            Text("Lancez vos applications et jeux Windows sur votre Mac.")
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

    // MARK: Primary path — one-click install

    @ViewBuilder private var installCTA: some View {
        VStack(spacing: 12) {
            // `AppLibrary.load()` drops a managed engine without a valid version marker,
            // so offering it here would loop back to this screen at every launch.
            if EngineManager.isCurrentVersionInstalled {
                Button {
                    library.setEnvironment(EngineManager.environment())
                } label: {
                    Label("Utiliser le moteur GPTK installé", systemImage: "checkmark.seal.fill")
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
                    Label("Télécharger le moteur GPTK \(release.version)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)

                Text("Game Porting Toolkit d'Apple (Wine + D3DMetal), environ 240 Mo, vérifié avant l'installation. D3DMetal est distribué sous la licence d'Apple, pour un usage non commercial.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            } else if !engine.hasCheckedOnline {
                Button {} label: {
                    Label("Recherche du moteur en ligne…", systemImage: "arrow.triangle.2.circlepath")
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
                 ? "Aucun moteur n'est publié en ligne pour le moment. Réessayez plus tard."
                 : "Impossible de joindre GitHub pour télécharger le moteur. Vérifiez votre connexion à Internet, puis réessayez.")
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
                    Text("Nouvelle tentative…")
                } else {
                    Image(systemName: "arrow.clockwise")
                    Text("Réessayer")
                }
            }
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large).buttonStyle(.borderedProminent).tint(Theme.accent)
        .disabled(engine.isCheckingUpdate)

        if engine.lookupFailures >= 2 {
            HStack(spacing: 6) {
                Button("Utiliser mon propre moteur…") {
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
                .help("Comment construire son propre moteur")
                .popover(isPresented: $showOwnEngineHelp, arrowEdge: .bottom) { ownEngineHelp }
            }
        }
    }

    private var ownEngineHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Construire son propre moteur").font(.system(size: 13, weight: .semibold))
            Text("1. Téléchargez le Game Porting Toolkit (fichier .dmg) sur le site développeur d'Apple, avec un compte développeur gratuit.")
            Text("2. Dans le dossier engine-packager du code source d'Unported, lancez ./build.sh suivi du chemin du .dmg, puis ./verify.sh. Il faut Homebrew, environ 6 Go d'espace libre et une quinzaine de minutes.")
            Text("3. Revenez ici, cliquez sur « Utiliser mon propre moteur… » et choisissez le fichier out/game-porting-toolkit-<version>.tar.xz.")
            Text("Le détail est dans engine-packager/README.md.").foregroundStyle(Theme.textSecondary)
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
                Text("Téléchargement du moteur… \(Int(p * 100)) %").font(.system(size: 14, weight: .semibold))
            case .verifying:
                ProgressView().controlSize(.large)
                Text("Vérification de l'intégrité…").font(.system(size: 14, weight: .semibold))
            case .extracting:
                ProgressView().controlSize(.large)
                Text("Installation du moteur…").font(.system(size: 14, weight: .semibold))
                Text("Cela peut prendre un moment.").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            default:
                ProgressView().controlSize(.large)
                Text("Préparation…").font(.system(size: 14, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30).padding(.horizontal, 24)
        .background(RoundedRectangle(cornerRadius: Theme.rLg).fill(Color.secondary.opacity(0.10)))
    }

    // MARK: Advanced — bring your own GPTK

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
                    Text("J'ai déjà GPTK installé")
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
                            Label("Utiliser l'installation Homebrew détectée", systemImage: "checkmark.seal")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.borderless).tint(Theme.accent)
                    }

                    Text("Ou déposez un dossier contenant déjà `wine64` (GPTK Homebrew, build communautaire, etc.) :")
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
                Text("Vérification…").font(.system(size: 13, weight: .semibold))
            case .needsWine:
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(Theme.warning)
                Text("Dossier Apple reconnu, mais sans `wine64`")
                    .font(.system(size: 13, weight: .semibold)).multilineTextAlignment(.center)
                Text("Utilisez plutôt le moteur proposé ci-dessus.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                Button("Réessayer") { dropPhase = .idle }.buttonStyle(.borderless).tint(Theme.accent)
            case .error(let msg):
                Image(systemName: "xmark.circle.fill").font(.system(size: 24)).foregroundStyle(Theme.warning)
                Text(msg).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                Button("Réessayer") { dropPhase = .idle }.buttonStyle(.borderless).tint(Theme.accent)
            case .idle:
                Image(systemName: isTargeted ? "arrow.down.circle.fill" : "folder")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(isTargeted ? Theme.accent : Theme.textSecondary)
                Text(isTargeted ? "Relâchez pour configurer" : "Glissez un dossier ici")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isTargeted ? Theme.accent : Theme.textPrimary)
                Text("ou cliquez pour parcourir").font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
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
        panel.prompt = "Choisir"
        panel.message = "Sélectionnez un dossier contenant wine64"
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
                dropPhase = .error("Ce dossier ne contient pas wine64.")
            }
        }
    }
}
