# Contributing to Simulacro

## Setting up

macOS 26 and Xcode 27. No external dependencies.

```bash
./check.sh    # format lint + tests; must pass before opening a pull request
./run.sh      # builds, assembles .build/Simulacro.app and opens it
```

`TestApp/` is a minimal iOS app for testing each feature in the simulator without depending on a real app: `TestApp/build.sh` builds and installs it. `TestAppFlutter/` is the same for what a Flutter app does its own way (it needs Flutter installed). Both have leaks and freezes on purpose, next to screens that have none, to check the Memory tab.

## Where everything is

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the Mac app and the injected library talk to each other. Read it before changing a file name in `/tmp`, a command or a JSON key: both sides must change together.

| Path | Responsibility |
|---|---|
| `Sources/Simulacro/App/SimulacroApp.swift` | Launch, menu bar menu and the floating window that follows the simulator |
| `Sources/Simulacro/App/PanelModel.swift` | The state, and the actions on the simulator. What it does for one area is an extension next to that area: `PanelModel+Captures`, `+Windows`, `Monitor/PanelModel+Sessions`, `+Inspector`, `+ScreenShots`, `Flows/PanelModel+Flows` |
| `Sources/Simulacro/Panel/PanelView.swift` | The panel |
| `Sources/Simulacro/Monitor/MonitorView.swift` | The monitor window and its tabs bar |
| `Sources/Simulacro/Monitor/NetworkView.swift`, `ConsoleView.swift`, `ScreenView.swift` | The Network, Logs and Inspector tabs; `MonitorParts.swift` holds what they share |
| `Sources/Simulacro/Flows/` | Flows: the text format (`Flow`), the map of screens (`FlowMap`), the tab (`FlowsView`), its board (`FlowBoard`; where everything goes is worked out in `FlowBoardLayout`, without a screen), the details column (`FlowDetails`) and the run bar (`FlowRunBar`) |
| `Sources/Simulacro/Settings/SettingsView.swift`, `Prefs.swift` | Settings and preferences |
| `Sources/Simulacro/App/Models.swift`, `MockRule.swift` | Data types: requests, messages, sessions, apps; mocked responses |
| `Sources/Simulacro/Command/CLI.swift` | The terminal command: reading the words (`CLI.Call`) and handing them to a handler. Handlers are in `CLI+Sessions`, `CLI+Simulator` and `CLI+Flows`; the help, in `CLI+Help` |
| `Sources/Simulacro/Monitor/Inspection.swift` | View inspection: what was tapped and its source file |
| `Sources/Simulacro/Simulator/Simctl.swift`, `CameraFeed.swift` | `simctl`, GIF and capture from the Mac's camera |
| `Injected/Flutter/` | What an app made with Flutter needs of its own, and nothing else: a fix for Flutter goes here, never as a branch in the native files when it can be avoided |
| `Injected/` | Objective-C library (plus one Swift file, `Reflect.swift`) loaded inside the simulator app: camera, network, logs, web views, commands (shake, memory) and screen inspection |
| `Localization/` | Translations |
| `Tests/SimulacroTests/` | Tests, one file per area |

## Rules

- **English everywhere in the code:** code, comments and identifiers are written in English.
- **One responsibility per file.** Logic that can be tested without a screen or a simulator goes in pure functions (see `CLI.select`, `NetworkView.pretty`, `PanelModel.conditions(adding:)`) and gets its test.
- **Every fixed bug leaves a regression test** that fails if the bug comes back. Its comment says what went wrong.
- **The minimum that works.** No new dependencies and no abstractions for a single use. A deliberate shortcut carries a `// ponytail:` comment naming its limit and when to lift it.
- **Only Apple's public tools:** `simctl`, AVFoundation, loading libraries in the simulator.
- **UI strings:** the code refers to every user-facing string by a semantic key (`Text("panel.allow")`, `L("panel.allow")`), and each key must be present in BOTH `Localization/en.lproj/Localizable.strings` and `Localization/es.lproj/Localizable.strings`. `run.sh` fails if a key is missing from either table, is not used in the code, or is used in the code but not defined.
- **Adding a language:** add another `.lproj` folder under `Localization/` with the same keys and list it in `CFBundleLocalizations` in `Info.plist`.
- **Accessibility:** every icon-only button carries `accessibilityLabel` and `help`; state is never conveyed by color alone.
- **The panel asks for sizes in whole points** (`WholePoints`). After touching it, check the layout with `SIMULACRO_SNAPSHOT=/tmp/panel.png .build/debug/Simulacro`.
- **Errors are shown, not swallowed.** A failed `simctl` call puts its own message in the panel. `try?` is only for a failure that is expected and harmless (removing a file that may not exist); say why next to it when it is not obvious. No `try!`, `as!` or `!` on anything that comes from outside the program: files, JSON, command output, arguments.
- **The injected library must never take the app down.** It runs inside someone else's process: guard every private selector or key (`respondsToSelector:`, `@try`), never put a value that may be `nil` into a literal, bound every file read, and never block the main thread. A feature that cannot work turns itself off.
- **Swift 6 language mode:** a data race does not compile. State lives on the main actor; send plain `Sendable` values across threads. Do not quiet a warning with `nonisolated(unsafe)` or `@unchecked Sendable`.
- **Formatting is automatic:** `swift format -i -r Sources Tests TestApp Package.swift` (rules in `.swift-format`). `./check.sh` fails on anything the formatter would change. It covers Swift only; in `Injected/` follow the style of the file you touch.
- **Verify the library in TestApp without touching the screen:** `echo testapp://photo > /tmp/testapp-open` runs the same shortcut as the link; in `TestAppFlutter/` it is `echo all > /tmp/testapp-flutter-open`. When checking for a crash, compare the process id before and after and count the reports in `~/Library/Logs/DiagnosticReports`.

## Changelog and versions

- A change someone using Simulacro would notice adds a line to `CHANGELOG.md`, under `[Unreleased]`, in Added, Changed or Fixed, below the heading of its area (`#### Flows`). It starts with a short title: `- **What it is.** The detail.` The What’s New window is made from it, and a test checks the shape; a new area also needs its name and icon in `WhatsNewView.areas`.
- Versions are `X.Y.Z` ([Semantic Versioning](https://semver.org/)): Z for fixes only, Y when there is something new. While it is 0.x, a Y may also change how something works, and the changelog says so.

### Releasing

1. On GitHub, **Actions ▸ Prepare release ▸ Run workflow**, with the number (`0.2.0`). It creates the branch `chore/release-0.2.0`, where `[Unreleased]` has become `[0.2.0]` with today's date, and its summary has the link to open the pull request. (By hand: `./bump.sh 0.2.0` on a branch.)
2. Open that pull request, read the notes once as someone who does not know the code, and merge it.
3. The **Release** action sees the new version in `main`, runs `./release.sh` and leaves a **draft** release with the zip and the notes.
4. Download that zip, open it on a Mac, and press **Publish**. That creates the tag `v0.2.0`.

If the draft has something wrong, fix it in `main` and run **Release** again by hand: it replaces the draft. A version that was published is never replaced: the fix is the next one.

The action signs the app with a Developer ID certificate and has Apple notarize it. It needs these secrets of the repository (**Settings ▸ Secrets and variables ▸ Actions**), and stops if they are missing. A pull request from a fork never sees them.

| Secret | What it is |
|---|---|
| `DEVELOPER_ID_P12` | The "Developer ID Application" certificate with its private key, exported as `.p12`, in Base64 |
| `DEVELOPER_ID_PASSWORD` | The password of that `.p12` |
| `NOTARY_KEY` | The text of the App Store Connect API key (`.p8`), a team key with the Developer role |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER` | Its Key ID and its Issuer ID |

## Reporting a bug or an idea

Open an [issue](https://github.com/resand/simulacro/issues/new/choose); its form asks for what is needed. For something large, open the issue before writing the code, so the work is not wasted if it does not fit. A security problem never goes in an issue: see [SECURITY.md](SECURITY.md).

**Do not attach session files, HAR files or databases of a real app:** they hold its tokens and its users' data. Reproduce it in `TestApp/` if you can.

## Branches and pull requests

`main` is the only permanent branch, and it always builds and passes `./check.sh`. The **Check** action runs it, and builds the app, on every pull request. Everything else is a short branch that starts from `main`, comes back through a pull request and is deleted. There is no `develop`: what is not released yet is what `[Unreleased]` in the changelog lists.

1. Fork the repository and clone your fork (with write access, a branch here is enough).
2. Create a branch named after what it does:

   | Prefix | For | Example |
   |---|---|---|
   | `feature/` | Something new | `feature/websocket-in-flutter` |
   | `fix/` | A bug | `fix/panel-off-screen` |
   | `docs/` | Only documents | `docs/connect-by-code` |
   | `chore/` | Build, tests, clean-up | `chore/faster-tests` |

3. Make the change, with its test and its line in `CHANGELOG.md`, and run `./check.sh`.
4. Open the pull request against `main`, one per change. Say what it does, how you tested it (command and result) and what you could not test. Write `Fixes #12` to close its issue. If the injected library changes, test it in TestApp.
5. It is merged with **squash**: one commit per pull request, whose title is the pull request's. Write that title as an order: "Add…", "Fix…".
