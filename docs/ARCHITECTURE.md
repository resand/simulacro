# Architecture

Simulacro is two programs that talk through files:

| Part | Where | Language | Runs in |
|---|---|---|---|
| The Mac app (panel, monitor, settings, command line) | `Sources/Simulacro/` | Swift, SwiftUI | macOS, as a menu bar app |
| The injected library | `Injected/` | Objective-C | Inside each connected app, in the iOS simulator |

`TestApp/` (native) and `TestAppFlutter/` are minimal iOS apps used only to verify the library. `Tests/` holds the unit tests of the Mac app.

## The Mac app

One module, one file per responsibility, in folders by area: `App/` (launch, state, data types, preferences),
`Panel/`, `Monitor/`, `Flows/`, `Settings/`, `Simulator/` (everything that talks to `simctl`, `devicectl` or the
connected app) and `Command/` (the command line and the MCP server).

**Threads.** `PanelModel` and the app delegate are `@MainActor`: all state changes on the main thread. Work that
waits (a `simctl` call, a command to the app, reading files) runs on a background queue and comes back with
`DispatchQueue.main.async`; what crosses is plain `Sendable` data, never loose JSON. Pure helpers of the model are
`nonisolated`. The package is in the Swift 6 language mode (`swift-tools-version:6.0`): a data race is a build error. `CameraFeed` is the one `@unchecked Sendable`, because its fields are confined to a
serial queue the compiler cannot see. Commands to the app are sent one at a time across processes (a file lock in
`ScreenInfo.send`), since the panel, the monitor, the command line and an MCP call share one command file.

| File | Responsibility |
|---|---|
| `SimulacroApp.swift` | Entry point (`Main` decides between app and command line), menu bar, the floating panel and how it follows the Device Hub window |
| `PanelModel.swift` | All state (`@Observable`) and the actions on the simulator. Stored properties stay here; the rest is in extensions by area: `+Captures`, `+Windows`, `+Sessions` (reading the viewed session as it grows), `+Inspector`, `+ScreenShots`, `+Flows` |
| `Update.swift` | Updates: asks GitHub for the latest release, when the app opens or when told to, and on request downloads it, checks it (digest, signature, notarization, version) and replaces the app where it is. `Updater` is how far it has got; `Settings/UpdateView.swift` shows it. The only code that uses the internet |
| `Snapshot.swift` | Drawing one view to a file for checking a layout, without acting as another copy of the app |
| `PanelView.swift` | The panel |
| `PlaceFields.swift` | Latitude and longitude, or the points of a route, in the panel and in saved locations |
| `MonitorView.swift` | The monitor window and its tabs; each tab has its file (`NetworkView`, `ConsoleView`, `ScreenView`, `DefaultsView`, `FlowsView`, `AppInfoView`) |
| `SettingsView.swift` | The settings window |
| `Settings/SavedText.swift` | Saved texts: typing one into the active field of the app, or leaving it in the simulator's clipboard; the secret ones, in the keychain |
| `MockRule.swift` | A mocked response: matching, what the library reads, and the rule made by `simulacro mock add` |
| `Decryption.swift`, `Decryptor.swift`, `DecryptView.swift` | Bodies an app encrypts itself: finding the message in a body and trying a key on it (pure, tested); the rules, their keys in the keychain and the ones the library sees; the sheet and the settings |
| `Models.swift` | Plain data read from session files and from the library (`NetEntry`, `ConsoleEntry`, `Session`, `ScreenInfo`, …) |
| `Inspection.swift` | "Inspect on Tap": what was touched and where its source is (`atos`, `nm`) |
| `CLI.swift`, `CLI+*.swift` | The `simulacro <command>` command line: `CLI.Call` reads the words, one function per command does the work, grouped by area |
| `Status.swift` | `simulacro status`, and the check of the set-up when the app opens |
| `Log.swift` | What Simulacro did and what failed, in `~/Library/Logs/Simulacro`: only words, error codes and sentences from lists, never free text (pure, tested) |
| `Simctl.swift` | Running `xcrun simctl`, output file names, GIF encoding |
| `Prefs.swift` | Preferences read outside views, and their migration |
| `CameraFeed.swift` | Captures the Mac camera and writes frames for the library |
| `Launch.swift` | Location routes, launch options (language, time zone), confirmations, and the model's app actions |
| `SharedFile.swift` | Reads and writes the files in `/tmp` the two halves share: only plain files of this user (`Injected/OwnFile.h` does the same in the library) |
| `Remote.swift` | Commands with a JSON payload for the connected app (tap, type, swipe, defaults, resend) and the accessibility check, contrast included |
| `DefaultsView.swift` | The Data tab: the connected app's user defaults |
| `Export.swift` | The button of the toolbar that copies or saves what a tab shows, the same in all of them |
| `Tools.swift`, `ToolsView.swift` | HAR export, error codes, DerivedData, build times, and their settings sections |
| `Frame.swift` | Device frame, background and proportion of a screenshot or a recording; trimming a video |
| `DesignView.swift` | Measure and compare: design overlay, grid, guides, magnifier |
| `Hardware.swift` | What only `devicectl` does on the simulator (rotation, display accommodations, biometrics), shut down, recent builds |
| `Services.swift` | Light simulator: the groups of iOS services it can start without (`launchctl disable` inside it, then a restart), and the ones it must keep |
| `Hotkeys.swift` | Global shortcuts (Carbon hot keys, no permission needed) |
| `TrimView.swift`, `ResendView.swift` | The system trimming bar for a recording; the editor of a request to send again |
| `AgentGuide.swift` | The guide for coding agents, linked from the folders where they look for one |
| `MCP.swift` | `simulacro mcp`: the command as a Model Context Protocol server on stdin/stdout |
| `Drop.swift` | A file or link handed to the simulator (dropped on the panel, or `simulacro add`): which `simctl` call its type means, or, for a document, the folder of the Files app |
| `Flow.swift`, `FlowMap.swift` | Flows: the text format (one command per line, `${NAME}` placeholders) and recorded steps to lines; the screenshots and what is known of each screen. The runner is in `CLI+Flows.swift`, in-process |
| `FlowsView.swift`, `FlowBoard.swift`, `FlowDetails.swift`, `FlowRunBar.swift` | The Flows tab. `FlowBoardLayout.swift` holds the geometry of the board: pure, tested |
| `Devices.swift` | Physical devices: translating each `simctl` action into its `devicectl` twin |
| `DeviceConsole.swift` | The logs of an app launched on a physical device, written to a session file with the device's name |
| `DeviceData.swift` | What an app keeps on a physical device: a copy of its data folder, what `devicectl` says of it, its crash reports |

Views hold no logic worth testing: anything that can be decided without a screen is a pure function in a model
file, with a test.

## The injected library

It is loaded into an app in one of two ways: `DYLD_INSERT_LIBRARIES` when the panel relaunches the app, or a
`dlopen` the developer pastes into a debug build. Its constructor (in `Camera.m`) installs each feature.

| File | What it intercepts |
|---|---|
| `Camera.m` | `AVCaptureDevice`, `AVCaptureSession`, inputs, outputs and the preview layer: a fake camera fed by the Mac. Its objects are never initialized: what they do not answer by themselves answers nothing (`SMCAnswerNothing`) |
| `Movie.m` | The movie file written from those frames, for `AVCaptureMovieFileOutput` and for the camera screen below |
| `ImagePicker.m` | The system's own camera screens: `UIImagePickerController` in camera mode, for photos and movies, and VisionKit's document scanner |
| `Network.m` | `URLSession` traffic, through an `NSURLProtocol`; also applies the simulated network condition |
| `Keys.m` | The keys the app encrypts its messages with, when it is turned on for it: `SecKeyCreate(En\|De)cryptedData`, `CCCrypt`, `CCCryptorCreate` and what CryptoKit calls inside. Interposed, so only in a library loaded at launch |
| `Web.m`, `Web.js` | Console, `fetch` and `XMLHttpRequest` of every `WKWebView` |
| `SessionLog.m` | The session file; also captures stdout and stderr |
| `Events.m` | For the Activity tab: the screen in view after each `viewDidAppear:`/`viewDidDisappear:`, taps and swipes (seen in `sendEvent:`), typing (that it happened, not the text) and the app's state notifications |
| `SystemLog.m` | `os_log` / `Logger` messages, read from the process's own `OSLogStore` |
| `Appearance.m` | Forces light/dark when the simulator does not apply it |
| `Memory.m` | What is alive: objects of each class of the app, and the screens that were closed and are still there |
| `Hangs.m` | A thread that notices when the main one stops answering, and what it was doing |
| `Inspector.m` | Commands from the Mac: shake, memory warning, describe the screen, inspect a point |
| `Agent.m` | Commands with a payload: tap, type, swipe (through public API, no synthetic touches), read and write user defaults, send a request again; dots under touches |
| `Touch.m` | A real tap, for what only answers to a gesture: a digitizer event put in the app's own event queue (private calls, each looked up before use). The fallback of `tap` when there is no control action or accessibility activation |
| `Recorder.m` | While recording, notes each touch (by the identifier or label of what is under it, described before the touch is delivered), each scroll and each text change as a flow step. Secure fields are never read |
| `WebSocket.m` | Wraps `URLSessionWebSocketTask` send, receive and close; each message is a log line with origin `websocket <url>` |

### Apps made with Flutter

Flutter draws its own screens and Dart opens its own connections, so the files above see one view and no requests. What
such an app needs lives apart, in `Injected/Flutter/`, and does nothing in any other. `SMCIsFlutter()` is the only
question (the engine's framework is in the bundle); on the Mac it is `AppKind`, which also says what does not work in
each kind, for the panel, Settings and the command alike.

| File | What it does |
|---|---|
| `Flutter.m` | Finds the engine, turns its semantics tree on (the names of what is on screen) and scrolls through it |
| `Dart.m` | Asks the Dart VM service, which every debug build already has on the Mac's loopback, for the HTTP profile; slow animations (`timeDilation`). Opens no port. The app is started paused for some tenths of a second, so the requests of its launch are kept; if one never went on, the next launch is not paused |
| `Widgets.m` | File and line of the widgets on screen, from the tree Flutter keeps for its own inspector |
| `Alive.m` | How many objects of the app's Dart classes there are, and which `State`s were disposed of and are still held, by what. Asked of the Dart VM service after collecting garbage. The packages that are neither Flutter's nor downloaded are the app's; what Flutter holds itself (the last text field used) is left out |
| `Typing.m` | Text goes through one hidden `FlutterTextInputView` for every field: which field it is, and whether it hides its text, comes from the semantics tree |
| `Sockets.m` | The simulated network: `connect` and three more calls are interposed, only for those made by Flutter's engine. A slow connection is one end of a `socketpair`, with two threads that carry it at the speed asked. Interposing only takes effect in a library loaded at launch, so not with the connection code |

Dart's requests reach the session file as the same lines as `URLSession`'s, with `"source": "flutter"`: the monitor,
flows, findings and the command need to know nothing. Mocked responses are the exception: Dart encrypts inside itself, so
only code of the app could answer in its place.

It is Objective-C on purpose: it creates AVFoundation objects with `alloc` and no `init`, catches Objective-C
exceptions around private selectors, and must not bring a second Swift runtime into someone else's app.

**This code runs inside other people's apps. It must never crash, block the main thread or throw.** The rules it
follows, each one learned from a real defect:

- A private selector or key is used only behind `respondsToSelector:` or `@try`.
- Files written by the Mac are treated as untrusted: sizes are checked before reading or mapping, and numbers are
  clamped.
- Fake AVFoundation objects (inputs, connections) are never released: the system and ARC disagree about who owns
  them, and a small leak is better than a freed object.
- A slow consumer drops work instead of queueing it (camera frames).

- A mode file (`-slow`, `-inspect`, `-network-mode`, `-mocks.json`) counts only while Simulacro keeps touching it, so a mode
  cannot outlive the Mac app. The command line ends its network mode with `keep`, because nothing is running
  to touch it.
- A response body is read up to a cap and then let go, in the app and in web views alike.

Known limits:

- An app's ephemeral sessions are forwarded through one shared ephemeral store, and a session with its own cookie
  storage is not honored: a protocol cannot see the configuration of the session that created it.
- The system log is read once a second for as long as the app runs.

## How the two sides talk

There is no socket. The simulator shares the Mac's file system, so both sides read and write plain files, and
the library polls (the simulator has no `notifyutil`).

| File | Written by | Content |
|---|---|---|
| `/tmp/simulacro-camera.bin` | Mac | Header (4 × UInt32: magic `SMCR`, width, height, counter) + BGRA pixels. The library maps it |
| `/tmp/simulacro-network-mode` | Mac | `<latency ms> <KB/s> <% failures> [keep]`. Absent, or untouched for 10 s without `keep` = normal network |
| `/tmp/simulacro-command` | Mac | `<id> <command>`: `shake`, `memory`, `screen`, `inspect <x> <y>` (a fifth word, `quiet`, leaves no outline on screen: a flow notes what its tap will land on right before a screenshot), or `<id> <command> <one-line JSON>` for `tap`, `type`, `swipe`, `defaults`, `defaults-set`. At most 32 KB, mode 0600 |
| `/tmp/simulacro-result.json` | Library | Answer to a command with a payload: `{"id", "ok", "error"?, …}`. Mode 0600 |
| `/tmp/simulacro-defaults.json` | Library | `{"id", "app", "suite", "items": [{"key", "type", "value", "truncated"}]}`; values cut at 16 KB are read-only. Mode 0600 |
| `/tmp/simulacro-touches` | Mac | Exists and touched in the last 10 s = a dot is drawn under every touch |
| `/tmp/simulacro-record` | Mac | Exists and touched in the last 10 s = touches and typing are noted as flow steps (they still reach the app) |
| `/tmp/simulacro-recording.json` | Library | The steps noted so far: `[{"do": "tap", "id", "label", "index", "x", "y"} \| {"do": "swipe", "direction", "x", "y"} \| {"do": "type", "text", "secret"} \| {"do": "return"}]`. Rewritten whole on each step. Mode 0600 |
| `/tmp/simulacro-done` | Library | The id of the last command it handled. The Mac waits up to 3 s for it; the library ignores a command whose id (the Mac clock, in ms) is over 4 s old |
| `/tmp/simulacro-screen.json` | Library | Visible controllers and accessibility elements |
| `/tmp/simulacro-touch.json` | Library | What is under the touched or inspected point |
| `/tmp/simulacro-mocks.json` | Mac | Mocked responses: `[{"method", "pattern", "status", "body", "contentType", "headers", "delay"}]`, first match wins. `headers` is an object of strings; `delay` is in ms, at most 60000, on top of the simulated network's. `method` empty = any; `pattern` is "URL contains", `*` = anything. Untouched for 10 s, over 4 MB or not valid JSON = no rules |
| `/tmp/simulacro-keys.json` | Mac | `{"apps": [bundle ids], "key"}`: whose keys to give and the public key (P-256) of this run of Simulacro. The library seals each one for it (ECIES) and writes it in the session as `{"app", "time", "sealed"}`. Mode 0600 |
| `/tmp/simulacro-slow` | Mac | Exists and touched in the last 10 s = slow animations |
| `/tmp/simulacro-inspect` | Mac | Exists and touched in the last 10 s = taps are inspected instead of delivered |
| `~/Library/Application Support/Simulacro/system-log-mode` | Mac | `all`, `errors` or `none`: which Apple-framework messages to keep |
| `~/Library/Application Support/Simulacro/Sessions/<date>-<bundle>-<pid>.jsonl` | Library | One file per run of a connected app |

A session file is JSON lines. The first line is the header, `{"session": {app, name, pid, start}}`; then one
line per finished request (method, URL, headers and bodies both ways, status, error, milliseconds) or per log
message (`{"console": {level, message, page, origin}}`), or per event (`{"event": {kind, title, detail}}`). An event carries data, never sentences; the Mac words it. A `tap` or
`typing` (or `return`, the return key in a one-line field) adds `id` (accessibility identifier), `x`, `y` and `secure`; what is typed is never written. A `tap` also adds
`index` when other elements with the same name come before the one tapped, `cut` when its label was shortened, and
`unnamed` when a lookup by its name would not reach it (a flow written from the session then taps by point). A `screen` adds
`refs`: first the app's SwiftUI view the screen shows, when it has one (`Injected/Reflect.swift` reads it from the
hosting controller, through `AnyView`, modifiers and `if`/`switch`), then its controller and the ones it sits in,
outwards, each `{name, own, image?, base?, address?, symbol?}` as the inspector sends them (`own` is a JSON boolean).
What the screen says about itself, for when its type is a system class: `heading` (its accessibility heading at the top)
or `top` (the title of a bar the app draws itself), and `selected` (the chosen item of the bar at the bottom);
and the first `screen` of a run adds `images`, the app's binaries, so a type can be looked up
by name.
Event kinds are fixed ids: `screen` (title = navigation title, detail = controller type), `tap`, `swipe`,
`typing`, `return` (the name of what was touched or typed in, never the text), `launch`, `active`, `inactive`,
`background`, `foreground`, `memory`, `terminate`, written by `Events.m`; `hang`, written by `Hangs.m` when the main
thread gave no sign of life for over half a second (`ms`, and in `refs` what it was doing, innermost first); and the three the Mac itself appends
(one `O_APPEND` write each): `action`, for what was sent from the panel, `rename`, the name given later to the mark of the time in its detail, and `mark`, a place the person or an
agent pointed at (title = its optional text; numbered when shown). A reader skips the lines it does not
know. Sessions are written even when Simulacro is closed.

**Both sides must change together.** A file name, command or JSON key that changes on one side only fails
silently: the compiler cannot see it. After changing the protocol, relaunch the connected app and check with
TestApp.

## Errors

- A failed `simctl` call shows its own error text in the panel. It is never swallowed.
- An action that needs a connected app waits for the acknowledgement and says so when none arrives.
- `try?` is meant only for the expected, harmless failure (removing a file that may not exist, decoding a line
  that is not of that kind).
- The Mac app has no `try!` or `as!`, and does not force-unwrap data that comes from outside the program.
- The command line prints errors to stderr and exits with a non-zero status.

## Text and languages

UI strings are semantic keys (`panel.allow`) defined in both `Localization/en.lproj` and `Localization/es.lproj`.
State is never a key or a translated word; it uses fixed ids. Output meant for terminals, agents, the clipboard
or exported files is fixed English, so that it reads the same on every Mac.

## Checks

- `./check.sh`: formatting and lint (`swift format`, configured in `.swift-format`) and the unit tests.
- `./run.sh`: builds everything, checks the localization tables against the code, and opens the app.
- `TestApp/build.sh`: builds and installs the test app; drive it with `testapp://` links, written to `/tmp/testapp-open`, to verify
  the library without touching the screen. When checking for crashes compare the process id and count the crash reports:
  `simctl openurl` relaunches a crashed app, so "a process exists" proves nothing.

- `objects` (`Injected/Memory.m`): answers in `/tmp/simulacro-result.json` with `memory`, `pid`, `objects` (`{name, count, bytes}` for each class of the app's own binaries with something alive) and `screens` (`{name, title, ago}`, closed and still there), and `sanitizer` when the app was built with one: its malloc cannot be gone through, so `objects` is empty. In a Flutter app `Flutter/Alive.m` adds Dart's (`dart`), and each screen says what holds it (`kept`) and where it is written (`file`, `line`). `stack` is how many screens the deepest navigation has (UIKit, SwiftUI or Flutter). With `why`, a list of Dart classes, each comes with what holds its last object. `Memory.search` then asks Apple's `leaks` about that `pid`.
- `runtime` (`Injected/Runtime.m`): answers in `/tmp/simulacro-result.json` with how the app is running (memory, threads, start and first-active times, loaded libraries, launch arguments and environment, region, permissions held). Read-only; the Info tab and `simulacro info` ask for it.
