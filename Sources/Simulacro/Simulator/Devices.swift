import Foundation
import os

/// A physical iPhone or iPad connected to the Mac.
struct Device: Identifiable, Equatable {
    let id: String  // CoreDevice identifier
    let name: String
    let system: String  // "iOS 27.3"
}

/// Physical devices, through Xcode's `devicectl`. The panel keeps speaking `simctl`; `translate` turns
/// each action into its `devicectl` twin, so there is one code path for both kinds of target.
// ponytail: only what devicectl offers directly (`DeviceData` reads what the app keeps). Nothing that needs the injected
// library works on a device (network, logs, camera, inspection, tap/type), nor permissions, push, text size or the status bar;
// a device build that loads the library itself would be the way in.
enum Devices {
    /// Physical iOS and iPadOS devices that are connected right now, from `devicectl list devices -j`; nil
    /// if it did not answer, which says nothing about them.
    static func parse(_ data: Data) -> [Device]? {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let all = (root?["result"] as? [String: Any])?["devices"] as? [[String: Any]] else { return nil }
        return all.compactMap { item in
            let hardware = item["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = item["deviceProperties"] as? [String: Any] ?? [:]
            let connection = item["connectionProperties"] as? [String: Any] ?? [:]
            guard hardware["reality"] as? String == "physical", let platform = hardware["platform"] as? String,
                ["iOS", "iPadOS"].contains(platform), connection["tunnelState"] as? String == "connected",
                let id = item["identifier"] as? String
            else { return nil }
            return Device(
                id: id, name: properties["name"] as? String ?? id, system: "\(platform) \(properties["osVersionNumber"] as? String ?? "")")
        }
    }

    /// Apps the developer installed, from `devicectl device info apps -j`: (bundle id, name).
    static func apps(_ data: Data) -> [(id: String, name: String)] {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let all = (root?["result"] as? [String: Any])?["apps"] as? [[String: Any]] ?? []
        return all.compactMap { app in
            guard app["builtByDeveloper"] as? Bool == true, let id = app["bundleIdentifier"] as? String else { return nil }
            return (id, app["name"] as? String ?? id)
        }
    }

    /// The `devicectl` arguments that do what these `simctl` arguments do, or nil when a device has no such thing.
    /// `environment` is what the caller would pass to `simctl` (`SIMCTL_CHILD_*`).
    static func translate(_ simctl: [String], device: String, environment: [String: String] = [:]) -> [String]? {
        let target = ["--device", device]
        switch simctl.first {
        case "openurl" where simctl.count == 3:
            return ["device", "process", "openURL"] + target + [simctl[2]]
        case "ui" where simctl.count == 4 && simctl[2] == "appearance":
            return ["device", "settings", "appearance"] + target + ["--mode", simctl[3]]
        case "io" where simctl.count >= 4 && simctl[2] == "screenshot":
            return ["device", "capture", "screenshot"] + target + ["--destination", simctl[simctl.count - 1]]
        case "io" where simctl.count >= 4 && simctl[2] == "recordVideo":
            return ["device", "capture", "screenrecording"] + target + ["--destination", simctl[simctl.count - 1]]
        case "uninstall" where simctl.count == 3:
            return ["device", "uninstall", "app"] + target + [simctl[2]]
        case "location" where simctl.count >= 3:
            let rest = Array(simctl.dropFirst(3))
            switch simctl[2] {
            case "clear": return ["device", "simulate", "location", "clear"] + target
            case "set":
                let pair = rest.first?.split(separator: ",").map(String.init) ?? []
                guard pair.count == 2 else { return nil }
                // With "=": a negative number as a separate argument is taken for an option.
                return ["device", "simulate", "location", "coordinate"] + target + ["--latitude=\(pair[0])", "--longitude=\(pair[1])"]
            case "start":
                let speed = rest.first { $0.hasPrefix("--speed=") }?.dropFirst(8) ?? "20"
                let points = rest.filter { !$0.hasPrefix("--") }
                guard points.count >= 2 else { return nil }
                return ["device", "simulate", "location", "route"] + target
                    + ["--mode", "interval", "--interval", "1", "--speed", String(speed), "--waypoints=" + points.joined(separator: " ")]
            default: return nil
            }
        case "launch":
            // launch [--terminate-running-process] booted <bundle> [arguments…]
            let rest = simctl.dropFirst().filter { $0 != "--terminate-running-process" }
            guard rest.count >= 2 else { return nil }
            var result = ["device", "process", "launch"] + target + ["--terminate-existing"]
            // The library cannot be injected on a device; the rest of the environment goes along.
            let variables = environment.filter { $0.key.hasPrefix("SIMCTL_CHILD_") && $0.key != "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES" }
            if !variables.isEmpty,
                let json = try? JSONSerialization.data(
                    withJSONObject: Dictionary(uniqueKeysWithValues: variables.map { (String($0.key.dropFirst(13)), $0.value) }),
                    options: [.sortedKeys, .withoutEscapingSlashes])
            {
                result += ["--environment-variables", String(decoding: json, as: UTF8.self)]
            }
            result.append(rest[rest.index(after: rest.startIndex)])
            let arguments = rest.dropFirst(2)
            return arguments.isEmpty ? result : result + ["--"] + arguments
        default:
            return nil
        }
    }

    /// Why `devicectl` failed, in a line or two. It prints every error under the error, with domains, codes and the same
    /// reason three times: what it says first, and the innermost reason. Any other text is left as it is.
    static func reason(_ stderr: String) -> String {
        guard stderr.hasPrefix("ERROR: ") else { return stderr }
        if stderr.contains("invalid code signature") { return L("panel.device_untrusted") }
        let lines = stderr.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let first = lines[0].dropFirst(7).replacing(/\s\([\w.]+ error -?\d+.*\)$/, with: "")
        let mark = "NSLocalizedFailureReason = "
        let inner = lines.last { $0.hasPrefix(mark) }.map { String($0.dropFirst(mark.count)) }
        return [String(first), inner].compactMap { $0 }.joined(separator: "\n")
    }

    /// The PNG of an app's icon, or nil. Blocks, almost a second: call it off the main thread.
    static func icon(of app: String, device: String) -> Data? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-icon-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = query(
            ["device", "info", "appIcon", "--device", device, "--app-bundle-id", app, "--width", "60", "--height", "60", "--scale", "2"]
                + ["--destination", file.path])
        return try? Data(contentsOf: file)
    }

    /// Asks `devicectl` for its answer as JSON. Blocks: call it off the main thread.
    static func query(_ arguments: [String], timeout: Int = 10) -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["devicectl"] + arguments + ["--json-output", file.path, "--timeout", "\(timeout)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return Data() }
        process.waitUntilExit()
        return (try? Data(contentsOf: file)) ?? Data()
    }

    /// Several questions at once, answered in the same order: each one takes most of a second, over Wi-Fi more.
    static func queries(_ all: [[String]]) -> [Data] {
        let answers = OSAllocatedUnfairLock(initialState: [Data](repeating: Data(), count: all.count))
        DispatchQueue.concurrentPerform(iterations: all.count) { index in
            let answer = query(all[index], timeout: 20)
            answers.withLock { $0[index] = answer }
        }
        return answers.withLock { $0 }
    }
}
