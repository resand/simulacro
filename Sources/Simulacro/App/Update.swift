import AppKit
import CryptoKit
import Security

/// A new version of Simulacro, from the latest release on GitHub to the place this copy is in. Simulacro asks
/// whether there is one when it opens, unless Settings says not to, and when the person does; it downloads it only when
/// the person says so. It is the only thing in Simulacro that uses the internet.
///
/// Nothing is replaced until what was downloaded is the file GitHub announced, is signed by the same developer, is
/// notarized by Apple and is newer than this copy.
enum Update {
    static let latest = URL(string: "https://api.github.com/repos/resand/simulacro/releases/latest")!
    static let page = URL(string: "https://github.com/resand/simulacro/releases/latest")!
    static let files = "https://github.com/resand/simulacro/releases/download/"

    /// Simulacro as its developer signs it for others. A copy built from the source, or a fork, is not.
    static let ours = """
        anchor apple generic and identifier "dev.renes.simulacro" and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[subject.OU] = "CFDLJ2DHRX"
        """

    /// What went wrong, as the key of its text and what goes in it.
    struct Problem: Error, Equatable {
        let key: String
        var detail = ""
        var text: String { detail.isEmpty ? L(key) : String(format: L(key), detail) }
    }

    struct Release: Equatable, Sendable {
        let version: String
        let notes: String
        let file: URL
        let size: Int64
        let digest: String

        /// To draw the window without asking.
        init(version: String, notes: String, size: Int64) {
            (self.version, self.notes, self.size, file, digest) = (version, notes, size, Update.page, "")
        }

        /// The answer of GitHub, if it has all that is needed and the file is where the releases are.
        init?(_ data: Data) {
            guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let tag = answer["tag_name"] as? String, tag.hasPrefix("v"), Update.numbers(String(tag.dropFirst())) != nil
            else { return nil }
            version = String(tag.dropFirst())
            let name = "Simulacro-\(version).zip"
            guard let asset = (answer["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == name }),
                let address = asset["browser_download_url"] as? String, address == Update.files + tag + "/" + name,
                let file = URL(string: address), let size = asset["size"] as? Int64, (1...500_000_000).contains(size),
                let digest = asset["digest"] as? String, digest.hasPrefix("sha256:")
            else { return nil }
            (self.file, self.size, self.digest) = (file, size, String(digest.dropFirst(7)).lowercased())
            notes = answer["body"] as? String ?? ""
        }
    }

    /// "0.10.0" → [0, 10, 0]; nil if it is not a version.
    static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.count > 1 && parts.allSatisfy { ($0 ?? -1) >= 0 } ? parts.compactMap { $0 } : nil
    }

    static func newer(_ one: String, than other: String) -> Bool {
        guard var a = numbers(one), var b = numbers(other) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }

    /// The versions to show when Simulacro opens: those since the one that was open the last time, once. `last` is nil
    /// after 0.2.0 or earlier, which did not write it down: only the current one then.
    static func news(_ releases: [Changelog.Release], last: String?, current: String, firstTime: Bool) -> [Changelog.Release] {
        guard !firstTime, last != current else { return [] }
        return releases.filter { release in
            guard let last else { return release.id == current }
            return newer(release.id, than: last) && !newer(release.id, than: current)
        }
    }

    // MARK: Asking and downloading

    /// Nothing is kept between one time and the next, and nothing is said but the name of the app.
    private static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "Simulacro", "Accept-Language": "en"]
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }

    static func ask() async throws -> Release {
        let session = session
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: latest) else { throw Problem(key: "update.no_internet") }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 403, 429: throw Problem(key: "update.too_many")
        default: throw Problem(key: "update.bad_answer")
        }
        guard let release = Release(data) else { throw Problem(key: "update.bad_answer") }
        return release
    }

    /// The file, already checked against its digest. `progress` gets the bytes so far.
    static func download(_ release: Release, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let session = session
        defer { session.finishTasksAndInvalidate() }
        let answer: (URL, URLResponse)
        do {
            answer = try await session.download(from: release.file, delegate: Watch(progress))
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Problem(key: "update.no_internet")
        }
        guard (answer.1 as? HTTPURLResponse)?.statusCode == 200, let data = try? Data(contentsOf: answer.0, options: .mappedIfSafe),
            Int64(data.count) == release.size, digest(data) == release.digest
        else {
            try? FileManager.default.removeItem(at: answer.0)
            throw Problem(key: "update.damaged")
        }
        return answer.0
    }

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private final class Watch: NSObject, URLSessionTaskDelegate {
        let progress: @Sendable (Int64) -> Void
        // Set once, before the first byte, and only kept alive.
        nonisolated(unsafe) var watching: NSKeyValueObservation?
        init(_ progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watching = task.observe(\.countOfBytesReceived) { [progress] task, _ in progress(task.countOfBytesReceived) }
        }
    }

    // MARK: Checking and replacing

    /// Whether what is running now is the one its developer signed: only that is replaced by another of theirs.
    static var official: Bool {
        var code: SecCode?
        var rule: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(ours as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        return SecCodeCheckValidity(code, [], rule) == errSecSuccess
    }

    static func isValid(_ app: URL, rule text: String) -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(text as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }

    /// Why that app cannot take the place of this one, if so. Its `Info.plist` is read from the file: `Bundle` remembers.
    static func problem(with app: URL, release: String, current: String, system: OperatingSystemVersion, rule: String) -> Problem? {
        guard isValid(app, rule: rule) else { return Problem(key: "update.not_ours") }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        guard info["CFBundleShortVersionString"] as? String == release, newer(release, than: current) else {
            return Problem(key: "update.not_ours")
        }
        let needed = info["LSMinimumSystemVersion"] as? String ?? "0.0"
        if newer(needed, than: "\(system.majorVersion).\(system.minorVersion)") {
            return Problem(key: "update.needs_macos", detail: needed)
        }
        return nil
    }

    /// Where this copy is, wherever that may be: Applications, Downloads, any folder.
    static func place() throws -> URL {
        var place = Bundle.main.bundleURL
        if CommandLink.temporary(place.path) {
            guard let original = original(of: place) else { throw Problem(key: "update.move_first") }
            place = original
        }
        let files = FileManager.default
        guard files.fileExists(atPath: place.path) else { throw Problem(key: "update.moved") }
        guard files.isWritableFile(atPath: place.path), files.isWritableFile(atPath: place.deletingLastPathComponent().path) else {
            throw Problem(key: "update.cannot_write", detail: place.deletingLastPathComponent().path)
        }
        return place
    }

    /// The real place of an app that macOS runs from a temporary folder (see `CommandLink.temporary`). Apple's function
    /// is there but not in the headers: without it, the person is asked to move the app.
    private static func original(of place: URL) -> URL? {
        typealias Original = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let library = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
            let symbol = dlsym(library, "SecTranslocateCreateOriginalPathForURL")
        else { return nil }
        let found = unsafeBitCast(symbol, to: Original.self)(place as CFURL, nil)?.takeRetainedValue() as URL?
        return found.flatMap { CommandLink.temporary($0.path) ? nil : $0 }
    }

    /// Unzips the file beside `place` (in the same disk), checks what is inside and hands it over.
    static func unpack(_ file: URL, _ release: String, for place: URL) throws -> URL {
        let folder: URL
        do {
            folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true)
        } catch { throw Problem(key: "update.cannot_write", detail: place.deletingLastPathComponent().path) }
        let app = folder.appendingPathComponent("Simulacro.app")
        var problem: Problem?
        if FlowMap.run("/usr/bin/ditto", ["-x", "-k", file.path, folder.path]).status != 0 {
            problem = Problem(key: "update.damaged")
        } else {
            problem = self.problem(
                with: app, release: release, current: Version.short, system: ProcessInfo.processInfo.operatingSystemVersion,
                rule: ours + " and notarized")
        }
        if let problem {
            try? FileManager.default.removeItem(at: folder)
            throw problem
        }
        return app
    }

    /// Puts `app` in the place of the one there, under the name it has there, and the one there in the Trash. If it
    /// cannot, everything stays as it was.
    static func replace(_ place: URL, with app: URL) throws {
        let files = FileManager.default
        let old = place.deletingLastPathComponent().appendingPathComponent("Simulacro \(UUID().uuidString.prefix(8)) (old).app")
        do {
            // Only the metadata of the new one: that of the old one may say it was just downloaded, and macOS would go
            // on running it from a temporary folder.
            _ = try files.replaceItemAt(
                place, withItemAt: app, backupItemName: old.lastPathComponent, options: [.usingNewMetadataOnly, .withoutDeletingBackupItem])
        } catch {
            if !files.fileExists(atPath: place.path) { try? files.moveItem(at: old, to: place) }
            throw Problem(key: "update.cannot_write", detail: place.deletingLastPathComponent().path)
        }
        // A disk without a Trash: it can be downloaded again.
        if (try? files.trashItem(at: old, resultingItemURL: nil)) == nil { try? files.removeItem(at: old) }
        try? files.removeItem(at: app.deletingLastPathComponent())
    }
}

/// How far an update has got, for the window and the menu.
@Observable @MainActor
final class Updater {
    enum Step: Equatable {
        case checking, current, available
        case downloading(Int64)
        case verifying, installing
        case failed(Update.Problem)
    }
    var step = Step.checking {
        didSet {
            switch step {
            case .failed(let problem): Log.write("Update: \(Log.text(problem.key))")
            case .installing: Log.write("Update: replacing \(Version.short) with \(release?.version ?? "?")")
            default: break
            }
        }
    }
    var release: Update.Release?
    /// A newer version that was found and is not installed: what the marks in the menu bar and the panel say.
    var pending: Update.Release?
    /// Built from the source, or by somebody else: it is told about the new version and not replaced.
    var official = true
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Something is under way: asking for it again only shows the window.
    var busy: Bool {
        switch step {
        case .downloading, .verifying, .installing: true
        default: false
        }
    }

    /// Asks without a word, when Simulacro opens: the newer version if there is one. Without internet, or with nothing
    /// new, there is nothing to say. A check the person asked for meanwhile goes first.
    func look(than current: String = Version.short, _ ask: () async throws -> Update.Release = Update.ask) async -> Update.Release? {
        guard task == nil, let found = try? await ask(), Update.newer(found.version, than: current) else { return nil }
        let official = await blocking { Update.official }
        guard task == nil else { return nil }
        self.official = official
        pending = found
        offer()
        return found
    }

    /// Back to the version that was found, without asking again.
    func offer() {
        guard !busy, let pending else { return }
        release = pending
        step = .available
    }

    func check() {
        guard !busy else { return }
        task?.cancel()
        step = .checking
        release = nil
        task = Task {
            do {
                let found = try await Update.ask()
                let official = await blocking { Update.official }
                guard !Task.isCancelled else { return }
                self.official = official
                release = found
                let newer = Update.newer(found.version, than: Version.short)
                pending = newer ? found : nil
                step = newer ? .available : .current
            } catch {
                if !Task.isCancelled { step = .failed(error as? Update.Problem ?? Update.Problem(key: "update.bad_answer")) }
            }
        }
    }

    /// Downloads, checks, replaces and opens again, all from one press. `mayQuit` asks about what is half done: before
    /// starting, and again at the end, when something may have been started meanwhile.
    func install(mayQuit: @escaping @MainActor () -> Bool, reopen: @escaping @MainActor (URL) -> Void) {
        guard !busy, official, let release else { return }
        let place: URL
        do { place = try Update.place() } catch {
            step = .failed(error as? Update.Problem ?? Update.Problem(key: "update.moved"))
            return
        }
        guard mayQuit() else { return }
        step = .downloading(0)
        task = Task {
            do {
                let file = try await Update.download(release) { bytes in
                    Task { @MainActor in if case .downloading = self.step { self.step = .downloading(bytes) } }
                }
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                step = .verifying
                let app = try await blocking { Result { try Update.unpack(file, release.version, for: place) } }.get()
                guard !Task.isCancelled, mayQuit() else {
                    try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
                    if case .failed = step {} else { step = .available }  // it may have said why not
                    return
                }
                step = .installing
                try await blocking { Result { try Update.replace(place, with: app) } }.get()
                reopen(place)
            } catch let problem as Update.Problem {
                step = .failed(problem)
            } catch {
                step = .available  // cancelled
            }
        }
    }

    func cancel() { task?.cancel() }
}
