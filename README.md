<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Brand/icon-dark.png">
    <img src="Brand/icon.png" width="140" alt="Simulacro icon: a phone with a dotted copy behind it">
  </picture>
  <h1>Simulacro</h1>
  <p><strong>A panel next to the iOS simulator, and a window that shows what your app is doing.</strong></p>
  <p>macOS 26 · Xcode 27 · iOS native and Flutter · <a href="LICENSE">MIT</a></p>
  <h3><a href="https://github.com/resand/simulacro/releases/latest">⬇ Download for macOS</a></h3>
  <p>Unzip it, move it to Applications and open it. That is all.<br>Do you want to develop it? <a href="#to-develop-it">Build it from the source</a>.</p>
</div>

Debugging an iOS app in the simulator usually means juggling separate tools: a proxy to see the network, `simctl` in a terminal for permissions, push, location or screenshots, and Xcode for the logs. Simulacro puts them together in a panel beside the simulator and a window with your app's requests, screens, logs and databases. Use it to reproduce the hard cases (a failing response, a denied permission, another location, a camera the simulator does not have) and to repeat a test as a recorded flow, by hand or from a script or AI agent (MCP). It works with native apps and, for nearly everything, Flutter ones, entirely on your Mac, with no account or telemetry.

<p align="center"><img src="docs/images/network.png" width="900" alt="The monitor on its Network tab: the requests of the app on the left and one POST with its response in color on the right"></p>

- **Act on the simulator** without the terminal: captures, appearance, links, location, permissions, push and a simulated camera.
- **See inside your app:** screens, taps, requests, logs, databases and crashes, on one timeline.
- **Repeat what you did:** record a flow as text, edit it on a board and run it again.
- **Use it from a script or an agent:** the same tools as a command and as a local MCP server.

Everything stays on your Mac: no account, no telemetry, no open ports. The internet is used only for updates, and you can turn that off.

**Contents:** [Install](#install-and-open) · [Panel](#the-panel) · [Connecting an app](#connecting-an-app) · [Monitor](#monitor) · [Flows](#flows) · [Command](#command-for-scripts-and-agents) · [Agents](#agents-mcp) · [Limits](#known-limits) · [Development](#development)

Requires macOS 26 on a Mac with Apple silicon, and Xcode 27. Complete for native iOS apps (UIKit, SwiftUI); nearly everything also works with **Flutter apps on iOS**, and [what does not is listed](#native-and-flutter). Android is not covered.

## Install and open

### To use it

1. **[Download the latest version](https://github.com/resand/simulacro/releases/latest)**: the file `Simulacro-<version>.zip`. Open it to unzip the app.
2. **Move `Simulacro.app` to Applications** with Finder.
3. **Open it** from there. It lives in the menu bar, and its panel appears next to the simulator when Device Hub is frontmost.

### To develop it

```bash
git clone https://github.com/resand/simulacro.git
cd simulacro
./run.sh
```

Builds the app and its library, assembles `.build/Simulacro.app` and opens it. More in [Development](#development).

### The first time you open it

The app is signed with a Developer ID and notarized by Apple: the first launch only asks whether to open an app downloaded from the internet. If macOS says that it cannot check it, or that it is damaged, it is not the one published here: delete it and download it again from the releases page.

**Why Applications.** macOS runs a downloaded app that was never moved from a temporary folder that changes on every launch, so a path taken from there (the terminal command's link, the line you register in an agent) would stop working. Settings says so when it happens, instead of offering that path. Without an administrator account, an `Applications` folder in your home (`~/Applications`) works the same.

Nothing else is needed: Simulacro asks for no administrator rights (only the optional `simulacro` terminal command does, to write its link in `/usr/local/bin`) and its only network connection is the one to look for updates.

### Updating

When it opens, Simulacro asks GitHub whether there is a newer release. If there is, it shows what it brings once, to update or leave for later; after that, a dot in the menu bar icon and on the panel's gear says that it is still there. **Check for Updates…**, in the menu bar menu and in **Settings ▸ About**, asks whenever you want. **Update and Reopen** downloads it, replaces Simulacro in the folder it is in, puts the one you had in the Trash and opens the new one on what changed. Your sessions, flows and settings are not inside the app and stay as they are.

- **Nothing is downloaded until you say so,** and **Settings ▸ About ▸ Look for updates when Simulacro opens** turns the question off. GitHub sees what it sees of any download, your IP address, and the name "Simulacro"; nothing about you, your apps or your version is sent.
- **Checked before anything is replaced:** the file is the one GitHub announced (SHA-256), is signed by the same developer, is notarized by Apple and is newer than yours. If something is not right, the one you have stays.
- **No administrator password.** In a folder you cannot write to, it says so and opens the download page.
- **A copy you built yourself** is told about the new version and never replaced.
- 0.2.0 and earlier do not have this: download the next one by hand.

### When something goes wrong

Simulacro keeps a small log of what it did and what failed in `~/Library/Logs/Simulacro/simulacro.log`. **Settings ▸ About** shows it in Finder, and copies the details for a report: versions, what `simulacro status` says and the last lines. It holds no requests, links, typed texts or logs of your apps; the details name the connected app.

## The panel

<p align="center"><img src="docs/images/panel.png" width="292" alt="The panel: the chosen app, quick actions, and the Simulator, Live and App tabs"></p>

| Area | What it does |
|---|---|
| Header | Choose the app that permissions, push and the data folder act on. Shows whether it is connected. The bolt connects it; the gear opens the settings |
| Quick actions | Shot, Video, GIF, Light/Dark mode and the monitor window |
| Simulator | Contrast, text size, clean status bar (9:41), links, location (one point, or several for a route on foot, by bike or by car, plus the simulator's ready-made routes), **Measure and compare**, and resetting the Keychain |
| Live (connected apps) | What the app sees as the camera and what network it has (normal, offline, slow, unstable or a custom one); slow animations, dots under every touch (for recordings), shake, memory warning and inspection of the current screen |
| Chosen app | Permissions, push with JSON, relaunching in another language, region or time zone, quit, uninstall and the data folder |

With an iPhone or iPad connected, the row under the app chooses **where the actions go**; it does not follow the window Device Hub shows. On a physical device screenshots, video, light/dark, deep links, location and launching work (through Xcode's `devicectl`). For the apps you installed from Xcode, the monitor also has **Logs** (what it prints, `NSLog` and `Logger`, from the moment you press **Relaunch**; not the debug level), **Data** (preferences and databases, from a read-only copy that is deleted when you choose another app or quit) and **Info** (version, whether it is open, what its data takes and its latest crash reports). Everything that needs a connected app is simulator-only: network, activity, inspector, flows and the camera. A Flutter app in debug only opens from Xcode or `flutter run`: iOS does not let its engine start otherwise.

In **Settings** you save named links, locations, pushes and texts (they show up as buttons in the panel; a text, such as a test user or password, is typed into the active field), create your own network conditions and choose the captures folder, the language and which logs are saved.

## Connecting an app

Captures, appearance, links, location, permissions and push work with any app. The **simulated camera**, the **network monitor**, the **logs** and forced dark mode need the app to be *connected*: to have Simulacro's library loaded. There are two ways, and one is enough.

### 1. Relaunch Connected (without touching your code)

Click the bolt in the header → **Relaunch Connected**. Simulacro quits the app and reopens it with the library injected. It lasts for that launch: if you later open the app from Xcode or from its icon, it is no longer connected. **Relaunch Without Connecting**, in the same menu, does it from here.

### 2. Connection code (for debugging from Xcode)

Bolt → **Copy Connection Code**, and paste it once at your app's launch (for example in your `App`'s `init` or in `application(_:didFinishLaunchingWithOptions:)`):

```swift
#if DEBUG && targetEnvironment(simulator)
if getenv("SIMULACRO_LOADED") == nil, let home = getenv("SIMULATOR_HOST_HOME") {
    _ = dlopen(String(cString: home) + "/Library/Application Support/Simulacro/SimulacroInjected.dylib", RTLD_NOW)
}
#endif
```

It only acts in debug builds for the simulator; on a device or in a release build that code does not exist. It carries no path of your Mac: Simulacro keeps a copy of its library in that folder of whoever runs it, so the snippet can live in a shared repository and does nothing on a Mac without Simulacro.

### How to tell whether it is connected

The header says "Connected" or "Not connected", and each connected run shows up as a session in the monitor.

## Native and Flutter

Simulacro tells which one an app is by itself (the panel says **Flutter** under its name, `simulacro status` says it) and there is nothing to add to the app or to its `pubspec.yaml`.

| | Native | Flutter on iOS |
|---|---|---|
| Captures, appearance, links, location, permissions, push, files | Yes | Yes |
| Text size, dark mode, colour filter | Yes | Yes |
| Increase contrast, reduce motion | Yes | Flutter passes them on; they show only if the app uses them (`highContrastTheme`, `MediaQuery`) |
| Reduce transparency, button borders | Yes | Only in its native views |
| Requests: status, times, headers, bodies, findings, HAR, send again | `URLSession` | Dart's `HttpClient` (`http`, `dio`…) and what its native plugins send |
| Simulated network: offline, slow, flaky | Yes | Yes, when relaunched with the bolt |
| **Mocked responses** | Yes | **No**, only for its native plugins |
| Bodies the app encrypts itself | With a key, or with the ones it uses | With a key |
| Activity, logs, marks, compare runs | Yes | Yes |
| Screens by name | Title, controller or view | The title of its bar and the widget that builds it |
| Flows: record, replay, `tap`, `type`, `swipe` | Yes | Yes, for what Flutter's semantics name |
| From a tap to its file and line | Yes | The widget, in builds made by `flutter run` or Xcode |
| Slow animations, show touches | Yes | Yes |
| Memory: closed screens, what grows, the stack | Yes | Yes, with what holds each thing |
| Find leaks | Yes | Only its native part: Dart frees what nothing reaches |
| WebSocket messages | `URLSessionWebSocketTask` | No |
| User defaults and databases | Yes | Yes (`shared_preferences` keys start with `flutter.`) |
| Simulated camera | Yes | Yes: tried with `camera` (photos, frames and recording), `mobile_scanner`, `image_picker` (photos and movies) and a channel of the app over VisionKit |

In Flutter, an icon with no `tooltip` or `Semantics` label has no name on screen: flows record it by its position, and the accessibility check points it out. Requests of an isolate that lives an instant (a request inside `compute`) can be missed, and so can those of the first half second after a hot restart. It gets along with `flutter run`, hot reload and DevTools. Checked with Flutter 3.50.

With the connection code, put it before `super.application(…)` in `AppDelegate.swift`: called later, the requests made before it are missed. The simulated network needs the bolt either way.

## Monitor

<p align="center"><img src="docs/images/activity.png" width="900" alt="The Activity tab: one timeline with screens, requests, a named mark and a failed request"></p>

**Activity**: everything the run did, in the order it happened and under the screen it happened on: screens, your taps and typing (the name of the element, never the text), requests, logs, WebSocket messages, what you sent from the panel, the app going to the background, and a crash if it ends in one. Filter by kind, search, open any row for its detail, and copy the whole thing as text for an agent. Nothing is added to the app's code for this. By default ordinary logs fold into one line per run, pauses are said, each screen shows how much happened on it and links to its file when it can be found, a log opens with the lines around it, and selecting a tap marks what followed it. Each screen says how long you stayed on it and about how long it took to be ready (from the tap that opened it to its last request), and keeps a picture of itself while you look at the run (in memory only). **New flow** writes a flow from a stretch of what you did: the taps, swipes and text entries between two moments, with the typed text left as a value to fill in. **Mark this moment** (the bookmark, the menu bar or ⌃⌥⌘B) leaves a numbered mark in the run while you use the app: right-click it to copy what came after it or to cut a flow by it. The session menu has **Compare with**, which puts two runs of the app side by side: what fails now, what is new or gone, what answers differently or slower.

**Crashes**: when a connected app crashes, the monitor says what happened and opens the line of your code where it did, with the stack one click away.

**Freezes**: when the app stops answering for over half a second, a row of Activity says for how long and in which function, with its file. In Dart code, only that it froze.

<p align="center"><img src="docs/images/memory.png" width="900" alt="The Memory tab: three closed screens still in memory with their files, two objects that keep each other alive, and the objects of the app"></p>

**Memory**: what should not be there any more. Do something several times, press **Refresh**, and look at:

- the **closed screens** still in memory, with their file (in Flutter, the closed widgets and what holds each one: a timer, a subscription, a listener);
- **what grows** since you pressed **Compare from here**: objects that pile up, and screens pushed one over another and never popped, in UIKit, SwiftUI and Flutter;
- **Find leaks**: objects of native code nothing reaches any more, such as two that hold each other or one kept by its own closure, with the property that does it.

In native code it says what grows, not who holds it. An app built with Thread or Address Sanitizer cannot be looked into: turn it off in the scheme and build it again.

**Network**: every `URLSession` request (and Dart's, in a Flutter app) with its status, duration, bodies, parameters and headers; filter by URL, method and errors; copy as cURL. **Logs**: what the app prints (`print`, `NSLog`, `Logger`), the console of its web views and, if you want, the messages from Apple frameworks.

Each run of a connected app is saved as a session in `~/Library/Application Support/Simulacro/Sessions`, even when Simulacro is closed.

> **Sessions contain your requests' headers, tokens included.** They are stored only on your Mac, readable only by you. Do not share them without reviewing them.

## Encrypted bodies

Some apps encrypt their messages on top of HTTPS. A body that looks so says it, with a **Decrypt…** button, and there are two ways to read it:

- **Look for the keys the app uses** (native apps, off until you turn it on for each one). Relaunched with the bolt, the app's calls to Security, CommonCrypto and CryptoKit tell the monitor the keys of its messages, also when each one has its own. Requests made before turning it on have to be made again.
- **With a key**: paste it (Base64, hexadecimal, text, a password or an RSA private key) and see at once what comes out. The algorithm, the field and the order of its pieces are found out: AES-GCM, AES-CBC, AES-ECB, ChaCha20-Poly1305, JWE, RNCryptor and OpenSSL's `Salted__`. **Advanced** fixes them by hand, and an IV that never travels. **Save rule** uses it for the other requests of the app.

Where the message carries a tag (GCM, ChaCha20, JWE, RNCryptor) a wrong key reads nothing. AES-CBC and ECB have none: what is not JSON is marked **Probable**.

What is decrypted is only shown there. It is not saved in the session, exported or given to agents: copies of a whole request, HAR files and `simulacro request` keep the body as it travelled. The keys of the rules are in the Mac's login keychain; the ones an app uses reach the session file sealed for the Simulacro that is open, and once it closes nobody can read them.

## Mocked responses

Answer a request yourself instead of the server, to test errors and edge cases. In the monitor, select a request and
press **Mock Response**: a rule is created with its method, URL, status and body, ready to edit in
**Settings ▸ Network ▸ Mocked Responses**. A rule matches when the URL contains its text (`*` stands for anything,
as in `/users/get-id/*`); the first match wins. Mocked requests never leave the simulator, so nothing else has to be installed or trusted,
and certificate pinning does not get in the way. They are labelled "Mocked" in the monitor.

Limits: `URLSession` traffic of connected apps only (not web views), text bodies, and only while Simulacro is open.

## Command for scripts and agents

The same binary, with arguments, is a terminal command. It works for any agent that can run commands.

Install it once from **Settings ▸ General ▸ Terminal Command ▸ Install**. That creates `/usr/local/bin/simulacro`,
a link to the app's own binary (macOS may ask for your password), so it never goes stale; if you move the app,
install it again.

```bash
simulacro help
```

| Command | What it gives |
|---|---|
| `status` | Is everything in place? Simulator, library, connected app (and whether it runs an older library), what was left on. Changes nothing |
| `sessions` | Saved sessions, most recent first |
| `requests [--errors] [--filter text] [--last n]` | Requests of a session |
| `crash [--session n]` | Why the app of a session crashed: reason, file and line, stack |
| `activity [--kind a,b] [--errors] [--last n]` | Everything a session did, in order: screens, taps, requests, logs, crash |
| `activity --flow [--last n]` | What was tapped, swiped and typed in a session, written as a flow (typed text is a `${TEXT}` to fill in) |
| `mark [text]` · `activity --since-mark` | Leaves a mark at this moment in the connected run; then only what happened after the last one |
| `compare [older] [newer]` | Two runs side by side (default: the latest and the one before it of the same app): calls that fail now, are new or gone, answer with another status or got slower, and screens only one of them reached |
| `mock` · `mock add <part of the URL> [--status n --body text --method M --type t --header "Name: value" --delay ms --name n]` · `mock on\|off\|remove <no.>` | Mocked responses, from the terminal. Applied while Simulacro is open |
| `request <n>` | One full request as JSON |
| `logs [--source app\|web\|system] [--errors]` | Logs |
| `screenshot [file]` | Screenshot of the simulator |
| `open <url>` | Opens a link |
| `inspect <x> <y>` | What is at that point: view, controller, actions with their method, and the file and line of each |
| `screen` | Current screen of the connected app: controller or SwiftUI view, and accessibility identifiers |
| `shake`, `memory` | Shake gesture and low-memory warning in the connected app |
| `network [normal\|offline\|slow\|edge\|flaky]` | Simulated network |

| `har [file]` | The requests of a session as a HAR file |
| `db [file] [table]` | The SQLite databases in the app's data folder, read-only: the files, the tables of one, or the first 200 rows of a table. `db <file> --sql "<query>"` answers a query; it cannot write |
| `findings` | Per endpoint: what fails, repeats within five seconds, is slow or is called most. No query, headers or bodies |
| `endpoints` | The endpoints of a session as JSON: shape only |
| `tap <id>`, `tap --label <text>`, `tap <x> <y>` | Activates an element as a tap would; `--hold <seconds>` is a long press and `--double` a double tap, both with a real touch |
| `type <text> [--clear]` | Types into the focused field; `\n` presses return |
| `swipe up\|down\|left\|right [x y]` | Scrolls |
| `wait <id>` / `wait --label <text>` | Waits until an element is on screen, or with `--gone` until it is not |
| `expect <part of the URL> [--status 200\|2xx] [--method M]` | Waits for the answer to a request and fails if it is not that one (any that is not an error, if no status is given). In a flow it looks at what the app asked since the last tap, typing or swipe |
| `leaks [--objects]` | What should not be in the app's memory: closed screens that are still there (in Flutter, closed widgets and what holds each) and leaked types; `--objects` adds how many there are of each class |
| `audit` | Accessibility check of the screen: missing labels, small touch targets, repeated names |
| `defaults`, `defaults set <key> <type> <value>`, `defaults remove <key>` | The connected app's user defaults, live |
| `explain <code>` | What an error code means |
| `info [bundle id]` | What an installed app is: name, version, build, bundle ID, minimum iOS, architectures, debug build and sanitizers, sizes of the bundle and of its data, URL schemes, entitlements, permission texts and the frameworks inside |
| `builds` | Xcode build times per project |
| `devices` | Connected physical devices; `--device <id>` sends `screenshot`, `open`, `info` and `db` to one |

`tap`, `type` and `swipe` act from inside the app through public API (the control's actions or the accessibility element), not with synthetic touches: a view that only has a custom gesture cannot be tapped this way.

For coding agents there is a ready-made skill, [`skills/simulacro/SKILL.md`](skills/simulacro/SKILL.md), which also travels inside the app. **Settings ▸ Agents** links it from `~/.claude/skills` (Claude Code) or `~/.agents/skills` (Codex, Cursor, Devin, Gemini CLI). It teaches the terminal command, so install that too.

`request <n>` prints the headers as they are: keep that in mind if the output goes to an external service.

## Dropping files on the panel

The panel takes drops and decides by type (Device Hub, since Xcode 27.3, sends to Files whatever is not an app or a link). Drag onto it, from Finder or a browser:

| What | What happens |
|---|---|
| A certificate (`.cer`, `.crt`, `.der`, `.pem`) | Trusted as a root in the simulator, after you confirm. What a debugging proxy (Charles, Proxyman) or an internal server needs |
| Photos, videos, contacts (`.vcf`) | Added to the simulator's library |
| An `.app` bundle | Installed |
| A push file (`.apns`: JSON with `aps`) | Sent to the app named in its `"Simulator Target Bundle"`, or to the chosen app |
| A link | Opened in the simulator |
| Anything else (a PDF, a text file, a folder) | Copied to the Files app, under **On My iPhone**, where any app's document picker finds it. A file already there is never replaced |

The same from a terminal: `simulacro add <file or link>...`. A root certificate cannot be removed on its own: only **Reset Keychain** (Simulator ▸ Maintenance) does, and that signs your apps out too. Simulator only.

## Flows

A flow is the list of steps that leads to a screen, kept as a text file so nobody repeats them by hand: one `simulacro` command per line.

```
# Opens the order detail
tap --label "Sign in"
tap login.email
type "${EMAIL}" --clear
tap login.password
type "${PASSWORD}" --clear
tap login.continue
wait orders.detail
wait login.error --gone
expect /login --status 200
```

- **Record it:** Monitor ▸ Flows ▸ **Record**, use the app, **Stop**. Each tap is noted by the identifier of what you tapped, or its label; each scroll by its direction; each text entry by its final value. A password field is never read: `${PASSWORD}` is left in its place. A last `wait` line checks the screen you ended on. Then read it over and fix what you like: it is plain text.
- **Check more than the screen:** `wait … --gone` fails if something is still there, and `expect` if the request behind a step did not answer as it should: a sign-in can look fine on screen with the server failing behind it. Both wait up to `--timeout` (10 s), so a first 401 that is retried and ends in 200 passes.
- **Start from a known place:** a flow begins wherever the app is. `relaunch <bundle id>` as its first line starts the app again, connected, and waits for it.
- **Run it:** the **Run** button, or `simulacro flow <name>`. Each `tap` waits for its element to be on screen and still (up to `--timeout`, 10 s), so a slow screen does not break it. If the flow scrolled before and the element is not there, it scrolls on the same way until it shows: a recorded scroll is "about a page", not a distance. It stops at the first step that fails, says which line and leaves a screenshot of that moment.
- **Values:** `${NAME}` is filled from `--set NAME=value` or the variable `SIMULACRO_VAR_NAME` of the environment (never from another one) and asked for in the window; it is never saved.
- **If the app is not connected** (closed, in the background, or opened without Simulacro), running a flow relaunches it connected first: the app chosen in the panel, or `--app <bundle id>`, or the one of the latest session.
- **See it as screens:** running from the window (or `simulacro flow <name> --map`) keeps a screenshot of what each step found, in `<name>.shots/` next to the flow. The Flows tab shows them as a board: one card per screen (a screen the flow comes back to is one card, with a line back to it), a numbered ring where each step tapped, and a line to the screen that tap led to. Drag the screens where you want them; the lines follow. Under each screen, its steps, each with a note (saved as the comment above that step). Loose notes can be left anywhere on the board.
- **What each screen is made of:** the same run notes, per screen, its accessibility elements (outlined over the screenshot with the accessibility button: solid where VoiceOver has a label to read, dashed where it does not), what each tap landed on and the code behind it (method, file and line for UIKit controls in a debug build), the requests the app made on the way to that screen with status and time, and what it logged. Click a screen for the details column; **Copy the flow's report** gives all of it as text. Limits: SwiftUI has no method per tap; which part of a view comes from which request is not known.
- **Share it:** **Export** writes one zip with the flow, its screenshots and those notes; **Import** brings one in (a zip, or a bare `.flow`). Nothing is uploaded: it is a file you hand over yourself. The screenshots show whatever was on screen, real data included; of each request only method, host, path, status and time travel (no headers or bodies), and log lines travel as written. An imported flow is never run on import, and Simulacro lists the lines that do more than tap, type, swipe and wait so you can read them first.
- **Where:** `~/Library/Application Support/Simulacro/Flows/<name>.flow`. A path works too (`simulacro flow flows/login.flow`), so flows can live in your app's repository. A line `flow login` runs another flow first.
- **Name a screen:** a comment line `# screen: Sign in` above a step names the screen that step is done on; a plain `#` comment is the step's note. Both show on the board (the name is also editable in the details column) and travel with the flow.
- **From a terminal or an agent:** `simulacro flow save <name> "<line>"…` writes a flow (checked whole first; `--replace` to overwrite), `flow show <name>` prints it, `flow report <name>` gives it step by step (screen, note, services called, what was tapped and its code, accessibility) and `flow export <name> [file]` packs it with its screenshots (no logs unless `--with-logs`). Through MCP an agent can only save `tap`, `type`, `swipe`, `wait`, `expect` and `relaunch` steps, under a plain name.
- **Starting point:** a flow begins wherever the app is. If the first element it looks for is not there, the run says the app is on another screen and the window offers **Relaunch and run** (`--restart` from a terminal), which begins from the app's first screen. A flow that should always start clean can have `relaunch` as its first line.
- **Pause and step:** while a flow runs in the window, **Pause** holds it once the step in hand is done; **Continue** goes on and **Next step** runs one more. The arrow next to Run starts it step by step, or runs up to a chosen step and holds there. There is no going back: a step is a real action on the app.
- **Variants:** `simulacro flow <name> --variants light,dark,xl` runs the flow once per look (light, dark, or a text size: `xs`…`xxxl`, `ax1`…`ax5`), relaunching the app before each, and saves `<name>-<variant>.png` of where each run ends in the captures folder. The simulator is left as it was found.
- `simulacro flow record <name> --seconds 30` records from a terminal, for an agent that asks you to show the way once. An existing flow is kept unless you add `--replace`.

What makes a flow last is in your app: give the controls that matter an accessibility identifier. A step recorded by label breaks when the text changes; one recorded by position (the recorder says so in a comment) breaks when the layout does.

## Agents (MCP)

The lines to paste are also in **Settings ▸ Agents**, with a copy button each. `simulacro mcp` is the command above as a Model Context Protocol server: a local process the agent starts and talks to over stdin/stdout. It works with any agent that **runs on the same Mac as the simulator**; nothing listens on the network. Two tools: `simulacro` (any command, as a list of words) and `screenshot`.

`SIMULACRO` below is the full path of the binary, `/Applications/Simulacro.app/Contents/MacOS/Simulacro` (or wherever the app is), or just `simulacro` once the terminal command is installed from Settings ▸ General.

| Agent | How to register it |
|---|---|
| Claude Code | `claude mcp add simulacro -- SIMULACRO mcp` |
| Devin (CLI and Devin Local) | `devin mcp add -s user simulacro -- SIMULACRO mcp` |
| Gemini CLI | `gemini mcp add -s user simulacro SIMULACRO mcp` |
| Codex CLI | In `~/.codex/config.toml`: `[mcp_servers.simulacro]`, `command = "SIMULACRO"`, `args = ["mcp"]` |
| Cursor, Windsurf, VS Code, others | The JSON below in the agent's MCP file (Cursor: `~/.cursor/mcp.json`; Devin: `~/.config/devin/mcp_config.json`) |

```json
{ "mcpServers": { "simulacro": { "command": "SIMULACRO", "args": ["mcp"] } } }
```

It does not work with agents that run somewhere else: a cloud session of Devin, or ChatGPT's connectors, start the server on their own machine, where there is no simulator. Requests and logs carry tokens: an agent with this server can read them and resend them.

## Inspecting a view

<p align="center"><img src="docs/images/inspector.png" width="720" alt="The Inspector tab: the source file of the current screen, its controllers, an accessibility check and the elements"></p>

In the monitor's **Inspector** tab, turn on **Inspect on Tap** and tap anything in the simulator. The tap is not delivered: Simulacro shows the view, the controller it belongs to, the button's actions (event → class and method), your app's gestures and, if the app is built for debugging, the file and line of each, with a link that opens it in Xcode. While the mode is on, the app shows a notice and receives no touches; turn it off to use the app again.

In SwiftUI, actions are unnamed closures and there is no class per control: you get to the file of the view that contains what you tapped, not to that of the specific button.

## Data, measuring and tools

- **Data tab (monitor):** the connected app's user defaults, read and written from inside the app, so a change takes effect at once. App groups are in the store picker. Dates, binary data and very long values are read-only.
- **Measure and compare (panel ▸ Simulator):** a screenshot of the simulator to work on: lay a design image over it (opacity or difference), a grid in points, draggable guides with the gaps between them, and a magnifier that gives the colour under the pointer as hex or SwiftUI code. It is a still that refreshes, so it needs no screen-recording permission.
- **Screenshot look (Settings ▸ Captures):** a generic device frame, a background (a preset, your own colour or two-colour gradient, or a picture you choose) and a proportion (1:1, 4:3, 16:9, 9:16) applied to every screenshot.
- **Accessibility check (Inspector tab):** controls without a label, touch targets under 44×44 pt, controls that share a name and low contrast. **On the screen** swaps the list for a picture of the screen with what VoiceOver reads outlined (green: labelled; dashed red: something to review); click an outline to see how it is read. The tab follows the app: moving to another screen refreshes it.
- **Findings (Network tab, the light bulb):** per endpoint, the requests that fail, repeat within five seconds, are slow or are called most. **Copy for an agent** gives them as text with no query, headers or bodies. The share button also writes a HAR (everything) or the endpoints as JSON (shape only: no values, headers or bodies).
- **Copy or save (the share button of the toolbar):** in every tab but Flows, what it shows as text: the activity for an agent, the log, the screen with its elements, the stored data or the answer to a query, the memory report, the app's details. In Logs the file has the whole session.
- **Copy or export many (Network tab):** what is in the list, as filtered, or only the rows you choose (⌘-click, ⇧-click or ⌘A): as text with headers and bodies, copied or saved, as a HAR or as endpoints. Above 5 MB it is saved instead of copied. Bodies go as they travelled and tokens are included.
- **Flows board:** drag the empty board to move around, drag screens and notes to arrange them, and undo with ⌘Z. While a flow runs, a bar shows the step it is on, the time and **Stop**. A request in a screen's details opens in a sheet with its bodies and headers. Exporting leaves the logs out unless you tick them.
- **Menu bar:** what the actions act on (app, state, device), and **Open the monitor at** for each tab.
- **Tools (Settings):** what an error code means; the size of DerivedData per project and of the SwiftUI previews cache, with a button that moves them to the Trash.
- **Builds (Settings):** how long Xcode builds took per project, read from its build logs.
- **Accessibility and device (panel ▸ Simulator):** reduce motion, reduce transparency, button borders and a colour filter (greyscale and the three kinds of colour blindness) for the whole simulator; rotate it; enrol Face ID / Touch ID and answer its prompt with a match or a failure; restart or shut it down.
- **Light simulator (panel ▸ Simulator):** choose which services of iOS the simulator starts with: Siri, Health, Home, Apple Watch, Game Center, Screen Time, iCloud and others. Fewer of them take less memory. **Light** turns off all but iCloud; **Apply and restart** restarts the simulator, which keeps its apps and remembers the choice. An app that uses HealthKit, for one, needs Health on. Tried on iOS 27.0.
- **Recordings:** the frame, background and proportion chosen for screenshots apply to videos too. The "saved" row of the panel can be dragged into another app, and **Trim** opens the system's trimming bar for a video.
- **Edit & Resend (monitor):** change a request's method, URL, headers or body and have the connected app send it again. WebSocket messages of the app show in the Logs tab with origin `websocket <url>`.
- **Monitor keys:** ⌘1 to ⌘8 choose a tab; ⌘0 folds the list on the left (Network, Flows) and ⌥⌘0 the details on the right (Activity, Flows).
- **Menu bar and shortcuts:** hide or show the panel, pick the target, install and open a simulator build Xcode left in DerivedData. Global shortcuts (⌃⌥⌘S screenshot, R record, M monitor, P panel, B mark this moment) can be turned off in Settings ▸ General.

## Known limits

- **Current screen:** in UIKit you see the chain of controllers; in SwiftUI, the type of the root view; of a screen pushed onto a `NavigationStack` only its navigation title and its elements are known.
- **Network:** only `URLSession`. WebSocket messages are logged as text lines (only `URLSessionWebSocketTask`); background sessions are not seen. For a Flutter app, see [the table](#native-and-flutter). A resent request goes through the app's shared session, not the one that made the original. The slow network delays and limits downloads, not uploads. An app that turns `URLSession`'s cache off may still get a cached answer while connected.
- **Camera:** a back and a front camera that show the same picture, for photos, movies, preview, code reading, `UIImagePickerController` and the document scanner of VisionKit (one page, as framed: no edges are looked for). The flash and the torch can be set but light nothing, and the picture is not mirrored. An app that asks its video output for no orientation gets the middle of the picture lying on its side, as the sensor of an iPhone held upright gives it; one that asks for an orientation gets the whole of it upright, and so do photos and movies.
- **Movies:** without sound. Flutter's `camera` plugin asks for the microphone all the same, and closes the app in a simulator that has none: `enableAudio: false` avoids it.
- **Vision:** faces, text and image classes run in the simulator, on the processor, and codes too, through `VNImageRequestHandler` (a `VNSequenceRequestHandler` finds none). Body pose, person segmentation and subject masks do not: they need a real device.
- **Not simulated:** depth, faces as metadata (`AVMetadataObject.ObjectType.face`), `DataScannerViewController`, ARKit, NFC, Bluetooth and motion.
- **Encrypted bodies:** in the simulator. Not read: bodies sent as raw bytes instead of text, those over 256 KB, and, without a key, encryption the app carries inside itself (CryptoSwift, its own OpenSSL, Dart).
- **Web views:** console, `fetch` and `XMLHttpRequest`. Not the page load or its images.
- **Logs:** `Logger`'s `debug` level is not kept.
- **Frames:** a generic frame, not a picture of a particular phone. A framed video with no background has black around it.
- **Accessibility check:** contrast is read from the pixels of a screenshot, so text over a photo or gradient can read wrong, and weak text next to strong text in one element is missed. VoiceOver cannot be turned on from outside the simulator.
- **Accessibility, rotation and biometrics** are simulator-only for now.
- **Flows:** read the `${PASSWORD}` lines of a flow you recorded: text that arrives whole right after a password (pasted, autofilled) is taken for that password being shown, and would be typed as such. Only apps connected to Simulacro. System alerts (permissions, "Open in…?") are not part of the app: they cannot be recorded or answered, and while one is up the app does not obey. UIKit, SwiftUI and mixed apps all work: a control is activated directly, and what only listens to a gesture (a tap recognizer, `onTapGesture`, a cell) gets a real touch at the centre of the element. Drags that are not scrolling are not replayed.
- **Physical devices:** no activity, network, inspection, flows, camera, permissions or push. Logs come only from an app relaunched here, without their level, and web views' consoles are not among them. Their data is a copy, read-only, up to 500 MB, without app groups.

## Development

```bash
./check.sh          # format lint and logic tests; needs Xcode, not a booted simulator
./run.sh            # build, assemble and open
./release.sh        # checks, optimized build, dist/Simulacro.app and a zip of it
```

`release.sh` signs with your "Apple Development" certificate if you have one, otherwise ad hoc: good for this Mac, blocked by macOS on another one. The top of the script says how to sign it with a Developer ID and have Apple notarize it, which is what the releases here go through.

How it is built: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

Read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request. Bugs and ideas go in [Issues](https://github.com/resand/simulacro/issues).

## License

[MIT](LICENSE). See [SECURITY.md](SECURITY.md) before sharing session files.
