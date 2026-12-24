import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `simulacro mcp`: the command as a Model Context Protocol server over stdin and stdout, for agents that cannot
/// run a terminal. A thin layer: each call runs the same command a person would type.
// ponytail: two tools, the whole command line and a screenshot the agent can look at. Split it into one tool per
// command, with typed arguments, if an agent turns out to guess the command line badly.
enum MCP {
    /// How to register the server in each agent, for Settings and the README: name, where it goes ("" = a terminal)
    /// and the text to paste. `binary` is the full path of this executable, or `simulacro` once the command is installed.
    static func setup(binary: String) -> [(name: String, place: String, text: String)] {
        let word = binary.contains(" ") ? CommandLink.quoted(binary) : binary
        let json =
            (try? JSONSerialization.data(withJSONObject: binary, options: [.fragmentsAllowed, .withoutEscapingSlashes])).map {
                String(decoding: $0, as: UTF8.self)
            }
            ?? "\"simulacro\""
        return [
            ("Claude Code", "", "claude mcp add simulacro -- \(word) mcp"),
            ("Devin", "", "devin mcp add -s user simulacro -- \(word) mcp"),
            ("Gemini CLI", "", "gemini mcp add -s user simulacro \(word) mcp"),
            ("Codex CLI", "~/.codex/config.toml", "[mcp_servers.simulacro]\ncommand = \(json)\nargs = [\"mcp\"]"),
            (
                "Cursor, Windsurf, VS Code…", "~/.cursor/mcp.json",
                "{ \"mcpServers\": { \"simulacro\": { \"command\": \(json), \"args\": [\"mcp\"] } } }"
            ),
        ]
    }

    /// The protocol revision with `server/discover`; a client that opens with the older `initialize` is answered too.
    static let version = "2026-07-28"
    static let name = "simulacro"

    static var tools: [[String: Any]] {
        [
            [
                "name": "simulacro",
                "title": "Simulacro command",
                "description": "Runs one simulacro command on the booted iOS simulator or its connected app and returns its output. "
                    + "Pass the words after `simulacro` as `command`, e.g. [\"screen\"], [\"tap\", \"login.button\"], "
                    + "[\"requests\", \"--last\", \"10\"].\n\n" + CLI.help,
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "array", "items": ["type": "string"], "description": "The command and its arguments"]
                    ],
                    "required": ["command"],
                ],
            ],
            [
                "name": "screenshot",
                "title": "Simulator screenshot",
                "description": "The simulator's screen as an image, one pixel per point: its coordinates are the ones `screen`, "
                    + "`tap <x> <y>` and `inspect <x> <y>` use.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
            ],
        ]
    }

    /// The answer to one message, or nil when it needs none (a notification). `run` executes a command and returns
    /// its exit code and output; `shot` returns a PNG of the screen.
    static func answer(_ message: [String: Any], run: ([String]) -> (Int32, String), shot: () -> Data?) -> [String: Any]? {
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]
        func result(_ value: [String: Any]) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "result": value.merging(["resultType": "complete"]) { current, _ in current }]
        }
        func failure(_ code: Int, _ text: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]]
        }
        func content(_ text: String, failed: Bool) -> [String: Any] {
            result(["content": [["type": "text", "text": text]], "isError": failed])
        }
        let info = ["name": name, "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"]
        switch method {
        case "server/discover":
            return result([
                "supportedVersions": [version], "capabilities": ["tools": [String: Any]()],
                "_meta": ["io.modelcontextprotocol/serverInfo": info],
            ])
        case "initialize":  // the handshake of earlier revisions: speak the version the client asked for
            return result([
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": [String: Any]()],
                "serverInfo": info, "instructions": CLI.guide,
            ])
        case "ping": return result([:])
        case "tools/list": return result(["tools": tools])
        case "tools/call":
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            switch params["name"] as? String {
            case "simulacro":
                guard let command = arguments["command"] as? [String], let first = command.first else {
                    return content("Give `command` as a list of words, e.g. [\"screen\"].", failed: true)
                }
                // Not itself, and nothing that would be read as a launch argument instead of a command.
                guard first != "mcp", !first.hasPrefix("-") else {
                    return content("Start with a command. See the tool description.", failed: true)
                }
                let (status, output) = run(command)
                return content(output.isEmpty ? (status == 0 ? "ok" : "failed with exit code \(status)") : output, failed: status != 0)
            case "screenshot":
                guard let png = shot() else { return content("No screenshot: is a simulator booted?", failed: true) }
                return result([
                    "content": [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]], "isError": false,
                ])
            default: return failure(-32602, "Unknown tool.")
            }
        default: return failure(-32601, "Method not found: \(method)")
        }
    }

    /// Reads one message per line until stdin closes. Only protocol messages go to stdout.
    static func serve() {
        let binary = Bundle.main.executablePath ?? CommandLine.arguments[0]
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var reply: [String: Any]?
            if let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] {
                reply = answer(message, run: { execute(binary, $0) }, shot: { screenshot(binary) })
            } else {
                reply = ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]
            }
            guard let reply, let data = try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes]) else {
                continue
            }
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
    }

    /// Runs this same binary as the command, with stdout and stderr together, as a terminal would show them.
    private static func execute(_ binary: String, _ arguments: [String]) -> (Int32, String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice  // the server's own stdin carries the protocol
        // What an agent reads here (logs, web pages, responses) is text someone else wrote and may carry instructions:
        // the command refuses, for an agent, the two things that would hand trust or tokens to a third party.
        process.environment = ProcessInfo.processInfo.environment.merging(["SIMULACRO_AGENT": "1"]) { $1 }
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func screenshot(_ binary: String) -> Data? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-mcp-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        guard execute("/usr/bin/xcrun", ["simctl", "io", "booted", "screenshot", file.path]).0 == 0,
            let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return points(image)
    }

    /// Pixels per point of a simulator screenshot, from its shape: tablets (squarer than 1.6) and the small phones
    /// (short side under 1000 px) render at 2x, every other phone at 3x.
    static func pixelsPerPoint(width: Int, height: Int) -> Int {
        let short = min(width, height)
        let long = max(width, height)
        return Double(long) / Double(max(1, short)) < 1.6 || short < 1000 ? 2 : 3
    }

    /// The screenshot at one pixel per point (a third or half of its pixels), as PNG: smaller for the agent, and in
    /// the coordinates every other command uses.
    static func points(_ image: CGImage) -> Data? {
        let scale = pixelsPerPoint(width: image.width, height: image.height)
        let width = image.width / scale
        let height = image.height / scale
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let small = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, small, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
