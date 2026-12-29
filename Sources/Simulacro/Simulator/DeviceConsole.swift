import Foundation
import os

/// The logs of an app of a physical device: what it prints, `NSLog` and `Logger`, from the moment it is launched here.
/// Nothing is added to the app. They go to a session file like those the library writes, with the device named in it.
// ponytail: `Logger`'s debug level does not come, nor the level or subsystem of the others; one app at a time.
final class DeviceConsole: Sendable {
    private let process = Process()

    /// Launches the app, closing the one that was open. `arguments` are `devicectl`'s for launching it; `ended` is called once,
    /// on the main thread: with why it could not be launched, or nil when it was, and has now closed. `blank`: it is a Flutter
    /// app in debug, which stays open on an empty screen with nothing on it to say why.
    static func start(
        _ arguments: [String], app: String, name: String, device: String, place: String, in folder: URL,
        blank: @escaping @MainActor @Sendable () -> Void, ended: @escaping @MainActor @Sendable (String?) -> Void
    ) -> DeviceConsole {
        let console = DeviceConsole()
        let process = console.process
        let (out, err) = (Pipe(), Pipe())
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["devicectl"] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch {
            let message = error.localizedDescription
            Log.failed("devicectl launch", error)
            DispatchQueue.main.async { ended(message) }
            return console
        }
        // The session is that of `devicectl`, a process of this Mac which lives as long as the app does: that is how the
        // rest of Simulacro knows whether a session is still going.
        let pid = process.processIdentifier
        struct State {
            var file: URL?
            var waiting: [Message] = []  // until it is known that the app opened
            var errors = ""
            var written = 0
        }
        let state = OSAllocatedUnfairLock(initialState: State())
        let write = { @Sendable (messages: [Message]) in
            state.withLock { state in
                guard let file = state.file else {
                    state.waiting += messages
                    return
                }
                for message in messages where state.written < 100_000_000 {  // where the library stops too
                    guard let line = message.line(app: app) else { continue }
                    state.written += line.count
                    Activity.append(line, to: file)
                }
            }
            if messages.contains(where: { $0.text.contains("Cannot create a FlutterEngine instance in debug mode") }) {
                DispatchQueue.main.async { blank() }
            }
        }
        let readers = DispatchGroup()
        func read(_ pipe: Pipe, _ handle: @escaping @Sendable (String) -> Void) {
            DispatchQueue.global(qos: .userInitiated).async(group: readers) {
                var rest = Data()
                while true {
                    let fresh = pipe.fileHandleForReading.availableData
                    rest += fresh.filter { $0 != UInt8(ascii: "\r") }  // the device ends its lines as a terminal does
                    guard !fresh.isEmpty else { break }
                    guard let end = rest.lastIndex(of: UInt8(ascii: "\n")) else { continue }
                    handle(String(decoding: rest[..<end], as: UTF8.self))
                    rest = Data(rest[rest.index(after: end)...])
                }
                if !rest.isEmpty { handle(String(decoding: rest, as: UTF8.self)) }
            }
        }
        read(out) { text in
            var lines = text.components(separatedBy: "\n")
            if lines.contains(where: { $0.hasPrefix("Launched application with ") }) {
                let file = create(app: app, name: name, device: device, place: place, pid: pid, in: folder)
                let early = state.withLock { state in
                    state.file = file
                    defer { state.waiting = [] }
                    return state.waiting
                }
                write(early)
            }
            lines.removeAll { $0.hasPrefix("Launched application with ") || $0.hasPrefix("Waiting for the application to terminate") }
            let now = Date().timeIntervalSince1970
            write(lines.filter { !$0.isEmpty }.map { Message(time: now, text: $0) })
        }
        read(err) { text in
            state.withLock { if $0.file == nil, $0.errors.count < 20_000 { $0.errors += text + "\n" } }
            write(Message.parse(text))
        }
        DispatchQueue.global().async {
            readers.wait()
            process.waitUntilExit()
            let failure = state.withLock { $0.file == nil ? $0.errors : nil }
            let status = process.terminationStatus
            let killed = process.terminationReason == .uncaughtSignal
            if !killed, status != 0, let failure { Log.write(Log.failure("devicectl launch", status, failure)) }
            DispatchQueue.main.async {
                ended(killed ? nil : failure.map { PanelModel.problem(status, $0.trimmingCharacters(in: .whitespacesAndNewlines)) })
            }
        }
        return console
    }

    /// Stops listening and leaves the app open. Only SIGKILL does: `devicectl` hands any other signal on to the app, which closes.
    func stop() { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

    private static func create(app: String, name: String, device: String, place: String, pid: Int32, in folder: URL) -> URL? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let file = folder.appendingPathComponent("\(format.string(from: Date()))-\(app)-\(pid).jsonl")
        let session: [String: Any] = [
            "app": app, "name": name, "kind": "native", "pid": pid, "start": Date().timeIntervalSince1970, "device": device, "place": place,
        ]
        guard var line = try? JSONSerialization.data(withJSONObject: ["session": session]) else { return nil }
        line.append(UInt8(ascii: "\n"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return FileManager.default.createFile(atPath: file.path, contents: line, attributes: [.posixPermissions: 0o600]) ? file : nil
    }

    struct Message: Equatable, Sendable {
        var time: Double
        var text: String
        var origin = ""

        /// As the library writes it (`SystemLog.m`).
        func line(app: String) -> Data? {
            var console = ["level": "log", "message": text, "page": ""]
            if !origin.isEmpty { console["origin"] = origin }
            var data = try? JSONSerialization.data(withJSONObject: ["app": app, "time": time, "console": console])
            data?.append(UInt8(ascii: "\n"))
            return data
        }

        /// What comes through stderr: "2026-12-21 23:42:57.029106-0600 TestApp[694:15163] [category] text", where the text may
        /// go on over several lines. The time is the device's.
        static func parse(_ text: String, now: Double = Date().timeIntervalSince1970) -> [Message] {
            let stamp = /^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3})\d*([+-]\d{4})? .*?\[\d+:\d+\] (?:\[([^\]]*)\] )?(.*)$/
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            var messages: [Message] = []
            var open = false
            for line in text.components(separatedBy: "\n") {
                if let found = line.wholeMatch(of: stamp) {
                    format.dateFormat = found.2 == nil ? "yyyy-MM-dd HH:mm:ss.SSS" : "yyyy-MM-dd HH:mm:ss.SSSZ"
                    let time = format.date(from: String(found.1) + (found.2 ?? ""))?.timeIntervalSince1970
                    messages.append(Message(time: time ?? now, text: String(found.4), origin: String(found.3 ?? "")))
                    open = true
                } else if open {
                    messages[messages.count - 1].text += "\n" + line
                } else if !line.isEmpty {
                    messages.append(Message(time: now, text: line))
                }
            }
            return messages
        }
    }
}
