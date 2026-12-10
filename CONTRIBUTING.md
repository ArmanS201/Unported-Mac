# Contributing to Unported

Thanks for helping. These rules keep the project clean and legally safe for everyone
who uses it. You can write issues and pull requests in English, French or German.

## What you can send

### Your own work only

- Only send code, text or images that you wrote yourself, or that you have the right to
  send under a license that is compatible with GPL-3.0-or-later.
- Do not copy code from another project unless its license allows it. If you do, name the
  project, its license and the exact source (repository and commit) in the pull request
  and in the file.
- Never send leaked code, code taken from a decompiled program, or anything covered by an
  NDA or a developer agreement (including Apple, Nintendo, Microsoft or Valve SDKs).
- Code written with an AI assistant is welcome. You are responsible for it like for any
  other code: read it, understand it, test it, and make sure it follows these rules.
- No low-effort contributions ("slop"): generated code or text sent without being read,
  understood or tested, changes nobody asked for, or pull requests you cannot explain.
  They will be closed.

### Licenses

- By opening a pull request, you agree that your contribution is licensed under
  GPL-3.0-or-later, like the rest of the project.
- Patches to Wine (`engine-packager/patches/`) are licensed under LGPL-2.1-or-later,
  like Wine itself.
- You keep the copyright on what you wrote.

## What the project does not accept

- Console keys, firmware, BIOS files, ROMs, game files, or links to download them.
- Code that helps to play games you do not own: piracy, bypassing a license check,
  sharing accounts or downloading paid content for free.
- Code that bypasses or hides from an anti-cheat system.
- Logos, icons or artwork of other companies (Steam, Nintendo, Microsoft, Apple and
  others). Use the plain name and a neutral system symbol instead.
- Personal data or machine-specific paths (your user name, your disks, your accounts).

If you are not sure whether something is acceptable, open an issue and ask first.

## How to work

### Build and test

- App: `app/build.sh` builds `Unported.app`, and `app/tests/run.sh` runs the unit tests.
  Both must pass.
- Engine: `engine-packager/build.sh` with Apple's Game Porting Toolkit dmg, then
  `engine-packager/verify.sh`, which must end with `ALL CHECKS PASSED`. See
  `engine-packager/README.md`.

### Code style

- Start every new source file with its license line, for example
  `// SPDX-License-Identifier: GPL-3.0-or-later` (or `#` in a shell script, after the
  shebang).
- Follow the style of the code around your change.
- Keep pure logic in files with no UI dependencies, so `app/tests/run.sh` can test it.

### Interface text

- Write interface text in English in the Swift code. SwiftUI literals (`Text("…")`,
  `Button("…")`, …) are localized automatically; any other text shown to the user goes
  through `String(localized: "…")`.
- Translations live in `app/Resources/<language>.lproj/Localizable.strings`, keyed by the
  English text (French is in `fr.lproj`). When you add or change a text, you can add or
  update its translations, keeping the same placeholders (`%@`, `%lld`). This is optional:
  a text with no translation is shown in English.
- Translations into other languages are welcome: add a `<language>.lproj` folder with a
  `Localizable.strings` and an `InfoPlist.strings`, like `fr.lproj`.
- Diagnostic logs (`NSLog`) stay in English only.

### Pull requests

- One topic per pull request, with commits that each do one thing.
- Explain what you changed and why.
- Say how you tested it: macOS version, Mac model, and the games or apps you tried.
- For a bug fix, describe the problem as you saw it before the fix.

## Behavior

Be respectful and patient with other contributors, and keep discussions about the
code. The [code of conduct](CODE_OF_CONDUCT.md) says what is expected, what is not
accepted, and how to report a problem.

## Security

Do not report a security problem in a public issue. Follow [SECURITY.md](SECURITY.md) to
report it privately.
