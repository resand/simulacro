import Foundation

/// What the command says about itself.
extension CLI {
    /// How to work with the command, for whoever reads it cold: the end of `help`, the server's instructions over
    /// MCP, and the text `skills/simulacro/SKILL.md` repeats. One place, so the three cannot drift apart.
    static let guide = """
        Working with it:
          The loop: `screen` (what is there) → `tap` / `type` / `swipe` → `wait <element>` → check the effect with
          `requests --last 5`, `logs --last 20` or a screenshot. Options go after the command.
          Most commands need a connected app in front. "No connected app answered" means there is none: `relaunch`.
          When something does not behave, `status` says what is missing or was left on.
          `mark` before trying something, then `activity --since-mark`, gives only what that did.
          `screenshot` is plain, for reading positions; `screenshot <file> --framed` is the picture meant for people.

        Documenting a flow (screens with a name and a description):
          1. Walk it once with the loop, noting each step that worked.
          2. `flow save <name> <line>...`, one line per step. Above a step, `# screen: <name>` names the screen that
             step is done on and any other `#` line is the step's description. A `# screen:` line after the last
             step names the screen the flow ends on. A name is kept exactly as written; a screen with none is
             called by its heading, so name only what the heading does not already say.
          3. `flow <name> --map` runs it and keeps a screenshot per step next to the flow.
          4. `flow report <name>` reads the result back: per step its screen, note, services called, what was
             tapped (with its code) and accessibility. `flow export <name>` packs it all as a zip to hand over.
          Never write a password in a flow: put ${PASSWORD} and pass it with `--set PASSWORD=...` or SIMULACRO_VAR_PASSWORD.
        """

    static let help = """
        simulacro: logs and network of the connected apps, and actions on the booted simulator.

          simulacro version                  This copy's version and when it was built
          simulacro status                   Is everything in place? Simulator, library, connected app, what is left on
                                             (ok / warn / fail, one per line; changes nothing)
          simulacro sessions                 Saved sessions, most recent first (no., app, start, state, file)
          simulacro requests [options]       Requests of a session: no., time, method, status, ms, URL
          simulacro activity [options]       Everything a session did, in order: screens, taps, requests, logs, crash
                                             (--kind screen,touch,request,log,web,socket,action,life,crash,mark  --errors  --last n)
          simulacro compare [no.] [no.]      Two runs side by side (session numbers; default: the latest and the one
                                             before it of the same app): calls that fail now, are new or gone, answer
                                             with another status or got slower, and screens only one of them reached
          simulacro mark [text]              Leaves a mark at this moment in the connected run; `activity --since-mark`
                                             then gives only what happened after the last one
          simulacro activity --flow          What was tapped, swiped and typed in a session, written as a flow
                                             (--last n = only the last n; typed text is a ${TEXT} to fill in)
          simulacro crash [--session n]      Why the app of a session crashed: reason, file and line, stack
          simulacro request <no.> [options]  One full request as JSON (headers and bodies)
          simulacro resend <no.> [edits]     Has the connected app send that request again; edits: --method, --url,
                                             --body, --header "Name: value" (replaces or adds one header)
          simulacro har [file] [options]     The requests of a session as a HAR file; prints its path
          simulacro db [file] [table]        The SQLite databases in the app's data folder (`--app <bundle id>`), read-only:
                                             the files, the tables of one, or the first 200 rows of a table;
                                             `db <file> --sql "<query>"` answers a query (it cannot write)
          simulacro findings [options]       Per endpoint: what fails, repeats within 5 s, is slow or is called most
          simulacro endpoints [options]      The endpoints of a session as JSON: shape only, no values, headers or bodies
          simulacro logs [options]           Log: time, source, level, message
          simulacro screenshot [file]        Screenshot of the simulator; prints the path of the PNG. `--framed` adds the
                                             frame and background chosen in Settings (plain is what to read positions from)
          simulacro record <seconds> [file]  Records the simulator for that long (MP4, with the frame chosen in Settings)
          simulacro trim <file> <from> <to>  Keeps the seconds between the two marks; prints the new file
          simulacro open <url>               Opens a link in the simulator
          simulacro add <file or link>...    Hands files to the simulator by their type: root certificate (.cer .crt .der .pem,
                                             trusted; only resetting the keychain removes it), photos, videos and contacts,
                                             .app bundle (installed), push file (.apns; `--app <bundle id>` if it names none).
                                             Anything else (a PDF, a folder) goes to the Files app, On My iPhone
          simulacro screen                   Current screen of the connected app: controllers or SwiftUI view,
                                             and elements with accessibility identifier, label and position
          simulacro inspect <x> <y>          What is at that point (coordinates from `screen`): view, controller, actions
                                             with their method, and the file and line of each (apps built for debugging)
          simulacro tap <identifier>         Activates an element as a tap would (identifier from `screen`); also
                                             `tap --label <text>` and `tap <x> <y>`. `--index <n>` skips earlier matches;
                                             `--hold <s>` is a long press and `--double` a double tap
          simulacro type <text> [--clear]    Types into the field that has the keyboard (tap it first); "\n" presses return
          simulacro swipe <direction> [x y]  Scrolls: up, down, left or right; at a point, or the largest scroll view
          simulacro wait <identifier>        Waits until an element is on screen (`--label <text>`, `--timeout <s>`, default 10);
                                             `--gone` waits until it is not
          simulacro expect <part of the URL> Waits for the answer to a request and fails if it is not the one expected
                                             (`--status 200` or `2xx`, default any that is not an error; `--method M`,
                                             `--timeout <s>`). In a flow, a request made since the last tap, typing or swipe
          simulacro relaunch [bundle id]     Starts the app again, connected, and waits until it answers (default: the app
                                             of the latest session). The usual first line of a flow
          simulacro flow                     Saved flows. `flow <name or file>` runs one: a text file of these commands, one
                                             per line (`#` comments), stopping at the first that fails. A `tap` waits for
                                             its element (`--timeout <s>`). `--restart` relaunches the app first, to begin from its first screen;
                                             `--until <n>` stops after step n and leaves the app there;
                                             `--map` keeps a screenshot per step next to the flow;
                                             `--variants light,dark,xl` runs it once per look, with a screenshot of each end. `${NAME}` is filled from `--set NAME=value`
                                             or the variable SIMULACRO_VAR_NAME, so a password never sits in the file
          simulacro flow save <name> <line>...   Saves a flow: each further argument is a line (or one argument with line
                                             breaks). Checked whole first; `--replace` to overwrite one
          simulacro flow show <name>         The text of a saved flow
          simulacro flow report <name>       A saved flow step by step: its screen's name, its note, and from the last
                                             `--map` run the services called, what was tapped (and its code) and accessibility
          simulacro flow export <name> [file]   The flow, its screenshots and that report data as a zip; prints its path.
                                             No logs unless `--with-logs`; never headers or bodies
          simulacro flow record <name>       Notes what is done by hand in the app for `--seconds <n>` (default 30) and
                                             saves it as a flow: taps by identifier or label, scrolls, typed text.
                                             Passwords are left as ${PASSWORD}; a last line checks the screen reached.
                                             One with that name is kept unless `--replace`
          simulacro audit                    Accessibility check of the screen: missing labels, small targets, same names, low contrast
          simulacro defaults [--suite <id>]  User defaults of the connected app: key, type, value
          simulacro defaults set <key> <type> <value>   type: string, bool, int, real or json
          simulacro defaults remove <key>
          simulacro shake                    Shake gesture in the connected app
          simulacro leaks [--objects]        What should not be in memory: closed screens and leaked types (exit code 2)
          simulacro memory                   Low-memory warning in the connected app
          simulacro explain <code>           What an error code means: "NSURLErrorDomain -1009", "-1009", "OSStatus -25300"
          simulacro info [bundle id]         What an installed app is: version, architectures, sizes, capabilities, frameworks
          simulacro builds                   Xcode build times: project, builds, last, average of ten, last 7 days
          simulacro rotate <how>             Turns the simulator: left, right, portrait, landscapeLeft, landscapeRight
          simulacro accessibility <what> <on|off>   what: motion (reduce), transparency (reduce) or borders
          simulacro filter <type>            Color filter: off, grayscale, protanopia, deuteranopia or tritanopia
          simulacro biometrics <what>        Face ID / Touch ID: enroll, unenroll, match or fail
          simulacro network [mode]           Simulated network: normal, offline, slow, edge, flaky or "<ms> <KB/s> <% failures>"
          simulacro mock                     Mocked responses: no., on/off, method, part of the URL, status, name
          simulacro mock add <part of URL>   Answers matching requests itself (`*` stands for anything): `--status n`
                                             (default 200), `--body <text>`, `--method M`, `--type <content type>`,
                                             `--header "Name: value"` (as many as needed), `--delay <ms>`,
                                             `--name <text>`. First match wins and a new rule goes first.
                                             `mock on|off|remove <no.>`. Applied while Simulacro is open

          simulacro mcp                      Serves these commands as a Model Context Protocol server on stdin/stdout
          simulacro devices                  Connected physical iPhones and iPads: identifier, name, system

        Options:
          --device <id>     Act on that physical device instead of the booted simulator. Works with screenshot, open,
                            info, db and what `devicectl` offers; anything that needs a connected app is simulator-only
          --session <no.>   Session from `simulacro sessions` (default 1, the most recent)
          --last <n>        Only the last n
          --filter <text>   Only what contains the text (URL or message)
          --errors          Only errors (failed requests or status >= 400; log entries of level error)
          --source <source> In logs: app, web or system (default app and web)

        Sessions are JSONL files in ~/Library/Application Support/Simulacro/Sessions. They store headers with tokens.
        """
        + "\n\n" + guide
}
