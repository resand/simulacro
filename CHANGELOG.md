# Changelog

Notable changes per release. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/);
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

#### Panel and windows

- **About Simulacro, in a window of its own.** The version at a glance, in the menu bar icon's menu too. It used to open Settings, where the rest still is.

## [0.6.0] - 2026-12-30

### Added

#### Network

- **Copy or save many requests at once.** The ones in the list, as filtered, or only the rows you choose (⌘-click, ⇧-click or ⌘A), as text with their headers and bodies. HAR and endpoints follow what is chosen too. Above 5 MB it offers a file instead of the clipboard.

#### Panel and windows

- **A Help menu.** In the menu bar icon and in the app's menu: what's new, send feedback or report a problem, and star the project on GitHub.

### Changed

#### Panel and windows

- **Copy and save in the same place in every tab.** One button in the toolbar of the monitor, with **Copy as Text** and **Save as Text…**, in Activity, Network, Logs, Inspector, Data, Memory and Info. Each had its own, somewhere else and with another name, and most could not save.

#### Settings

- **Simulacro looks for updates when it opens.** Until now it never asked by itself. If there is a new version it shows it once, to update or leave for later, and a dot in the menu bar icon and on the panel's gear stays until you do. It only asks GitHub which one is the latest and downloads nothing until you say so. **Settings ▸ About** turns it off.

### Fixed

#### Activity

- **Opening it no longer freezes the window.** With hundreds of requests on one screen it stopped for several seconds, and again with each new one.

#### Panel and windows

- **The tabs of the monitor no longer vanish in a narrow window.** In Network and Flows, with the list on the left open, they could end up in the overflow menu.
- **Filters stay when you change tabs.** In Activity, Network, Logs, Inspector, Data and Memory, and so does the request being read. They were lost by looking at another tab.

#### Network

- **A finding always shows its requests.** With a domain or a method chosen, opening one of another could leave the list empty.

## [0.5.0] - 2026-12-29

### Added

#### Settings

- **A log of its own.** What Simulacro did and what failed, in `~/Library/Logs/Simulacro/simulacro.log`: until now a message of the panel was gone once closed. It stays on the Mac, takes 1 MB at most and holds no requests, links, typed texts or logs of your apps. **Settings ▸ About** shows it and copies the details for a report: versions, what `simulacro status` says and the last lines.

### Changed

#### Panel and windows

- **Latitude and longitude, each in its field.** In the panel and in saved locations, which now say what is expected while you type. A pair copied from a map can be pasted in either one and fills both, and a button beside them turns them into one field for the points of a route.

#### Settings

- **What is off says why.** In an app opened from Downloads, Open at Login, the terminal command and the guide for agents were gray without a reason. The warning says too that an Applications folder in your home will do, without an administrator account.

## [0.4.1] - 2026-12-28

### Fixed

#### Settings

- **Changing the language reopens Simulacro.** It kept the choice and stayed in the language it was in until you closed it yourself.

## [0.4.0] - 2026-12-28

### Added

#### Connected apps

- **Relaunch Without Connecting.** In the menu of the bolt, to go back to the app as it opens from its icon.

#### Panel and windows

- **Saved texts.** A test user, a password or a key, as a button of the panel (Settings ▸ Saved Actions). It is typed into the active field of the connected app; when it cannot be, or with right click ▸ Copy, it is left in the simulator's clipboard. A secret one is kept in the Mac's keychain, never shown and never written into a recorded flow, and each can be for one app only.

#### Network

- **Copy the endpoint with one press.** Press the path at the top of a request to copy it without its domain or parameters; the button beside the URL copies it whole.

### Fixed

#### Simulator

- **Another simulator is noticed.** Closing one and opening another left the panel with the apps of the first until Simulacro was opened again.
- **Screens that wait for the camera's size.** Some face recognition kits do not start until the camera announces the size of its picture, and stayed on their first screen for ever. It is announced now.
- **Frames lie as on an iPhone.** An app that asks its video output for no orientation gets the picture on its side, as the sensor gives it and as those apps expect: they turned an upright face over. The sides of the Mac's wide picture are left out there, and the preview shows the same part. Apps that ask for an upright picture see no change.

#### Network

- **A readable body is not called encrypted.** An answer that only carries an encrypted token among its data had the lock and "This body looks encrypted". It says now that it carries an encrypted field, and a key can still be given for it.

## [0.3.0] - 2026-12-28

### Added

#### Settings

- **Check for Updates.** In the menu bar menu and in Settings ▸ About: what the latest version on GitHub brings and one button that downloads it, checks its signature, replaces Simulacro in the folder it is in and opens it again. Only when you ask: it is the one time Simulacro uses the internet.
- **What is new, once.** The first time a new version opens it shows what changed since the one you had.

## [0.2.0] - 2026-12-28

### Added

#### Memory

- **Memory tab.** The closed screens that are still in memory, how many objects of each of your classes there are and which grew since the moment you choose, and what the app uses.
- **What piles up.** The classes there are more and more of since you started comparing, and how many screens are one over another: a list that is never emptied, a closure somebody keeps, screens that are pushed and never popped. In Flutter, also what holds them.
- **Flutter too.** The objects of your Dart classes, and the closed widgets that are still in memory with what holds each one: a timer, a subscription, a listener, an observer.
- **Find leaks.** Objects nothing reaches any more, by type and with the property that closes the cycle. No Instruments and no password: about five seconds. Also as a command, `simulacro leaks`.

#### Activity

- **Freezes.** When the app stops answering for over half a second, a row says for how long and in which function, with its file.

#### Simulator

- **Light simulator.** Choose in the panel which services of iOS the simulator starts with (Siri, Health, Home, Apple Watch, iCloud and others) and restart it with only those: less memory for the same app. Its apps and their data stay.
- **The location in use, in sight.** A saved location is ticked while the simulator is there, with its name and a ✕ to take it off.

#### Flows

- **Checks on the network.** `expect /login --status 200` in a flow fails it if the request behind the last step did not answer that: a screen can look right with the server failing behind it. Also as a command, `simulacro expect`.
- **Check that something is gone.** `wait login.error --gone` waits until an element is no longer on screen.
- **Long press and double tap.** `tap <element> --hold 1` and `tap <element> --double`, with a real touch. A recording notes them too.

### Changed

#### Panel and windows

- **Tabs that fit.** In a narrow monitor only the chosen tab keeps its name; the others show their symbol.
- **Level with the window.** The panel starts at the top of the simulator window instead of lower down, which leaves more room for its sections.

### Fixed

#### Simulator

- **Permissions that close the app.** iOS ends an app when one of its permissions changes. The panel now opens it again, connected, and says so: it looked like a crash.

## [0.1.0] - 2026-12-24

### Added

#### Flutter

- **Flutter apps on iOS.** The requests Dart makes (from the first one of the launch, with headers, bodies and times), names on screen, screens in Activity, taps, typing, flows, slow animations, the simulated network and the file and line of what you tap. Simulacro tells by itself whether an app is native or Flutter, and says what does not work there (mocked responses). The README has the table.

#### Activity

- **Marks can have a name.** The field is ready right after leaving one from Activity, and later in its detail or with a right click.
- **One timeline per run.** Grouped by screen, with screens, taps, typing, requests, logs, WebSocket, panel actions, app state and the crash; filters, search, a detail column and "Copy for an agent"; `simulacro activity`.
- **Highlights, or everything.** Ordinary logs folded, pauses, per-screen counts and folding, screen to source file, a log with its context that opens in Logs on its line, pieces of one log joined, and what followed a tap.
- **Mark a moment.** A numbered mark in the run (⌃⌥⌘B, the menu bar, the Activity bar or `simulacro mark`), to copy what came after it (`activity --since-mark`) or cut a flow by it.
- **Compare two runs of an app.** Calls that fail now, are new or gone, changed status or got slower, and screens only one reached (session menu ▸ Compare with, or `simulacro compare`).
- **Write a flow from what you already did.** Pick the stretch, see what it will say, create it (`simulacro activity --flow`). Also a picture of each screen as it appears, how long each stayed and how long it took to be ready, swipes the same way as one row, and where a tap landed only in its detail.
- **Crashes explained.** When a connected app crashes, the monitor shows what happened, the line of the app's code and the stack, read from the report macOS writes; a flow says the app crashed instead of timing out; `simulacro crash` for agents.

#### Network

- **Encrypted bodies.** For apps that encrypt their messages on top of HTTPS: a body that looks encrypted offers Decrypt…, which takes a key (Base64, hex, text, a password or an RSA private key) and finds out the rest: AES-GCM, CBC and ECB, ChaCha20, JWE, RNCryptor and OpenSSL. The result shows as it is typed and stays as a rule for the app, with the key in the keychain.
- **Long bodies, in color and without the wait.** They keep the JSON colors at any usual size, scroll in their own area, and ⌘F searches in them.
- **A padlock in the list.** Open on the requests shown decrypted, closed on the ones shown as they travelled, and orange on the ones that cannot be read.
- **Without a key, in native apps.** Turned on for an app, the monitor reads its bodies with the keys it sees it use through Security, CommonCrypto and CryptoKit. What is decrypted is only shown: not saved, exported or given to agents.
- **Mocked responses with headers and delay.** They can carry their own headers and answer after a while (Settings ▸ Network, or `simulacro mock add --header "Name: value" --delay ms`).
- **`simulacro mock`.** List, add, switch and remove mocked responses from the terminal; the open app picks the change up.
- **Failed requests stand out.** With their reason, domain and code; Findings per endpoint; export of the endpoints as JSON next to HAR.
- **Network and log monitor.** With saved sessions, web view traffic and simulated network conditions.
- **Mocked responses.** Answer any request with a status and body of your choice, with nothing else to install.
- **HAR export.** Of the requests shown.
- **Edit & Resend.** For a request (`resend` command), and WebSocket messages in the log.

#### Inspector

- **It says when it is reading.** What is on show dims while the app moves to another screen, and a small indicator by Refresh covers any other reading. It also notices the new screen sooner.
- **What a screen is made of.** View controllers, accessibility elements, and "inspect on touch" with file and line.
- **Accessibility check.** Of the current screen.
- **Contrast.** In the accessibility check.

#### Data

- **SQLite databases.** The ones in the app's data folder, as a table, with a SQL query field; read-only whatever is typed. `simulacro db` does the same from a terminal (`--sql`).
- **Info tab.** What the chosen app is, read from its bundle: version, architectures, sizes, capabilities, permissions, frameworks inside. Also `simulacro info`.
- **User defaults, edited live.** The connected app's, including app groups.

#### Flows

- **The return key is a step.** Recorded as `type "\n"`, and shown in Activity.
- **Flows for agents.** `# screen: <name>` names a screen (also the one a flow ends on); `flow save`, `flow show`, `flow report` and `flow export`; `screenshot --framed`; one guide shared by `help`, the MCP server and the skill.
- **A board of screens.** One card per screen with lines there and back, screens that can be dragged, notes per step and loose notes.
- **What each screen of a run was made of.** Running a flow with its map notes, per screen, the accessibility elements, the code behind each tap, the requests on the way to it and what the app logged; shown on the board, exported with the flow and copied as a report.
- **A screenshot per step.** With the tap marked, shown as a strip in the Flows tab (`flow --map`), and export/import of a flow with its screenshots as one zip. Import validates the archive and never runs it.
- **A run connects the app by itself.** Running a flow with no connected app relaunches it connected first. A failed run offers to open its screenshot.
- **Flows.** A text file of commands that leads to a screen, run with `simulacro flow <name>` or from the new Flows tab of the monitor, and recorded from what you do in the app (Record, or `flow record`). Passwords are left as placeholders.

#### Captures

- **Recording with the simulated camera.** `AVCaptureMovieFileOutput`, apps that write their own movie from the frames (Flutter's `camera`) and the system's camera screen in video mode give a real movie file.
- **Front camera.** For selfies and identity checks: apps find a back and a front one.
- **YUV frames.** An app that asks its output for them gets them, in two planes; before, they were always BGRA.
- **Document scanner.** The simulated camera also serves VisionKit's `VNDocumentCameraViewController`: a screen with the shutter that hands the app one page.
- **Your own background.** Your own colour, your own two-colour gradient, or a picture of your choice, for screenshots and recordings.
- **Simulated camera.** For connected apps, fed by the Mac's camera.
- **Dots under every touch.** In connected apps, for recordings.
- **A frame for screenshots.** Generic device frame, background and proportion.
- **Measure and compare.** Design overlay, grid, guides and a colour magnifier over a screenshot of the simulator.
- **Recordings with a frame, and trimming.** Frame, background and proportion on recordings; trimming; dragging the last capture out of the panel; `record` and `trim` commands.

#### Simulator

- **Drop any document.** One dropped on the panel or given to `simulacro add` (a PDF, a text file, a folder: anything with no other place) goes to the Files app, under On My iPhone, without replacing what is there. It was refused before.
- **Drop files on the panel.** Root certificates, photos, videos and contacts, `.app` bundles, push files and links. Also `simulacro add`.
- **Routes, languages and resets.** Location routes (on foot, by bike, by car, and the simulator's own), relaunching in another language, region or time zone, quitting and uninstalling the chosen app, resetting the simulator's Keychain.
- **Accessibility, rotation and biometrics.** Reduce motion, reduce transparency, button borders, colour filters for colour blindness, rotation, Face ID / Touch ID, restart and shut down; `rotate`, `accessibility`, `filter` and `biometrics` commands.
- **Physical iPhones and iPads.** As a target for screenshots, video, appearance, deep links, location and launching.
- **Only the tabs that work on a physical device.** With one chosen, the monitor shows Logs, Data and Info; the rest come back with the simulator, or when a saved session is opened.
- **Logs on a physical device.** Relaunch an app installed from Xcode and what it prints, `NSLog` and `Logger` come to the monitor, and stay as a session. Closing Simulacro leaves the app open.
- **Data and Info on a physical device.** Preferences and databases of an app installed from Xcode, read from a copy; its version, whether it is open, what its data takes and its latest crash reports. Also `info` and `db` with `--device`.

#### Connected apps

- **Connection code that is safe to commit.** With no absolute path in it. Also `release.sh`.

#### Panel and windows

- **The icon follows the system.** Light, dark, tinted and clear versions, as chosen in System Settings.
- **Notes and errors in every window.** The monitor and Settings show the same notes and errors as the panel, which is hidden behind them; the menu bar menu shows the last error.
- **A first launch shows how to begin.** It opens Settings with the three steps; the menu offers Open Device Hub when no simulator is running.
- **Keyboard shortcuts in the monitor.** ⌘1 to ⌘7 choose a tab; ⌘0 folds the list on the left and ⌥⌘0 the details on the right, where the tab has them (View menu). The menu bar icon changes while the screen is being recorded.
- **A badge when something needs attention.** On the menu bar icon, about the way Simulacro is set up.
- **Empty tabs say why.** And offer the one thing to do (relaunch the app connected, refresh, record a flow).
- **A panel next to Device Hub.** Screenshots, video and GIF, appearance, deep links, location, push, permissions and the app's data folder.
- **Global shortcuts.** Also hiding the panel, and running a recent build from the menu bar.

#### Settings

- **What’s New has its own window.** What changed in each version, by area, with a filter and a search (Settings ▸ About, or the app menu).
- **About.** The version, when this copy was built, what changed and the license; `simulacro version` (or `--version`) from a terminal.
- **A check when the app opens.** Shown at the top of the menu bar menu, in the panel, in Settings ▸ General and by `simulacro status`. It finds: running from the temporary folder macOS uses for a downloaded app that was never moved (its path dies on the next launch, so the terminal command, the agent set-up and open-at-login are held back), Xcode's simulator tools missing, the library for connected apps not installed, the terminal command pointing to an app that is gone, and open-at-login waiting for approval.
- **English and Spanish.** The whole interface, in either.
- **Tools and Builds.** Error codes, DerivedData and previews cache; build times per project.

#### Terminal and agents

- **The guide for coding agents installs from Settings.** Settings ▸ Agents, now inside the app, with one button for Claude Code and one for the folder Codex, Cursor, Devin and Gemini CLI share.
- **`simulacro status`.** Whether everything is in place (simulator, library, connected app, what was left on); the panel says when the connected app runs an older library.
- **The line to register the server in each agent.** In Settings ▸ Agents. Through MCP an agent can no longer add a root certificate or resend a request to another host.
- **Findings, endpoints and looks.** `simulacro findings` and `simulacro endpoints`; `simulacro flow <name> --variants light,dark,xl` runs a flow once per look and saves a screenshot of each end.
- **The `simulacro` command.** For scripts and coding agents, installable from Settings.
- **More commands.** `tap`, `type`, `swipe`, `wait`, `audit`, `defaults`, `har`, `explain`, `builds` and `devices` commands, and a skill file for coding agents.
- **`simulacro mcp`.** A Model Context Protocol server over the command.

### Changed

#### Activity

- **Actions in the detail.** The detail of a mark or a tap shows its actions (copy from there, new flow from or up to there), not only on a right click; a tap on something with no name says it is a point.
- **Screens are called by their title.** A navigation title, or the type of the app's SwiftUI view or view controller behind it, shown with its file and line; a system class is no longer a name.

#### Inspector

- **It follows the app.** Without pressing Refresh, and it can show the screen as a picture with what VoiceOver reads outlined. It was the Screen tab.

#### Flows

- **Recording no longer writes over a flow.** `simulacro flow record` stops at a name that is taken: add `--replace`, and the old one goes to the Trash.
- **Progress, canvas and undo.** A progress bar with Stop while a flow runs; the board is dragged like a canvas and its moves undo with ⌘Z; a request opens in a sheet; logs are optional when exporting.

#### Panel and windows

- **Live says when no app is connected.** Instead of offering switches with no effect.
- **In the Dock while a window is open.** While the monitor, Settings or another window is open, Simulacro is in the Dock and in ⌘Tab, with its own menu bar (⌘W, ⌘,); it goes back to the menu bar alone when the last one closes.
- **Monitor tabs with icons.** Buttons that fold the sidebar and the details column, a menu bar menu that shows the state and opens any tab. The panel's "Connected" tab is now "Live".

#### Settings

- **Deleting asks first.** For mocked responses, saved actions and network conditions.

#### Terminal and agents

- **`status` dates the last connection.** When it was not today.

#### Security

- **Hardened runtime.** The app is signed with it.
- **What a flow can read.** `${NAME}` is filled from `--set` or from the variable `SIMULACRO_VAR_NAME`, never from the rest of the environment.
- **What an agent may open and write.** Through MCP, an agent opens web links only to hosts the app already talks to (or this Mac) and other links only of the app's own schemes, runs flows by name and never by path, puts no document in Files, and gives no output file to `screenshot`, `har` and `record`.

#### Under the hood

- **Files split by area.** Command, flows, model and tests, with tests for the geometry of the flow board and for reading the command's words.
- **Swift 6 language mode.** Data races are build errors, and it builds with no warnings; sources are grouped in folders by area.

### Fixed

#### Activity

- **New-flow panel and chosen row.** The panel points at its button; the symbol of the chosen row can be made out.
- **Deleting every session.** It also took the one being written, and the connected app disappeared until it was relaunched.
- **Large sessions.** One no longer freezes the window while it opens, and Activity no longer works with the monitor closed.

#### Network

- **Web views logged calls several times.** A page that reuses one `XMLHttpRequest` did, and one that stopped reading a stream of server-sent events did not close its connection.
- **Mocks stopped behind a dialog.** Mocked responses and the simulated network stopped applying while one stayed open for more than ten seconds.
- **A search with no results.** It says so, shows among the filters and is cleared with them.
- **HAR start times.** The start time in HAR files was when the request ended.

#### Data

- **"Database is locked".** A database just opened could answer that instead of its rows.
- **A change could go elsewhere.** To a store, or an app, other than the one on show.
- **A crash report of `segedit`.** Reading an app bundle that names no executable no longer leaves one of Apple's tool.

#### Flows

- **Each look on its own.** With `simulacro flow --variants`, one no longer carries over the one before it, and Ctrl-C leaves the simulator as it was.
- **Saving replaced without asking.** Under the name of another flow, or over one that an agent or another editor had changed. It now asks, and what was there goes to the Trash.
- **Work lost around a run.** Notes and screens moved while a flow was running were lost when it ended; a relaunch or a crash of the app while recording erased the steps noted before; quitting, or changing the language, threw away an unsaved flow without asking; opening another flow right after Stop could mix the two.
- **An impossible position.** In an imported flow, it quit Simulacro.
- **The wrong app relaunched.** `flow --variants` relaunched the app that ran last instead of the one the flow names.

#### Captures

- **Apps that set up the camera in detail.** Flutter's `camera` plugin, and any app that asked the simulated camera for its stabilization, lens, zoom range or photo size once connected, closed. What it does not have now answers nothing.
- **Starting to record closed the app.** With Flutter's `camera` plugin, and any app that takes from the camera how to encode its movie.
- **Faces and image classes with Vision.** They failed in the simulator for lack of hardware; now they are worked out on the processor.
- **Codes read with Vision.** An app that reads them from the frames by itself (Flutter's `mobile_scanner`) got an error in the simulator, or closed.
- **Leaving the camera took nine seconds.** And coming back as many more, in apps that open a second session for the sound.
- **Turning the flash off was an error.** The simulated camera said it had none; it now takes the flash and the torch, which light nothing.
- **The test image showed first.** Opening the simulated camera showed it for a moment, and an app that scans codes could read its QR, before the picture of the Mac.
- **Trimming and framing.** Trimming the same video twice erased the first cut. A screenshot that could not be framed did not say so.
- **Capture sessions wired by hand.** The device of the simulated camera now has a format, so apps that size their preview from it no longer crash.

#### Simulator

- **A simulator booted from Device Hub.** The panel did not notice it, and forgot the chosen app when no simulator was running.
- **A picture that cannot be read.** `simctl` crashes over a picture it cannot read, and the panel showed that crash as the reason. A dropped file is now copied at once, so it cannot vanish before it is read; `simulacro add` checks its file first; and a refusal is said in words.

#### Connected apps

- **Apps that run as Intel ones.** An app with a dependency that has no Apple silicon version for the simulator never connected, and nothing said so.
- **Relaunching shows the new run.** With a saved session open in the monitor, it stayed on that one.
- **A declined redirect never answered.** One the app declines to read its `Location`, as OAuth sign-ins do, now arrives at once.
- **A slow upload held back the rest.** One slow streamed upload stopped every other request of the app.
- **Timeouts longer than 60 seconds.** A request gave up after 60 seconds although the app had set a longer one.
- **Memory grew with every log.** With everything the app printed.
- **Reading a screen could close the app.** `screen` and `inspect` did, when its accessibility code raised an exception.
- **Apps that are only light or only dark.** One declared so was forced to the simulator's appearance.
- **Deleting a rule, and lost commands.** Simulacro quit when deleting a mock rule, a saved action or a network condition. Two commands sent to the app at the same moment could lose one. An answer the app could not write as JSON can no longer take the app down.

#### Panel and windows

- **Icons of the apps of a physical device.** They all had the generic one.
- **Info with nothing to show.** Its bar floated halfway down the window.
- **The monitor showed another app.** With one chosen that has no run of its own, it showed the latest of any other. Now it says there is none, and why.
- **It was not clear that the panel acted on the simulator.** With an iPhone or iPad plugged in, the choice is now in sight under the app, not inside its menu, and the panel says so when it goes back to the simulator. A device slow to answer no longer sends it back.
- **Relaunch connected on a physical device.** The bolt offered it there, where nothing can be connected. It is hidden.
- **Errors of a physical device.** They came whole, dozens of lines long, over the buttons. Now it is a line or two, and an app whose signature has expired is told as such.
- **Relaunch on a physical device.** A Flutter app in debug was left on a blank screen: it says that only Xcode or `flutter run` can open it.
- **Light and dark on a physical device.** The button did not read which one was on, and always sent the same.
- **VoiceOver and the keyboard.** VoiceOver reads the simulator and the connection state in the panel, and the name of each switch; the details of a flow's screen can be reached from the keyboard.
- **Errors out of sight.** One in the panel could be cut or below the settings when every section was open; it now has its own place, with a button to hide it. What a drop said goes away on its own and no longer stays next to the error of the next one.
- **“Connected” with nothing connected.** The panel could say so with no app chosen or no simulator booted.

#### Settings

- **Connection code and paths.** Settings ▸ Connection said the code holds a path of this Mac: it does not.
- **The whole row folds.** In Settings ▸ Builds and in the new-flow preview, not only its arrow.

#### Terminal and agents

- **`info --device` answered with the simulator's app.** It ignored the device.
- **`tap` pressed twice.** On a button made with a primary action.

#### Security

- **A password on show was read.** `simulacro screen` gave the text of a password field while the app was showing it: now only that it has something.
- **A PIN was kept key by key.** When entered on a number pad the app draws itself. Now only that a number key was tapped is kept.
- **A password in a recorded flow.** It was written in plain text when the app's "show password" button was used.
- **Files of another user in `/tmp`.** Another user of the same Mac could leave files there that a connected app would obey, or have Simulacro write through a link of theirs.
- **Code loaded into Simulacro.** Another process of the Mac could load its own and use Simulacro's camera permission.
- **A flow could name any file of the Mac.** One taken from a repository could give it as a screenshot, and exporting the flow put it in the zip.
