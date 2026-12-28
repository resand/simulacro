import AppKit

/// What to do with a file or link handed to the simulator: dropped on the panel, or given to `simulacro add`.
/// Device Hub takes drops again since Xcode 27.3, but sends to Files all that is not an app or a link; here a photo goes to
/// Photos, a certificate is trusted and a push is sent. Each is one `simctl` call, except a document (`place`).
enum Drop {
    enum Kind: Equatable { case certificate, media, app, push, link, document }

    struct Step: Equatable {
        let kind: Kind
        /// `simctl` arguments. For a document, only its path: `simctl` has no word for "put this in Files".
        let arguments: [String]
    }

    enum Problem: Error, Equatable {
        /// A push file that is not JSON with an `aps` entry.
        case badPush
        /// A push file that names no app, and none is chosen.
        case noApp
        /// The simulator has no Files app to put a document in.
        case noFiles

        /// Fixed English, for the command.
        var text: String {
            switch self {
            case .badPush: return "That push file is not JSON with an \"aps\" entry."
            case .noApp: return "The push file names no app (\"Simulator Target Bundle\") and none was given."
            case .noFiles: return "Cannot find the Files app to put the document in. Is a simulator booted?"
            }
        }
    }

    static let certificates: Set = ["cer", "crt", "der", "pem"]
    static let media: Set = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "mov", "mp4", "m4v", "vcf"]

    /// `item` is a path or a link. `app` is the chosen app, used by a push file that names none.
    /// `read` is how a push file is read, so this can be checked without a disk.
    static func step(
        _ item: String, app: String, read: (String) -> Data? = { FileManager.default.contents(atPath: $0) }
    ) -> Result<Step, Problem> {
        if !item.hasPrefix("/"), let scheme = URL(string: item)?.scheme, !scheme.isEmpty, scheme != "file" {
            return .success(Step(kind: .link, arguments: ["openurl", "booted", item]))
        }
        let kind = (item as NSString).pathExtension.lowercased()
        if certificates.contains(kind) {
            return .success(Step(kind: .certificate, arguments: ["keychain", "booted", "add-root-cert", item]))
        }
        if media.contains(kind) { return .success(Step(kind: .media, arguments: ["addmedia", "booted", item])) }
        if kind == "app" { return .success(Step(kind: .app, arguments: ["install", "booted", item])) }
        if kind == "apns" || kind == "json" {
            guard let payload = read(item).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any], payload["aps"] != nil
            else { return kind == "apns" ? .failure(.badPush) : .success(Step(kind: .document, arguments: [item])) }
            let bundle = payload["Simulator Target Bundle"] as? String ?? app
            guard !bundle.isEmpty else { return .failure(.noApp) }
            return .success(Step(kind: .push, arguments: ["push", "booted", bundle, item]))
        }
        return .success(Step(kind: .document, arguments: [item]))
    }

    /// `simctl` arguments that print the folders the Files app shares, for `place`.
    static let filesGroups = ["get_app_container", "booted", "com.apple.DocumentsApp", "groups"]

    /// Copies a document (or a folder) to "On My iPhone", where Files and every document picker see it. `groups` is what
    /// `filesGroups` prints: an id, a tab and a path per line. Nothing there is overwritten: a taken name gets a number.
    @discardableResult
    static func place(_ path: String, groups: String) throws -> URL {
        let files = FileManager.default
        let paths = groups.split(separator: "\n").map { $0.split(separator: "\t", maxSplits: 1).map(String.init) }
        guard let group = paths.first(where: { $0.count == 2 && $0[0] == "group.com.apple.FileProvider.LocalStorage" }) else {
            throw Problem.noFiles
        }
        // Made by Files the first time it opens; it takes one that is already there.
        let folder = URL(fileURLWithPath: group[1]).appendingPathComponent("File Provider Storage")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (path as NSString).lastPathComponent as NSString
        var target = folder.appendingPathComponent(name as String)
        var number = 2
        while files.fileExists(atPath: target.path) {
            let tail = name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)"
            target = folder.appendingPathComponent("\(name.deletingPathExtension) \(number)\(tail)")
            number += 1
        }
        try files.copyItem(atPath: path, toPath: target.path)
        return target
    }

    /// The same step over a copy of its file in `folder`. What is dropped may be gone a moment later (the thumbnail of a
    /// screenshot, a picture dragged out of a browser) or be readable only by the app it was dropped on, and `simctl`
    /// does not report a photo it cannot read: it crashes. An app is installed from where it is: it is a build folder.
    // ponytail: copied on the main thread. On the same disk it is a clone and costs nothing; a long video from another
    // disk holds the panel while it copies. Move it off the main thread if that is ever seen.
    static func staged(_ step: Step, in folder: URL) throws -> Step {
        guard step.kind != .link, step.kind != .app, let path = step.arguments.last else { return step }
        let own = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = own.appendingPathComponent((path as NSString).lastPathComponent)
        try FileManager.default.copyItem(atPath: path, toPath: copy.path)
        return Step(kind: step.kind, arguments: step.arguments.dropLast() + [copy.path])
    }

    /// `simctl` died instead of answering: what it prints then is a crash dump, not a reason.
    static func crashed(_ stderr: String) -> Bool { stderr.contains("Terminating app due to uncaught exception") }
}

extension PanelModel {
    /// Hands dropped files and links to the simulator, one after another, and says what happened.
    func add(_ items: [String]) {
        // What the drop before said is not about this one: it stayed next to its error.
        error = ""
        dropNote = ""
        var steps: [Drop.Step] = []
        for item in items {
            switch Drop.step(item, app: app) {
            case .success(let step): steps.append(step)
            case .failure(let problem):
                error = problemText(problem)
                return
            }
        }
        // A root certificate makes the simulator trust whoever holds its key: asked, never done on a slip of the mouse.
        if steps.contains(where: { $0.kind == .certificate }),
            !Confirm.ask(L("panel.drop.certificate_title"), L("panel.drop.certificate_message"), button: L("panel.drop.certificate_trust"))
        {
            return
        }
        // Right now, while the drop still gives access to the files.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-drop-\(UUID().uuidString)")
        do { steps = try steps.map { try Drop.staged($0, in: folder) } } catch {
            try? FileManager.default.removeItem(at: folder)
            self.error = String(format: L("panel.drop.unreadable"), error.localizedDescription)
            return
        }
        run(steps, done: [], folder: folder)
    }

    private func run(_ steps: [Drop.Step], done: [Drop.Step], folder: URL) {
        var note = done.count == 1 ? L("panel.drop.done_one") : String(format: L("panel.drop.done"), done.count)
        if done.contains(where: { $0.kind == .document }) { note += ". " + L("panel.drop.in_files") }
        guard let step = steps.first else {
            try? FileManager.default.removeItem(at: folder)
            say(note, for: 8)
            return refresh()
        }
        let document = step.kind == .document
        Simctl.run(document ? Drop.filesGroups : step.arguments) { status, out, stderr in
            let name = (step.arguments.last.map { ($0 as NSString).lastPathComponent }) ?? ""
            var problem: String?
            if status != 0 {
                problem = Drop.crashed(stderr) ? String(format: L("panel.drop.refused"), name) : Self.problem(status, stderr)
            } else if document {
                do { try Drop.place(step.arguments[0], groups: out) } catch let refused as Drop.Problem {
                    problem = self.problemText(refused)
                } catch { problem = error.localizedDescription }
            }
            if let problem {
                try? FileManager.default.removeItem(at: folder)
                self.error = problem
                if !done.isEmpty { self.say(note, for: 8) }
                return
            }
            self.run(Array(steps.dropFirst()), done: done + [step], folder: folder)
        }
    }

    private func problemText(_ problem: Drop.Problem) -> String {
        switch problem {
        case .badPush: return L("panel.drop.bad_push")
        case .noApp: return L("panel.choose_an_app_first")
        case .noFiles: return L("panel.drop.no_files")
        }
    }
}
