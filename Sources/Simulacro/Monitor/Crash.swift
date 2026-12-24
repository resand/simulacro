import Foundation

/// A crash of a connected app, read from the report macOS writes for every process that dies (`.ips`, in
/// ~/Library/Logs/DiagnosticReports). Nothing is added to the app for this.
struct Crash: Hashable {
    struct Frame: Hashable {
        let image: String, symbol: String
        /// Code inside the app's bundle, not a system framework.
        let own: Bool
        let path: String
        let base: UInt64, address: UInt64
    }

    let app: String
    let pid: Int32
    let at: Date
    /// "EXC_BAD_ACCESS (SIGSEGV)".
    let kind: String
    /// What the system adds to the kind: "KERN_INVALID_ADDRESS at 0x0", or the reason it ended the process.
    let detail: String
    /// The stack that explains it, innermost first: the exception's own backtrace when one was thrown, otherwise the
    /// thread that crashed.
    let frames: [Frame]
    let thrown: Bool
    /// What the app wrote on its way down ("*** Terminating app due to uncaught exception…", "Fatal error: …").
    var said = ""
    var report: URL?

    /// The app's frames that say where it happened, nearest first.
    var culprits: [Frame] { frames.filter(\.own) }

    /// The system call the app made last: with an exception, the one that threw.
    var blamed: Frame? {
        guard let first = frames.firstIndex(where: \.own), first > 0 else { return nil }
        return frames[first - 1]
    }

    /// One line for a list or a flow's result.
    var headline: String {
        if !said.isEmpty { return said }
        if thrown, let blamed { return "Exception thrown in \(blamed.symbol)" }
        return detail.isEmpty ? kind : "\(kind): \(detail)"
    }

    /// The crash as text, fixed English: what a person pastes into an issue or an agent reads.
    func text(location: Source.Location? = nil) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines = ["Crash of \(app) (pid \(pid)) at \(format.string(from: at))", "\(kind)\(detail.isEmpty ? "" : ": " + detail)"]
        if !said.isEmpty { lines.append(said) }
        if let location { lines.append("At \(location.file):\(location.line)") }
        lines.append(thrown ? "Exception backtrace:" : "Crashed thread:")
        lines += frames.prefix(Self.shown).map { "  \($0.own ? "*" : " ") \($0.image)  \($0.symbol)" }
        if let report { lines.append("Report: \(report.path)") }
        return lines.joined(separator: "\n")
    }

    static let shown = 24
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")

    /// Reads a report: a line of JSON (the header) and then a JSON document. Nil if it is not a crash of an app.
    static func parse(_ text: String) -> Crash? {
        struct Body: Decodable {
            struct Bundle: Decodable {
                let id: String?
                enum CodingKeys: String, CodingKey { case id = "CFBundleIdentifier" }
            }
            struct Fault: Decodable { let type: String?, signal: String?, subtype: String? }
            struct End: Decodable { let indicator: String? }
            struct Call: Decodable { let imageOffset: UInt64?, symbol: String?, imageIndex: Int? }
            struct Thread: Decodable { let triggered: Bool?, frames: [Call]? }
            struct Image: Decodable { let base: UInt64?, name: String?, path: String? }
            let pid: Int32
            let captureTime: String?
            let bundleInfo: Bundle?
            let exception: Fault?
            let termination: End?
            let threads: [Thread]?
            let lastExceptionBacktrace: [Call]?
            let usedImages: [Image]?
        }
        guard let newline = text.firstIndex(of: "\n"),
            let body = try? JSONDecoder().decode(Body.self, from: Data(text[text.index(after: newline)...].utf8)),
            let app = body.bundleInfo?.id
        else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSS Z"
        let calls = body.lastExceptionBacktrace ?? body.threads?.first { $0.triggered == true }?.frames ?? []
        let images = body.usedImages ?? []
        let home = FileManager.default.homeDirectoryForCurrentUser.path + "/"
        let frames = calls.prefix(200).enumerated().map { index, call -> Frame in
            let image = call.imageIndex.flatMap { images.indices.contains($0) ? images[$0] : nil }
            // The report hides the user's name ("/Users/USER/…"): put the real folder back, or the binary is not found.
            var path = image?.path ?? ""
            if path.hasPrefix("/Users/USER/") { path = home + path.dropFirst("/Users/USER/".count) }
            let base = image?.base ?? 0
            // Every frame but the innermost holds a return address, which may already belong to the next line.
            let offset = (call.imageOffset ?? 0) &- (index > 0 && (call.imageOffset ?? 0) > 0 ? 1 : 0)
            return Frame(
                image: image?.name ?? "?", symbol: call.symbol ?? "?",
                // An installed app lives in a bundle container; everything else on the stack is the system's.
                // On a device the folder is in lower case.
                own: path.range(of: "/Containers/Bundle/Application/", options: .caseInsensitive) != nil
                    || path.contains("/Build/Products/"),
                path: path, base: base, address: base &+ offset)
        }
        let fault = body.exception
        let kind = [fault?.type, fault?.signal.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        return Crash(
            app: app, pid: body.pid, at: body.captureTime.flatMap(format.date) ?? Date(),
            kind: kind.isEmpty ? "Crash" : kind, detail: fault?.subtype ?? body.termination?.indicator ?? "",
            frames: Array(frames), thrown: body.lastExceptionBacktrace != nil)
    }

    /// The last thing the runtime printed before dying, from the lines of the session's log (newest last).
    static func lastWords(_ messages: [String]) -> String {
        for message in messages.reversed() {
            if let range = message.range(of: "Terminating app due to uncaught exception ") {
                // "'NSInvalidArgumentException', reason: '…'" and then the call stack, which the report already has.
                let rest = message[range.upperBound...]
                return String(rest.prefix(while: { !$0.isNewline })).replacingOccurrences(of: "', reason: '", with: ": ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            }
            if let range = message.range(of: "Fatal error: ") {
                return String(message[range.lowerBound...].prefix(while: { !$0.isNewline }))
            }
        }
        return ""
    }

    /// The report of a session's process, if it crashed: same app, same pid, after it started. macOS writes the
    /// report a few seconds after the crash, so "nil" right after an app closes is not yet "it did not crash".
    static func find(_ session: Session) -> Crash? {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "ips" {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            // ponytail: a report is tens of KB and only those written since the session began are read.
            guard changed >= session.start.addingTimeInterval(-2), let text = try? String(contentsOf: file, encoding: .utf8),
                var crash = parse(text), crash.pid == session.pid, crash.app == session.app
            else { continue }
            crash.report = file
            crash.said = lastWords(tail(of: session.url))
            return crash
        }
        return nil
    }

    /// File and line of the first of the app's frames that has one (a thunk or generated code has none).
    func location() -> Source.Location? {
        for frame in culprits.prefix(4) {
            let ref = CodeRef(name: frame.symbol, own: true, image: frame.path, base: frame.base, address: frame.address)
            if let found = Source.locate(ref, images: []), found.line > 0 { return found }
        }
        return nil
    }

    /// The messages in the last stretch of a session's log.
    private static func tail(of url: URL) -> [String] {
        struct Line: Decodable {
            struct Console: Decodable { let message: String }
            let console: Console
        }
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        try? file.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
        let data = (try? file.readToEnd()) ?? Data()
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDecoder().decode(Line.self, from: Data($0)).console.message }
    }
}
