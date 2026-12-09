# Security policy

## Reporting a vulnerability

**Do not report a security problem in a public issue, pull request or discussion.**

Report it privately through GitHub: open the **Security** tab of this repository, then
**Report a vulnerability**. Only the maintainers can read the report.

Please include:

- what the problem is and what an attacker could do with it;
- the steps to reproduce it, or a proof of concept;
- the commit or version you tested, your macOS version and your Mac model;
- whether the problem is already public, or known to others.

You can write in English, French or German.

## What happens next

Unported is maintained by two people in their free time, so there is no guaranteed
response time. We read every report, tell you whether we can reproduce it, and keep you
informed while we work on a fix. Please give us a reasonable time to fix it before you
disclose it publicly. Once it is fixed, we credit you in the fix, unless you prefer not to
be named.

## Supported versions

There is no release of the app yet. Only the latest commit of the `main` branch and the
latest engine release are supported: please check that the problem still exists there
before reporting it.

## Scope

In scope, the code of this repository:

- the app (`app/`), including how it downloads, checks and starts the emulators,
  libretro cores and MoltenVK it installs, and how it finds, downloads, checks and
  installs the engine;
- the engine build scripts and the Wine patches (`engine-packager/`);
- extension loading.

Out of scope, to report to their own projects instead:

- Wine, CrossOver, Apple's Game Porting Toolkit and D3DMetal;
- Astris, Dolphin, the libretro cores and MoltenVK themselves;
- Steam, and the games you run.

Things that work as designed and are not vulnerabilities:

- **Extensions** run inside the app with the same rights as the app. Installing an
  extension means trusting its author, and the app warns about it before installing one.
- **Windows programs** run under Wine with your user's rights. Wine is not a sandbox: run
  only programs you trust.
- The app is not sandboxed, so that it can reach your game folders and drives.
