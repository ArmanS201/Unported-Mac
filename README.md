<div align="center">

<img src="app/Resources/AppIcon.png" width="128" height="128" alt="Unported icon">

# Unported: game launcher for Mac

**Every game that doesn't run on your Mac, in one library.**

Windows games, Steam, Nintendo Switch, GameCube, Wii and retro consoles,
launched from a single native macOS app.

[![License: GPL-3.0-or-later](https://img.shields.io/badge/license-GPL--3.0--or--later-blue)](LICENSE)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-required-black)
![Swift](https://img.shields.io/badge/Swift-F05138)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF)

[Features](#features) · [Getting started](#getting-started) · [Your games, your copies](#your-games-your-copies) · [Contributing](CONTRIBUTING.md) · [Français](#français) · [Deutsch](#deutsch)

</div>

> [!NOTE]
> Unported is a personal project, shared to show how it works and to welcome
> contributions. The interface is in English and French. The app, signed and notarized,
> and its engine are published in the
> [releases](https://github.com/ArmanS201/Unported-Mac/releases); the app downloads the
> engine and keeps itself up to date.

## Features

| | What you get |
|---|---|
| **Windows games** | Run through Wine and Apple's D3DMetal, the graphics layer of the Game Porting Toolkit. Each game gets its own Wine prefix. Installers (`setup.exe`, `.msi`) are supported. |
| **Steam** | The Windows Steam client in its own prefix. Your installed Steam games appear in the library with their artwork and launch in one click. |
| **Nintendo Switch** | Through [Astris](https://github.com/V380-Ori/Astris.Binaries), a Ryujinx-based emulator for Apple silicon that Unported installs and keeps up to date for you. |
| **GameCube and Wii** | Through [Dolphin](https://dolphin-emu.org), installed on demand and launched straight into the game. |
| **Retro consoles** | NES, SNES, N64, Game Boy Advance, Nintendo DS, Mega Drive, PlayStation, PC Engine, Atari 2600 and Lynx, WonderSwan, Neo Geo Pocket and Virtual Boy, through libretro cores that run inside the app. |

And around the games:

- **Controls**: keyboard and controller mappings for each emulated console.
- **Speedrun timer**: splits, personal best and best segments, one timer per game.
- **Live panel** while a game runs: CPU and memory load, thermal state and play time.
  Apple's Metal HUD shows the frame rate on the game itself.
- **DLSS for Windows games**, translated to MetalFX by D3DMetal, with one switch (macOS 26 or later).
- **Your Steam library on another disk**, moved and brought back from the settings.
- **Extensions**: add your own pages to the app without rebuilding it.
- **Updates of the app itself**: a signed copy checks once a day for a new version and
  offers to install it, through [Sparkle](https://sparkle-project.org).

## How it works

```mermaid
flowchart LR
    U["Unported<br/>(SwiftUI app)"]
    U --> E["Engine<br/>Wine + D3DMetal"]
    E --> W["Windows games"]
    E --> S["Steam client<br/>and Steam games"]
    U --> A["Astris"] --> N["Nintendo Switch"]
    U --> D["Dolphin"] --> G["GameCube and Wii"]
    U --> L["libretro cores"] --> R["Retro consoles"]
```

The engine is built by [`engine-packager`](engine-packager/README.md) from CodeWeavers'
CrossOver sources of Wine, Apple's D3DMetal and a few patches of our own (Steam client
rendering, Chromium and Electron windows, Unity and Mono games, removable drives). A test
suite checks it before it is published. The app downloads it from this project's
[releases](https://github.com/ArmanS201/Unported-Mac/releases), checks its SHA-256 and
offers each new version on its *Updates* page. You can also build it yourself.

## Requirements

- A Mac with **Apple silicon** and **macOS 15 Sequoia** or later. DLSS via MetalFX needs
  macOS 26, and the Liquid Glass look appears on macOS 26 and later.
- **Rosetta 2**: the Wine engine is an Intel (x86_64) program. The app offers to install it.
- Optional, to build the app yourself: **Xcode 26**.
- Optional, to build the engine yourself: **Homebrew**, a free **Apple developer
  account** to download the Game Porting Toolkit, and about 6 GB of disk space.

## Getting started

**1. Install the app**

Download `Unported-<version>.dmg` from the latest app release (tag `v…`) in the
[releases](https://github.com/ArmanS201/Unported-Mac/releases), open it and drag Unported
into *Applications*. The app is signed and notarized by Apple. It then checks for new
versions of itself once a day and offers to install them.

On macOS 15 Sequoia, version 1.1.0 has its own file: `Unported-1.1.0-macOS15.dmg`.

<details>
<summary><b>Or build the app yourself</b></summary>

<br>

```bash
cd app && ./build.sh
```

The app is in `app/build/Unported.app`. The first build downloads
[Sparkle](https://github.com/sparkle-project/Sparkle), the update framework, and checks
it against its pinned checksum (`app/sparkle.sh`). Run the unit tests with
`app/tests/run.sh`.

</details>

**2. Install the engine**

Open Unported and choose *Download GPTK Engine*. The app downloads the engine from the
[releases](https://github.com/ArmanS201/Unported-Mac/releases) (about 240 MB), checks it
and installs it. Later versions appear in *System ▸ Updates*.

<details>
<summary><b>Or build the engine yourself</b></summary>

<br>

Download the *Game Porting Toolkit* dmg from
[Apple's developer site](https://developer.apple.com/download/all/?q=game%20porting), then:

```bash
cd engine-packager
./build.sh ~/Downloads/Game_Porting_Toolkit_X.Y.dmg
./verify.sh
```

`verify.sh` must end with `ALL CHECKS PASSED`. The first build takes about 15 minutes,
plus the downloads. Then install it with `./install-in-app.sh` (Unported closed). If the app
can't reach the releases, its welcome screen also offers *Use My Own Engine…* to
pick `engine-packager/out/game-porting-toolkit-<version>.tar.xz`.

</details>

> [!NOTE]
> The engine contains Apple's D3DMetal, distributed under Apple's own license
> (`D3DMetal-License.rtf` in the engine), for non-commercial use only. Wine is under the
> LGPL: its sources are CodeWeavers' CrossOver sources (version in
> [`engine-packager/versions.env`](engine-packager/versions.env)) with the patches in
> [`engine-packager/patches/`](engine-packager/patches).

## Your games, your copies

> [!IMPORTANT]
> Unported does not include or download any game, ROM, BIOS, console key or firmware.
> Play only games you own.

- For Nintendo Switch games, use copies you made yourself from your own console: your
  cartridges, or games you bought on the eShop. Astris asks for your own keys and
  firmware, dumped from your console. Unported asks you to confirm this each time you add
  Switch games by hand.
- Games protected by an anti-cheat system that refuses Wine are not supported. Unported
  tells you when it detects one, instead of letting the game fail.

## Repository layout

| Path | Contents |
|---|---|
| [`app/`](app) | The SwiftUI app, its build script and its unit tests |
| [`engine-packager/`](engine-packager) | Builds the Wine + D3DMetal engine and checks it |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | How to contribute, and what the project does not accept |
| [`SECURITY.md`](SECURITY.md) | How to report a security problem privately |
| [`LICENSE`](LICENSE) | GNU General Public License v3 |

## Contributing

Contributions are welcome: bug reports, fixes and game compatibility notes. Read
[CONTRIBUTING.md](CONTRIBUTING.md) first: it explains how to build and test, and what the
project does not accept. Issues and pull requests can be written in English, French or
German. To report a security problem, follow [SECURITY.md](SECURITY.md) instead of opening
an issue.

## Credits

Unported builds on the work of others. The engine published in the releases bundles some
of them, each under its own license: the texts and the exact sources are inside the engine
(`Contents/Resources/licenses`, see
[`THIRD-PARTY-NOTICES.txt`](engine-packager/THIRD-PARTY-NOTICES.txt)).

- Apple's [Game Porting Toolkit](https://developer.apple.com/games/game-porting-toolkit/)
  and D3DMetal, included unmodified in the engine under Apple's license (non-commercial
  distribution).
- [Wine](https://www.winehq.org), from the [CrossOver sources](https://www.codeweavers.com/crossover/source)
  published by CodeWeavers, with wine-mono and wine-gecko.
- [Gcenx/game-porting-toolkit](https://github.com/Gcenx/game-porting-toolkit), whose
  packaging the engine follows and reuses as a skeleton (launcher, x86_64 libraries,
  GStreamer and MoltenVK).
- [llvm-mingw](https://github.com/mstorsjo/llvm-mingw), to compile Wine's Windows parts.
- [Astris](https://github.com/V380-Ori/Astris.Binaries), [Dolphin](https://dolphin-emu.org)
  and the [libretro](https://www.libretro.com) cores, downloaded from their official
  sources when needed.
- [MoltenVK](https://github.com/KhronosGroup/MoltenVK), downloaded from its official
  releases for the cores that render with Vulkan.
- [Sparkle](https://github.com/sparkle-project/Sparkle), which updates the app, under the
  MIT license (its text ships in the app as `Contents/Resources/Sparkle-LICENSE.txt`).

## License

Copyright © 2026 ArmanS201 and Kolenzorio.

Unported is free software, licensed under the GNU General Public License, version 3 or
(at your option) any later version. See [LICENSE](LICENSE). The patches to Wine in
`engine-packager/patches/` are licensed under the GNU Lesser General Public License,
version 2.1 or later, like Wine itself.

## Trademarks

Steam is a trademark of Valve Corporation. Nintendo Switch, GameCube and Wii are
trademarks of Nintendo. Game Porting Toolkit, D3DMetal, MetalFX and macOS are trademarks of
Apple Inc. Windows and DirectX are trademarks of Microsoft Corporation. CrossOver is a
trademark of CodeWeavers. Unported is not affiliated with, endorsed or sponsored by any of
them.

---

## Français

<details>
<summary><b>Résumé en français</b></summary>

<br>

Unported est une app macOS qui réunit dans une seule bibliothèque les jeux qui ne
tournent pas sur Mac : jeux Windows (Wine et D3DMetal d'Apple), Steam, Nintendo Switch
(avec Astris), GameCube et Wii (avec Dolphin) et consoles rétro (cœurs libretro intégrés).
L'interface est en anglais et en français, selon la langue du Mac.

Il faut un Mac Apple silicon sous macOS 15 Sequoia ou plus récent (macOS 26 pour le DLSS
via MetalFX). L'app, signée et notarisée, se télécharge en
dmg dans les releases du projet et se met à jour toute seule ; on peut aussi la construire
soi-même (`app/build.sh`). Elle télécharge son moteur depuis les mêmes releases et le tient
à jour ; on peut aussi le construire soi-même (`engine-packager`, à partir du Game Porting
Toolkit d'Apple).

Unported ne fournit aucun jeu, ROM, clé ni firmware : n'y jouez qu'à vos propres jeux.
Les contributions sont bienvenues, voir [CONTRIBUTING.md](CONTRIBUTING.md). Licence
GPL-3.0-or-later.

</details>

## Deutsch

<details>
<summary><b>Zusammenfassung auf Deutsch</b></summary>

<br>

Unported ist eine macOS-App, die Spiele, die nicht auf dem Mac laufen, in einer einzigen
Bibliothek zusammenführt: Windows-Spiele (Wine und Apples D3DMetal), Steam, Nintendo
Switch (mit Astris), GameCube und Wii (mit Dolphin) sowie Retro-Konsolen (integrierte
libretro-Cores). Die Benutzeroberfläche ist auf Englisch und Französisch, je nach Sprache des Mac.

Benötigt wird ein Mac mit Apple Silicon und macOS 15 Sequoia oder neuer (macOS 26 für DLSS
über MetalFX). Die signierte und notarisierte App
gibt es als dmg in den Releases des Projekts; sie aktualisiert sich selbst. Man kann sie auch
selbst bauen (`app/build.sh`). Ihre Engine lädt die App aus denselben Releases herunter und
hält sie aktuell; man kann sie auch selbst bauen (`engine-packager`, aus Apples Game Porting
Toolkit).

Unported liefert keine Spiele, ROMs, Schlüssel oder Firmware: Bitte nur eigene Spiele
verwenden. Beiträge sind willkommen, siehe [CONTRIBUTING.md](CONTRIBUTING.md). Lizenz
GPL-3.0-or-later.

</details>
