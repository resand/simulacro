import Foundation

/// The guide that teaches a coding agent to use the `simulacro` command (`skills/simulacro/SKILL.md`, inside the app),
/// linked from the folders where agents look for one. A link, so it is always the guide of the app it came with.
enum AgentGuide {
    /// Two folders reach them all, by each agent's own documentation: a row per agent would install the same thing twice.
    static let places: [(folder: String, readers: String)] = [
        ("~/.claude/skills", "Claude Code"),
        ("~/.agents/skills", "Codex, Cursor, Devin, Gemini CLI"),
    ]

    enum State: String {
        case missing, installed
        /// A link to the guide of another copy of Simulacro, or of one that is gone.
        case other
        /// A real folder or file with that name: not ours to replace.
        case taken
    }

    struct Taken: Error {}

    static var source: URL? { Bundle.main.url(forResource: "simulacro", withExtension: nil, subdirectory: "skills") }

    static func link(in folder: String) -> URL {
        URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).appendingPathComponent("simulacro")
    }

    static func state(in folder: String, source: URL?) -> State {
        let path = link(in: folder).path
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
            return target == source?.path ? .installed : .other
        }
        return FileManager.default.fileExists(atPath: path) ? .taken : .missing
    }

    static func install(in folder: String, source: URL) throws {
        try remove(from: folder, source: source)
        let link = link(in: folder)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: source.path)
    }

    /// Takes away the link, never what it points to nor anything that is not a link.
    static func remove(from folder: String, source: URL?) throws {
        switch state(in: folder, source: source) {
        case .missing: return
        case .taken: throw Taken()
        case .installed, .other: try FileManager.default.removeItem(at: link(in: folder))
        }
    }
}
