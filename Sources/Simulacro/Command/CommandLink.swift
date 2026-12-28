import Foundation

/// The `simulacro` command on the PATH: a symlink to this app's executable, created from Settings.
// ponytail: /usr/local/bin only (on every Mac's default PATH); the link dies if the app is moved,
// and Settings then offers to install it again. Add a per-user folder if asking for a password bothers.
enum CommandLink {
    static let path = "/usr/local/bin/simulacro"
    static var target: String { Bundle.main.executablePath ?? "" }
    static var installed: Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == target }

    /// macOS runs a freshly downloaded app that was never moved from a random read-only folder, a new one on every
    /// launch (app translocation): a path taken from there, in a link or in an agent's settings, is dead by the next.
    static func temporary(_ path: String = target) -> Bool { path.contains("/AppTranslocation/") }

    /// The link is there and runs some copy of Simulacro, this one or another: `simulacro` works in a terminal.
    static var usable: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)).map { FileManager.default.isExecutableFile(atPath: $0) } ?? false
    }

    /// A path as one safe word of a `sh` command.
    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Creates the link, asking for an administrator password when the folder needs it. Returns the error, if any.
    static func install() -> String? {
        let files = FileManager.default
        let isLink = (try? files.destinationOfSymbolicLink(atPath: path)) != nil
        // Never replace something that is not ours to replace: a real file with that name.
        if files.fileExists(atPath: path), !isLink { return String(format: L("settings.command_exists"), path) }
        let folder = (path as NSString).deletingLastPathComponent
        let command = "mkdir -p \(quoted(folder)) && ln -sfh \(quoted(target)) \(quoted(path))"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            process.waitUntilExit()
            if process.terminationStatus == 0 { return nil }
        }
        // The folder belongs to root: same command through the system's password prompt.
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var failure: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&failure)
        guard let failure else { return nil }
        if failure[NSAppleScript.errorNumber] as? Int == -128 { return nil }  // cancelled by the user
        Log.write("The terminal command could not be installed: error \(failure[NSAppleScript.errorNumber] as? Int ?? 0)")
        return failure[NSAppleScript.errorMessage] as? String ?? "\(failure)"
    }
}
