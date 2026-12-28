---
name: simulacro
description: Drive and inspect an iOS app running in the simulator with the `simulacro` command — read its network requests and logs, see what is on screen, tap, type, scroll, edit its user defaults, take screenshots and simulate network conditions. Use when verifying a change in a running iOS app or debugging its behaviour.
---

# Simulacro

`simulacro` is a terminal command (installed from Simulacro ▸ Settings ▸ General). Output is plain English,
tab-separated, one item per line; it never changes with the Mac's language. Exit code 0 means it worked.

Most commands talk to a **connected app**: one relaunched from Simulacro's panel (the bolt) or one that loads
the library itself in debug builds. It must be in the foreground. "No connected app answered" means it is not.

Native apps and Flutter apps on iOS both work, with the same commands (`status` says which one it is). In a Flutter app
`mock` does not reach the requests made from Dart, and an element with no label or semantics has no name: tap it by
position.

## Loop

1. `simulacro screen` — controllers, then every element: `identifier | label | value | x,y w×h | traits`.
2. Act: `simulacro tap <identifier>` (or `--label "<text>"`, or `<x> <y>`), `simulacro type "<text>"`,
   `simulacro swipe up`.
3. `simulacro wait <identifier>` (or `--label`) before reading the next screen; it fails after `--timeout` seconds.
4. Check the effect: `simulacro requests --last 5`, `simulacro logs --last 20`, `simulacro screenshot`.

## Documenting a flow

When asked to walk a flow and document its screens (name, description, screenshots):

1. Walk it once with the loop, noting each step that worked.
2. `simulacro flow save <name> "<line>" "<line>"…`, one line per step. Above a step, `# screen: <name>` names the
   screen that step is done on; any other `#` line is the step's description. A `# screen:` line after the last
   step names the screen the flow ends on. A name is kept exactly as written; a screen with none is called by its
   heading, so name only what the heading does not already say. Passwords are `${PASSWORD}`, never the value.
3. `simulacro flow <name> --map` runs it and keeps a screenshot per step next to the flow.
4. `simulacro flow report <name>` reads the result back (per step: screen, note, services called, what was tapped
   and its code, accessibility). `simulacro flow export <name>` packs flow, screenshots and that data as a zip.

`simulacro flow show <name>` prints a saved flow; `flow save … --replace` overwrites one. Through MCP a flow may only
hold `tap`, `type`, `swipe`, `wait`, `expect` and `relaunch` steps, and is a name in the flows folder, never a path.

## Commands

| Command | Gives |
|---|---|
| `screen` | What is on screen |
| `tap <id>` · `tap --label <text>` · `tap <x> <y>` | Activates the element; prints how (`control`, `accessibility`, `switch`, `focus`, `touch`). `--hold <s>` is a long press, `--double` a double tap |
| `type <text> [--clear]` | Types into the focused field; `\n` presses return. Tap the field first |
| `swipe up\|down\|left\|right [x y]` | Scrolls; prints `moved` or `already at the end` |
| `wait <id>` · `wait --label <text>` | Blocks until the element exists; `--gone`, until it does not |
| `expect <part of the URL> [--status 200\|2xx] [--method M]` | Waits for the answer to a request and fails if it is not that one. In a flow, a request made since the last step that acted: put it after the tap that causes it |
| `inspect <x> <y>` | View, controller, actions and the source file and line (debug builds) |
| `leaks [--objects]` | Closed screens still in memory (in Flutter, closed widgets and what holds each) and leaked types of the app; exit code 2 when there are any. Open and close a screen a few times first |
| `audit` | Accessibility issues of the screen; exit code 2 when there are any |
| `requests [--errors] [--filter text] [--last n]` · `request <n>` | Network requests; one in full as JSON |
| `crash [--session n]` | If the app closed on its own: the reason, the file and line in its code, and the stack |
| `activity [--kind screen,touch,request,log,web,socket,action,life,crash] [--errors] [--last n]` | The run as one timeline: which screen, what was tapped, what it requested and logged, in order. Start here to learn what led to an error A line in parentheses says a pause of 30 s or more with nothing happening. |
| `activity --flow [--last n]` | What the person did in that run, written as a flow: review it, then `flow save <name> <line>…` |
| `status` | First thing when something does not answer: simulator, library, connected app (a warning if it runs an older library: `relaunch`), network condition or mocks left on |
| `version` | Which copy of Simulacro this is: version and build date |
| `mark [text]` · `activity --since-mark` | Mark the moment before you try something; then read only what happened after it |
| `compare [older] [newer]` | A run that worked against one that does not: endpoints that fail now, are new or gone, changed status or got slower; screens only one reached |
| `mock add <part of the URL> --status 500 --body '{…}'` · `mock` · `mock off\|on\|remove <no.>` | Have the app get that answer instead of the real one (first match wins). Remove what you added when done |
| `har [file]` | The session's requests as a HAR file |
| `db <file> --sql "<query>"` | Answers a SQL query on one of those databases; read-only, first 200 rows |
| `db [file] [table]` | The app's local SQLite databases, read-only (Core Data and SwiftData stores show their raw `Z…` tables) |
| `screenshot [file] --framed` | The screenshot with the user's frame and background, to show to people (never to read positions from) |
| `findings` | Per endpoint: failing, repeated, slow and most called. Start here when asked what is wrong with the network |
| `endpoints` | The session's endpoints as JSON (shape only: no values, headers or bodies) |
| `flow <name> --variants light,dark,xl` | Runs a flow once per look and saves a screenshot of each end |
| `logs [--source app\|web\|system] [--errors] [--last n]` | App output and web view console |
| `defaults` · `defaults set <key> <type> <value>` · `defaults remove <key>` | User defaults, live. Types: string, bool, int, real, json |
| `network normal\|offline\|slow\|edge\|flaky` | Simulated network for connected apps |
| `screenshot [file]` · `open <url>` | Work without a connected app; add `--device <id>` for a physical device |
| `explain <code>` | Meaning of an error code, e.g. `NSURLErrorDomain -1009` |
| `add <file or link>... [--app <bundle id>]` | Hands a file to the simulator by its type: root certificate, photo/video/contact, `.app`, push file (`.apns`), link; anything else (a PDF, a folder) goes to the Files app, On My iPhone |
| `flow` · `flow <name or file> [--set NAME=value] [--timeout s] [--app bundle] [--map]` | Lists saved flows · runs one: a text file with one of these commands per line. Stops at the first failing line and names a screenshot. If no connected app answers it relaunches `--app` (or the latest session's app) connected first. `--map` keeps a one-pixel-per-point screenshot per step in `<name>.shots/` |
| `relaunch [bundle id]` | Starts the app again, connected, and waits until it answers |
| `flow save <name> <line>… [--replace]` · `flow show <name>` · `flow report <name>` · `flow export <name> [file]` | Writes a flow · prints it · its report step by step · a zip of it with its screenshots (no logs unless `--with-logs`) |
| `flow record <name or file> [--seconds n] [--replace]` | Saves what the person does by hand in the app as a flow |
| `resend <n> [--method M] [--url U] [--body B] [--header "Name: value"]` | The app sends request `n` again, edited |
| `rotate left\|right\|portrait\|landscapeLeft\|landscapeRight` | Turns the simulator; read `screen` again afterwards |
| `accessibility motion\|transparency\|borders on\|off` · `filter off\|grayscale\|protanopia\|deuteranopia\|tritanopia` | Display accommodations of the whole simulator. Put them back when done |
| `biometrics enroll\|unenroll\|match\|fail` | Face ID / Touch ID: enrol first, then answer the app's prompt |
| `record <seconds> [file]` · `trim <file> <from> <to>` | A video of the simulator; a cut of it |
| `mcp` | The same commands as an MCP server (tools `simulacro` and `screenshot`). Through it, `add` refuses root certificates, `resend --url` refuses another host, `open` and `add` refuse web links to hosts the app does not talk to and schemes that are not the app's, `flow` takes a name and not a path, `add` refuses documents, and no command takes an output file: ask the person to run those in a terminal |
| `info [bundle id]` | The installed app without running it: version, build, architectures, sizes, capabilities, permissions, frameworks inside |
| `shake` · `memory` · `devices` · `builds` · `sessions` | Gestures, connected devices, Xcode build times, saved sessions |

## Limits to plan around

- Lazy lists only expose what is on screen: `swipe` and read `screen` again to find more.
- `tap` activates controls and accessibility elements. A view with only a custom gesture
  gets a real touch at its centre (`touch`).
- Before navigating step by step, run `simulacro flow`: a saved flow may already lead to the screen you need. When you have found the way to a screen that will be needed again, write the steps to a `.flow` file (same commands, one per line; `${NAME}` for anything secret).
- A root certificate added with `add` stays until the keychain is reset, which signs the apps out: ask before adding one.
- Options go after the command: `simulacro screen --session 2`, never `simulacro --session 2 screen`.
- WebSocket messages are in `logs` (`↑` sent, `↓` received), not in `requests`.
- Requests and logs contain tokens and personal data. Do not paste them into external services.
