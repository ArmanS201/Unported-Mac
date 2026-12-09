// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// In-app help shown from the Aide menu (⌘?). A real help book replaces macOS's default
/// "Aucune aide n'est disponible pour Unported" — there's no `.help` bundle, so we ship the
/// guide inside the app. Covers the whole flow: engine, adding games, Steam, Switch,
/// emulators, extensions, updates and the common gotchas (microphone, anti-cheat,
/// external-volume TCC, quarantine).
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header

                section("Démarrage", icon: "sparkles") {
                    para("Au premier lancement, téléchargez le moteur (le Game Porting Toolkit d'Apple, Wine + D3DMetal), publié avec Unported sur GitHub et vérifié avant l'installation. Si le moteur est introuvable en ligne, l'écran d'accueil propose de réessayer, puis d'utiliser un moteur construit vous-même avec engine-packager (le ⓘ explique comment).")
                    para("Le moteur est un programme Intel : sur un Mac Apple silicon, il a besoin de **Rosetta 2**, que Unported propose d'installer.")
                    para("Une fois le moteur installé, la bibliothèque s'ouvre. Vous pouvez alors ajouter vos jeux.")
                }

                section("Ajouter un jeu", icon: "plus.app") {
                    para("Glissez un fichier dans la fenêtre, ou cliquez sur **+** puis **Ajouter un fichier…** (aussi **Fichier ▸ Ajouter une app…**, ⌘O). Formats pris en charge :")
                    bullet("Windows : .exe, .msi")
                    bullet("Console / rétro : images de disque et ROMs (.cue, .iso…)")
                    bullet("Nintendo Switch : .nsp, .xci, .nca, .nro, .nso")
                    para("Chaque jeu Windows reçoit son propre préfixe Wine isolé. Unported ne fournit aucun jeu, ROM, BIOS, clé ni firmware : n'ajoutez que vos propres jeux.")
                }

                section("Installer une app Windows", icon: "arrow.down.app") {
                    para("Pour un jeu livré sous forme d'installeur (setup.exe, …) plutôt que d'un exécutable direct, cliquez sur **+** puis **Installer une app Windows…** (ou **Fichier ▸ Installer une app Windows…**, ⇧⌘O). « Ajouter un fichier… », sous le même +, ajoute directement un exécutable ou une ROM. Unported exécute l'installeur sous Wine, puis vous propose les exécutables installés à ajouter à votre bibliothèque.")
                }

                section("Jeux Steam", icon: "gamecontroller") {
                    para("La section **Steam** installe le client Steam dans un préfixe dédié. Connectez-vous, installez vos jeux, et lancez-les depuis Unported. Les jaquettes Steam apparaissent automatiquement sur les tuiles.")
                    para("La page **Système** règle le Metal HUD (images par seconde), le DLSS traduit en MetalFX et l'emplacement de Steam et de ses jeux, par exemple sur un disque externe.")
                }

                section("Jeux Nintendo Switch", icon: "n.square") {
                    para("Les jeux Switch sont lancés via **Astris** (installé à la demande). Unported lit votre bibliothèque Astris et extrait les icônes directement des ROMs.")
                    para("Quand vous ajoutez un jeu Switch à la main, Unported vous demande de confirmer qu'il s'agit d'une copie d'un jeu que vous possédez (votre cartouche, ou un achat eShop copié depuis votre console).")
                    para("Si vos ROMs sont sur un **volume externe**, macOS exige une autorisation d'accès (Réglages Système ▸ Confidentialité et sécurité ▸ Fichiers et dossiers). Sans elle, les jeux Switch n'apparaissent pas.")
                }

                section("Jeux console & rétro", icon: "opticaldisc") {
                    para("GameCube / Wii passent par **Dolphin** ; les autres systèmes par un cœur libretro intégré. Les émulateurs s'installent au premier lancement d'un jeu concerné.")
                    para("La page **Contrôles** personnalise le clavier et la manette pour chaque système. Pour reprendre une partie faite ailleurs, faites un clic droit sur la tuile du jeu ▸ **Importer une sauvegarde…**.")
                    para("**Fichier ▸ Chrono Speedrun** (⌘T) ouvre un chronomètre de speedrun.")
                }

                section("Outils et extensions", icon: "puzzlepiece.extension") {
                    para("La section **Outils** regroupe les apps Windows qui ne sont pas des jeux, et les extensions. Pour ajouter une extension, ouvrez **Outils**, cliquez sur **+** et choisissez un fichier .unportedext.")
                    para("Une extension s'exécute dans Unported avec les mêmes droits que l'app : n'installez que celles dont vous connaissez l'auteur.")
                }

                section("Mises à jour", icon: "arrow.triangle.2.circlepath") {
                    para("La page **Système** (aussi **Unported ▸ Réglages…**, ⌘,) garde le moteur GPTK et les émulateurs à jour. Quittez Steam et vos jeux Windows avant de mettre à jour le moteur : l'ancien est gardé en sauvegarde.")
                }

                section("Dépannage", icon: "wrench.and.screwdriver") {
                    bullet("Steam reste figé sans fenêtre : autorisez l'accès au micro (Réglages Système ▸ Confidentialité et sécurité ▸ Micro), puis relancez Steam.")
                    bullet("Un jeu protégé par un anti-triche noyau (Easy Anti-Cheat, BattlEye, Vanguard…) ne fonctionne pas sous Wine. Pour un jeu Steam, Unported vous prévient avant de le lancer et propose la version Mac quand elle existe.")
                    bullet("Un fichier téléchargé d'internet demande une confirmation avant son lancement : ne le lancez que si vous faites confiance à sa provenance.")
                    bullet("Jeux Switch disparus après une mise à jour d'Unported : autorisez à nouveau l'accès au volume des ROMs.")
                    bullet("Pour repartir de zéro : **Système ▸ Reconfigurer Unported** réinstalle moteur et émulateurs sans toucher à votre bibliothèque ni vos sauvegardes.")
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
                Text("Aide Unported").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.textPrimary)
                Text("Jouez à vos jeux Windows, Steam, Switch et console sur Mac.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func section(_ title: String, icon: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            content()
        }
    }

    private func para(_ text: String) -> some View {
        Text(.init(text))
            .font(.system(size: 13))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").foregroundStyle(Theme.accent)
            Text(.init(text)).font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
