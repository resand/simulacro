# Security

Simulacro is a development tool. It runs on your Mac and loads a library into apps running in the iOS Simulator.
It is not meant for, and does not work on, physical devices or release builds.

## What you should know before using it

- **Session files contain secrets.** Every connected app run is saved to
  `~/Library/Application Support/Simulacro/Sessions` with full request and response headers and bodies,
  including authorization tokens and cookies. The folder is readable only by your user (0700, files 0600).
  Do not attach session files, exported logs or "Copy ▸ Full Request" output to issues without redacting them.
- **Mocked responses are stored as plain text** in Simulacro's preferences and, while it is open, in
  `/tmp/simulacro-mocks.json`. A rule created from a real request keeps a copy of that response, personal data and
  tokens included: edit or delete what you would not leave in a file.
- **Decrypting bodies is off until you ask for it.** Turned on for an app, the library gives the open Simulacro the keys
  that app encrypts its messages with, sealed for it. They and what they open stay in memory: never in a file, an export
  or an answer to an agent. The keys of the rules you write are in your login keychain. Any process of your user can ask
  a connected app the same way, as it can with the other commands: do not connect an app with keys that matter in production.
- **Saved texts are typed into the app you chose.** Secret ones are in your login keychain and never in a session, a log or
  an answer to an agent; the others are plain text in the preferences. On the way they pass through a file in `/tmp` only
  your user can read, deleted once the app obeys, and one that is copied stays in the simulator's clipboard. Once typed,
  the app has them like any text of yours: keep test accounts there.
- **Simulacro's own log is made to be shared.** `~/Library/Logs/Simulacro/simulacro.log` holds error codes and fixed sentences:
  no request, link, path, app identifier or typed text. It is sent nowhere. What **Settings ▸ About** copies for a report
  adds the output of `simulacro status`, which names the simulator and the connected app.
- **The `simulacro` command prints the same data.** Anything with terminal access on your Mac, including coding
  agents, can read your app's traffic through it.
- **The connection code is for debug builds only.** It is guarded by `#if DEBUG && targetEnvironment(simulator)`.
  Do not remove that guard. It loads `~/Library/Application Support/Simulacro/SimulacroInjected.dylib` of whoever
  runs the app: anything that can write to that folder of yours can run code inside your debug builds, exactly as
  anything that can write to your DerivedData can.
- **Resent requests carry what the original did.** Edit & Resend and `simulacro resend` send the logged headers,
  tokens included, to whatever URL is given. `simulacro mcp` gives an agent every command, with these limits: it cannot resend a request to a host other than the
  one it went to; it cannot add a root certificate; a flow it saves may hold only `tap`, `type`, `swipe`, `wait` and
  `relaunch` steps (so it cannot leave either of those for you to run later) and goes under a plain name in the flows
  folder; it cannot export a flow's logs or choose where a file goes (the zip, a screenshot, a recording, a HAR), so it
  overwrites nothing; it opens web links only to hosts the app has already sent requests to, or to this Mac, and other links only of the schemes that app declares; it runs flows by name, never by path; it cannot put a document in Files (a photo, a video or a contact it can, to test the app with it, and then see it on the screen); and of the mocked responses it may add its own,
  headers and delay included
  (their name starts with `agent: `, so you can tell them in Settings ▸ Network) and switch or remove only those,
  never a rule you wrote. A rule an agent leaves on keeps answering in place of the server until it is removed. All still work when you type the command yourself. An agent
  can still read requests and logs, tap, type, change user defaults and run flows: what it reads there is text
  written by others, so treat an agent with this server as you would one with a terminal.
- **Nothing listens on the network.** The Mac app opens no port; the Mac and the app in the simulator talk through
  files; `simulacro mcp` is a child process of the agent, on stdin/stdout only. This is a rule of the project: no HTTP
  transport, tunnel or telemetry.
- **One connection: updates.** When the app opens (Settings ▸ About turns it off) and with "Check for Updates…", it asks
  `api.github.com` for the latest release and, only if you accept, downloads it from GitHub. Nothing about you, your apps or your version is sent, and neither the
  command nor an agent can start it. The download replaces the app only if its SHA-256 is the one GitHub announced, it
  is signed with this project's Developer ID, it is notarized by Apple and it is newer than the one running.
- **A root certificate is a decision of trust.** One dropped on the panel (it asks first) or given to `simulacro add`
  makes the simulator accept any server signed with it. Add only one whose key you hold; remove it with Reset Keychain.
- **Flows are plain text.** What is typed while recording is written to the flow, except in secure fields, which are
  never read and leave `${PASSWORD}`, also after the app's "show password" button. A password typed in the clear from
  the start is only recognized if the field declares it (`textContentType`). Keep anything else that is secret out of a flow the same way, above all in one
  that lives in a repository. A value given with `--set` is visible in the process list while the flow runs; one
  given in the variable `SIMULACRO_VAR_NAME` is not, and a flow reads no other variable of the environment.
- **A PIN on a number pad the app draws itself** is not kept in the session: only that a number key was tapped. A flow you
  record does hold those taps, or it could not repeat them.
- **Global shortcuts** are registered system-wide while Simulacro runs; they read no other keys.
- **Commands travel through files in `/tmp`.** Any process of your user can write them and make a connected app
  shake, report its screen, tap and type, read and change its user defaults, send requests from inside it, simulate network conditions or answer
  its requests with made-up responses. Command, result and defaults files are readable only by your user.
  A file left there by another user of the Mac, or a link, is not read by either side.
- **Exports carry the same secrets.** A HAR file holds headers and bodies as they travelled; the Data tab and
  `simulacro defaults` show whatever the app stores in its user defaults. Both are written for your user only.
- **Nothing is deleted outright.** DerivedData and the previews cache go to the Trash; uninstalling an app and
  resetting the Keychain ask first and cannot be undone. This is accepted for a local development tool.
- **The injected library swizzles system classes** (`URLSession` configuration, AVFoundation, `UIApplication`).
  It forwards requests itself, so certificate pinning and authentication challenges of the app are bypassed
  while connected.

## Reporting a vulnerability

Please do not open a public issue. Use GitHub's **Security ▸ Report a vulnerability** on this repository
(private vulnerability reporting). Include the macOS and Xcode versions and steps to reproduce.

In scope: anything that lets Simulacro affect a release build or a physical device, leak session data to another
user or over the network, run code outside the Simulator, or make the updater
install something else. Simulacro makes no network connection but the one for updates.

Only the latest release is supported.
