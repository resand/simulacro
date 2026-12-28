import Foundation
import os

/// What the commands share: errors, Xcode's tools, the connected app and the list of sessions.
extension CLI {
    /// Sends a command with a payload and prints one line about what the app did.
    static func remote(_ name: String, _ payload: [String: Any], _ describe: ([String: Any]) -> String) -> Int32 {
        switch Remote.request(name, payload) {
        case .success(let answer):
            let line = describe(answer)
            if !line.isEmpty { print(line) }
            return 0
        case .failure(let failure): return fail(failure.message)
        }
    }

    /// Reads the screen until an element with that identifier or label is on it. A screen takes its time to load:
    /// asking again is what makes a step hold, not a fixed pause.
    /// `still`: it must also be in the same place on two readings in a row. Seen with TestApp: right after a swipe
    /// an element was on screen for one reading and scrolled away by the time the tap came.
    static func find(identifier: String?, label: String?, timeout: String?, still: Bool = false) -> ScreenInfo.Element? {
        let deadline = Date().addingTimeInterval(timeout.flatMap(Double.init) ?? 10)
        var last: String?
        repeat {
            let found = ScreenInfo.capture()?.elements.first {
                label.map($0.label.caseInsensitiveCompare) == .orderedSame || (identifier != nil && $0.identifier == identifier)
            }
            if let found, !still || last == "\(found.frame)" { return found }
            last = found.map { "\($0.frame)" }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return nil
    }

    /// Reads the screen until no element with that identifier or label is on it: `false` if it stayed, `nil` if the app
    /// never answered. Two readings in a row: between two screens there is a moment with nothing on either.
    static func gone(identifier: String?, label: String?, timeout: String?) -> Bool? {
        let deadline = Date().addingTimeInterval(timeout.flatMap(Double.init) ?? 10)
        var answered = false
        var missing = 0
        repeat {
            if let screen = ScreenInfo.capture() {
                answered = true
                let there = screen.elements.contains {
                    label.map($0.label.caseInsensitiveCompare) == .orderedSame || (identifier != nil && $0.identifier == identifier)
                }
                missing = there ? 0 : missing + 1
                if missing == 2 { return true }
            }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return answered ? false : nil
    }

    /// Starts the app again with the library injected and waits until it answers, so the next step can act at once.
    static func relaunch(_ app: String, timeout: Double) -> Int32 {
        guard let library = Simctl.injectable else { return fail("The injected library is missing next to the app.") }
        // The copy the connection code loads, kept the same as the one injected here: `status` tells a run with an
        // older library by when that copy was last replaced.
        Simctl.installSharedLibrary()
        setenv("SIMCTL_CHILD_DYLD_INSERT_LIBRARIES", library, 1)
        guard tool("simctl", ["launch", "--terminate-running-process", "booted", app], quiet: true) == 0 else {
            return fail("Could not launch \(app) on the booted simulator.")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let screen = ScreenInfo.capture(), screen.app == app { return 0 }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return fail("Launched \(app), but it did not answer: is something covering it, like a system alert?")
    }

    static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }

    /// The app of the latest run on the simulator: what a command that acts there takes when none is named.
    static func lastApp() -> String? { sessions().first { $0.device.isEmpty }?.app }

    static func sessions() -> [Session] {
        let files = (try? FileManager.default.contentsOfDirectory(at: PanelModel.sessionsFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "jsonl" }.compactMap(Session.init).sorted { $0.start > $1.start }
    }

    /// Runs an async piece to its end from the command, which is synchronous.
    static func wait<T: Sendable>(_ work: @escaping @Sendable () async -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock<T?>(initialState: nil)
        Task.detached {
            let value = await work()
            result.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        return result.withLock { $0 }
    }

    static func simctl(_ arguments: [String]) -> Int32 {
        guard let device = Simctl.device else { return tool("simctl", arguments) }
        guard let translated = Devices.translate(arguments, device: device) else { return fail(Simctl.notOnDevice) }
        return tool("devicectl", translated)
    }

    /// What an Xcode tool prints, trimmed; empty if it could not run.
    static func output(_ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tool(_ name: String, _ arguments: [String], quiet: Bool = false) -> Int32 {
        let process = Process()
        if quiet {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = [name] + arguments
        do { try process.run() } catch { return fail(error.localizedDescription) }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
