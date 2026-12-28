import Foundation
import os

/// What Simulacro itself did and what failed, in a small file of this Mac: a message of the panel is gone when it closes,
/// and on another Mac there was nothing to look at. It never leaves the Mac by itself.
///
/// It is meant to be handed over, so nothing free goes in: of a command, only words from a list; of an error, its domain
/// and code; of a message of the panel, its sentence in English without what it was filled with. Links, names, paths,
/// identifiers of apps, typed texts and what the apps send or log have no way in.
enum Log {
    static let file = URL.libraryDirectory.appendingPathComponent("Logs/Simulacro/simulacro.log")
    /// Past this, the older half goes.
    static let most = 1_000_000

    /// When each line was last written; nil until `start`: the command, a snapshot and the tests write nothing.
    private static let written = OSAllocatedUnfairLock<[String: Date]?>(initialState: nil)
    private static let queue = DispatchQueue(label: "dev.renes.simulacro.log", qos: .utility)

    /// From the copy in use, when it opens. Asks `xcode-select`, so off the main thread.
    static func start() {
        written.withLock { $0 = [:] }
        let place = CommandLink.temporary() ? ", from a temporary folder" : ""
        queue.async { append(line("Opened. \(Version.report), \(xcode())\(place)"), to: file) }
    }

    /// The last line: written before the app goes away.
    static func stop() {
        write("Closed.")
        queue.sync {}
    }

    // ponytail: the same line once a minute at most, or a question asked every few seconds would fill the file; how many
    // were left out is not said.
    static func write(_ text: String) {
        let now = Date()
        let new = written.withLock { times in
            guard let known = times, now.timeIntervalSince(known[text] ?? .distantPast) >= 60 else { return false }
            if known.count > 200 { times = [:] }
            times?[text] = now
            return true
        }
        if new { queue.async { append(line(text, now), to: file) } }
    }

    /// `what` is written as it is: a fixed sentence.
    static func failed(_ what: String, _ error: any Error) {
        let error = error as NSError
        write("\(what): \(code(error.domain, "\(error.code)") ?? "error \(error.code)")")
    }

    /// The last lines, for a report.
    static func tail(_ count: Int = 60, of file: URL = file) -> String {
        let text = (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return text.split(separator: "\n").suffix(count).joined(separator: "\n")
    }

    static func line(_ text: String, _ date: Date = Date()) -> String {
        "\(date.formatted(Date.ISO8601FormatStyle(timeZone: .current)))  \(text)\n"
    }

    static func append(_ line: String, to file: URL, most: Int = most) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let handle = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard handle >= 0 else { return }
        let data = Data(line.utf8)
        _ = data.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
        let size = lseek(handle, 0, SEEK_END)
        close(handle)
        guard size > most, let all = try? Data(contentsOf: file) else { return }
        let half = all.suffix(most / 2)
        guard let end = half.firstIndex(of: UInt8(ascii: "\n")) else { return }
        try? SharedFile.write(Data(half[(end + 1)...]), to: file.path)
    }

    // MARK: Commands of the simulator

    /// The words of `simctl` and `devicectl` that may be written. Anything else in a command is somebody's.
    private static let words: Set<String> = [
        "addmedia", "appearance", "biometrics", "boot", "clear", "content_size", "copy", "device", "files", "get_app_container", "grant",
        "increase_contrast", "info", "install", "io", "keychain", "launch", "launchctl", "list", "listapps", "location", "openurl",
        "orientation",
        "pbcopy", "privacy", "process", "push", "recordVideo", "reset", "revoke", "screenshot", "set", "settings", "shutdown", "spawn",
        "start",
        "status_bar", "terminate", "ui", "uninstall",
    ]

    static func command(_ tool: String, _ arguments: [String]) -> String {
        ([tool] + arguments.filter(words.contains)).joined(separator: " ")
    }

    /// What the tools say without a code.
    private static let phrases = [
        "No devices are booted", "Invalid device", "Unable to boot device in current state", "unable to find utility",
    ]

    /// The errors named in what a command printed: "NSPOSIXErrorDomain 2", without the sentences around them.
    static func codes(in stderr: String) -> String {
        var found = phrases.filter(stderr.contains)
        for match in stderr.matches(of: /(?:domain=)?([A-Za-z][A-Za-z.]+)(?:, code=| error )(-?\d+)/) {
            if let code = code(String(match.1), String(match.2)), !found.contains(code) { found.append(code) }
        }
        return found.joined(separator: ", ")
    }

    /// With no simulator every question fails, several at a time: that is one thing, said the same way to be said once.
    static func failure(_ command: String, _ status: Int32, _ stderr: String) -> String {
        let codes = codes(in: stderr)
        if codes == "No devices are booted" { return "No simulator is booted." }
        return "\(command): failed with \(status)" + (codes.isEmpty ? "" : " (\(codes))")
    }

    /// Only of Apple's: an app's own domain names the app.
    private static func code(_ domain: String, _ number: String) -> String? {
        let known = domain.hasPrefix("com.apple.") || domain.wholeMatch(of: /(NS|FB|LS|UN|MI|RBS|IX|AV)[A-Za-z]*Domain/) != nil
        return known ? "\(domain) \(number)" : nil
    }

    // MARK: Messages of the panel

    private static func table(_ language: String?) -> [String: String] {
        Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language)
            .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
    }
    private static let own = table(Bundle.main.preferredLocalizations.first)
    private static let inEnglish = table("en")

    /// A message just shown. One that is not of ours comes from a command, which has its own line.
    static func shown(_ message: String) {
        guard !message.isEmpty, written.withLock({ $0 != nil }), let text = english(message, own: own, english: inEnglish) else { return }
        write("Said: \(text)")
    }

    static func text(_ key: String) -> String { blank(inEnglish[key] ?? key) }

    /// The sentence `message` was made from, in English, with "…" where something was filled in.
    static func english(_ message: String, own: [String: String], english: [String: String]) -> String? {
        if let same = own.first(where: { $0.value == message }) { return english[same.key].map(blank) }
        let format = own.filter { made(message, from: $0.value) }.max { $0.value.count < $1.value.count }
        return format.flatMap { english[$0.key] }.map(blank)
    }

    private static func blank(_ format: String) -> String { format.replacing(/%(\d+\$)?[\d.]*l*[@df]/, with: "…") }

    /// Whether filling `format` in gives `message`. One with hardly any words of its own would take anything.
    private static func made(_ message: String, from format: String) -> Bool {
        let pieces = blank(format).components(separatedBy: "…")
        guard pieces.count > 1, pieces.joined().count >= 12, message.hasPrefix(pieces[0]), message.hasSuffix(pieces[pieces.count - 1])
        else { return false }
        var rest = message[...]
        for piece in pieces where !piece.isEmpty {
            guard let found = rest.range(of: piece) else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }

    /// "Xcode 27.0", of the one the command line tools use.
    private static func xcode() -> String {
        let folder = FlowMap.run("/usr/bin/xcode-select", ["-p"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = URL(fileURLWithPath: folder).deletingLastPathComponent().appendingPathComponent("Info.plist")
        guard let version = NSDictionary(contentsOf: info)?["CFBundleShortVersionString"] as? String else { return "no Xcode" }
        return "Xcode \(version)"
    }
}
