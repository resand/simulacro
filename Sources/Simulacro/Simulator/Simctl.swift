import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import os

enum GIF {
    static func make(from video: URL) async -> URL? {
        let asset = AVURLAsset(url: video)
        guard let seconds = try? await asset.load(.duration).seconds, seconds > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: Prefs.gifWidth, height: Prefs.gifWidth * 3)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
        let fps = Prefs.gifFPS
        let count = max(1, Int(seconds * fps))
        let url = video.deletingPathExtension().appendingPathExtension("gif")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { return nil }
        let loop = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
        let delay = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        CGImageDestinationSetProperties(destination, loop)
        for index in 0..<count {
            let time = CMTime(seconds: Double(index) / fps, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image {
                CGImageDestinationAddImage(destination, image, delay)
            }
        }
        return CGImageDestinationFinalize(destination) ? url : nil
    }
}

enum Simctl {
    /// Path of the library that gets injected: inside the .app or, with `swift run`, in `.build/`.
    static let injectable: String? = {
        let name = "SimulacroInjected.dylib"
        if let url = Bundle.main.resourceURL?.appendingPathComponent(name), FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        var folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<5 {
            guard let current = folder else { break }
            let candidate = current.appendingPathComponent(name).path
            if FileManager.default.fileExists(atPath: candidate) { return candidate }
            folder = current.deletingLastPathComponent()
        }
        return nil
    }()

    /// Where a copy of the library is kept for apps that load it themselves: the same place on every Mac, relative
    /// to the user's home, so the connection code carries no absolute path and can be committed.
    static let sharedLibrary = "Library/Application Support/Simulacro/SimulacroInjected.dylib"

    /// Puts the current library at `sharedLibrary`. A new file renamed over the old one, never written in place:
    /// an app that has the old one loaded keeps its pages.
    @discardableResult
    static func installSharedLibrary(from source: String? = injectable, home: URL = .homeDirectory) -> Bool {
        guard let source, let data = FileManager.default.contents(atPath: source) else { return false }
        let target = home.appendingPathComponent(sharedLibrary)
        if FileManager.default.contents(atPath: target.path) == data { return true }
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: target, options: .atomic)) != nil
    }

    /// What the user pastes at their app's startup. `SIMULATOR_HOST_HOME` is the Mac user's home, as the simulator
    /// gives it to every app: no path of this Mac ends up in their repository.
    static func connectionCode(comment: String) -> String {
        """
        #if DEBUG && targetEnvironment(simulator)
        // \(comment)
        if getenv("SIMULACRO_LOADED") == nil, let home = getenv("SIMULATOR_HOST_HOME") {
            _ = dlopen(String(cString: home) + "/\(sharedLibrary)", RTLD_NOW)
        }
        #endif
        """
    }

    // ponytail: "booted" lets simctl choose when several simulators are booted;
    // add a UDID picker when they need to be told apart.
    /// The physical device the actions go to, or nil for the booted simulator. Set by the panel's target menu
    /// (and by `--device` in the command); read on the main thread.
    nonisolated(unsafe) static var device: String?
    /// Plain English: the error of an action a device has no equivalent for (the panel shows its own, localized).
    static let notOnDevice = "Not available on a physical device."

    static let devicesFolder = URL.libraryDirectory.appendingPathComponent("Developer/CoreSimulator/Devices")

    /// Whether that simulator is still on, from the file where it keeps its state: asked all the time, `simctl` would be a
    /// process each. In doubt it is on, unless it is no longer there.
    static func isBooted(_ udid: String, in folder: URL = devicesFolder) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(udid)/device.plist")) else { return false }
        let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        return plist?["state"] as? Int ?? 3 == 3
    }

    /// Runs `xcrun simctl` (or, with a device as target, its `devicectl` twin) and delivers
    /// (exit code, stdout, stderr) on the main thread.
    @discardableResult
    static func run(
        _ arguments: [String], stdin: String? = nil, environment: [String: String] = [:], tool: String = "simctl",
        completion: @escaping @MainActor @Sendable (Int32, String, String) -> Void
    ) -> Process {
        let process = Process()
        let out = Pipe()
        let err = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        if tool != "simctl" {
            process.arguments = [tool] + arguments  // already in that tool's own words
        } else if let device {
            guard let translated = Devices.translate(arguments, device: device, environment: environment) else {
                DispatchQueue.main.async { completion(-2, "", notOnDevice) }
                return process
            }
            process.arguments = ["devicectl"] + translated
        } else {
            process.arguments = ["simctl"] + arguments
        }
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        }
        process.standardOutput = out
        process.standardError = err
        let input = stdin.map { _ in Pipe() }
        if let input { process.standardInput = input }
        let command = Log.command(process.arguments?.first ?? tool, Array(process.arguments?.dropFirst() ?? []))
        do { try process.run() } catch {
            Log.failed(command, error)
            DispatchQueue.main.async { completion(-1, "", error.localizedDescription) }
            return process
        }
        // A recording lasts as long as it is wanted.
        let started = Date()
        if !arguments.contains("recordVideo") {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
                if process.isRunning { Log.write("\(command): no answer after 10 s") }
            }
        }
        // Both pipes are drained while the process runs: waiting for it to exit first would hang for good once
        // the output outgrew the pipe buffer (64 KB; `listapps` on a simulator with many apps gets there).
        DispatchQueue.global(qos: .userInitiated).async {
            if let stdin, let input {
                try? input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
                try? input.fileHandleForWriting.close()
            }
            let errorRead = OSAllocatedUnfairLock(initialState: Data())
            let reading = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: reading) {
                let data = err.fileHandleForReading.readDataToEndOfFile()
                errorRead.withLock { $0 = data }
            }
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            reading.wait()
            process.waitUntilExit()
            let text = { (data: Data) in String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            let stdout = text(outData)
            let stderr = text(errorRead.withLock { $0 })
            let seconds = Int(Date().timeIntervalSince(started))
            if process.terminationStatus != 0 {
                Log.write(Log.failure(command, process.terminationStatus, stderr))
            } else if seconds >= 10, !arguments.contains("recordVideo") {
                Log.write("\(command): done, in \(seconds) s")
            }
            DispatchQueue.main.async { completion(process.terminationStatus, stdout, stderr) }
        }
        return process
    }

    static func outputURL(_ fileExtension: String) -> URL {
        Prefs.folder.appendingPathComponent("simulacro-\(stamp(Date())).\(fileExtension)")
    }

    /// Local date and time for file names, always the same whatever the system format.
    static func stamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")  // 24 h even if the system uses 12
        format.dateFormat = "yyyy-MM-dd-HHmmss"
        return format.string(from: date)
    }
}
