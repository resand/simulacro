# Working on Simulacro with an agent

Simulacro is a macOS menu bar app (Swift 6, SwiftUI) and an Objective-C library it loads into apps in the iOS simulator. They talk through files. This page is only what an agent gets wrong without being told; the rest is in:

- [CONTRIBUTING.md](CONTRIBUTING.md): where each thing goes and the rules of the code.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): the two halves, their files and the protocol. Read it before changing a path in `/tmp`, a command or a JSON key.
- [README.md](README.md): what each feature does and its limits.

To *use* Simulacro from an agent instead, read [skills/](skills).

## Commands

```bash
swift build --build-tests && swift test --skip-build --parallel   # quick
swift format -i -r Sources Tests TestApp Package.swift            # format
./check.sh                                                        # format lint and tests: must pass before you say it is done
./run.sh                                                          # builds, replaces .build/Simulacro.app and opens it
```

If Simulacro is in use, build elsewhere: `APP=<folder>/Simulacro.app NO_OPEN=1 ./run.sh`.

## Do not

- **Expose anything to a network.** No ports, tunnels, Bonjour or telemetry. MCP is stdio only. The one connection is `Update.swift`, to GitHub, when the app opens (a setting turns it off) or the person presses Check for Updates; it downloads only when told to. Do not add another, or offer it to agents.
- **Touch the person's apps or devices.** Do not relaunch, uninstall or change them, shut down their simulator, or cause a permission or administrator prompt. Test in `TestApp/`; launching it also takes their app from the front, so say so.
- **Let decrypted bodies leave the monitor.** They are not saved in the session, exported or given to an agent.
- **Record what is typed in a session**, or read a secure field, not even in a flow (`${PASSWORD}`).
- **Run SQL that writes** (`LocalDB.isQuery`, plus `-readonly -safe`).
- **Delete for good.** Sessions and flows ask first and go to the Trash.
- **Remove the hardened signature** in `run.sh`: without it another process inherits the camera permission.
- **Use `devicectl … settings voiceover`:** it turns off the accessibility of the simulator's apps, and `screen` and `tap` find nothing.

## Easy to get wrong

- A connected app keeps the library it loaded. After changing `Injected/`, relaunch it; `simulacro status` says when it is out of date.
- In `Injected/`, guard every private selector and key, bound every read and never block the main thread. In UIKit classes that others hook too, use `method_setImplementation` and keep the original.
- Files in `/tmp` go through `SharedFile` (Mac) and `SMCOwnFile` (library): they check the owner and refuse links.
- Every text on screen is a key in both `en` and `es`. What the command prints, and what is copied or exported, is always in English.
- With two simulators booted, `booted` is ambiguous. Try each `simctl` command in a terminal before relying on it, and put back what you change.
- "No error" is not "it works": check with something there to be found.

## Checking a view

`SIMULACRO_SNAPSHOT=<file.png> SIMULACRO_SNAPSHOT_VIEW=<view> <app>/Contents/MacOS/Simulacro` draws one view to a file and only reads. Views: empty (the panel), `notices`, `device`, `design`, `news`, `update:<step>`, `settings:<section>`, `monitor:<tab>`. Glass is not drawn. The picture can hold the person's data: delete it. Say what you did not see on a real screen.
