import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// A request seen by the injected library (one line of the session log).
struct NetEntry: Identifiable, Decodable {
    let id = UUID()
    let app: String, method: String, url: String
    let time: Double, status: Int, ms: Int
    let requestHeaders: [String: String], requestBody: String
    let responseHeaders: [String: String], responseBody: String
    let error: String
    /// Where the failure came from ("NSURLErrorDomain", -1001); sessions logged before these existed have none.
    let errorDomain: String?, errorCode: Int?
    let source: String?  // "web": made by a page inside a web view
    let mocked: Bool?  // answered by a mocked-response rule, never sent

    private enum CodingKeys: String, CodingKey {
        case app, method, url, time, status, ms, requestHeaders, requestBody, responseHeaders, responseBody, error, source, mocked
        case errorDomain, errorCode
    }

    private var parts: URLComponents? { URLComponents(string: url) }
    var host: String { parts?.host ?? url }
    var path: String { parts.map { $0.path.isEmpty ? "/" : $0.path } ?? "" }
    var query: [(key: String, value: String)] { (parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") } }
    var failed: Bool { status == 0 || status >= 400 }
    /// "NSURLErrorDomain -1001", when the session logged it.
    var failure: String? { errorDomain.flatMap { $0.isEmpty ? nil : "\($0) \(errorCode ?? 0)" } }
    /// Method, host and path: what makes two requests "the same call", whatever their query.
    var endpoint: String { "\(method) \(host)\(path)" }
    var clock: String { Date(timeIntervalSince1970: time).formatted(date: .omitted, time: .standard) }

    /// The whole request as text, to paste into a bug report or hand to an agent: request line,
    /// status and time, then headers and bodies both ways. Plain English, never localized.
    func report(body format: (String) -> String = { $0 }) -> String {
        let headers = { (all: [String: String]) in all.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n") }
        var lines = [
            "\(method) \(url)",
            "Status: " + (status == 0 ? "no response" : "\(status)") + " · \(ms) ms · \(clock)",
        ]
        if !error.isEmpty { lines.append("Error: \(error)" + (failure.map { " (\($0))" } ?? "")) }
        for (title, text) in [
            ("Request Headers", headers(requestHeaders)), ("Request Body", format(requestBody)),
            ("Response Headers", headers(responseHeaders)), ("Response", format(responseBody)),
        ]
        where !text.isEmpty {
            lines += ["", "## \(title)", text]
        }
        return lines.joined(separator: "\n")
    }

    /// Several requests one after another, each under its number. Bodies as they travelled, like the copy of one.
    static func report(_ entries: [NetEntry], body format: (String) -> String = { $0 }) -> String {
        entries.enumerated().map { "===== \($0 + 1) of \(entries.count) =====\n" + $1.report(body: format) }.joined(separator: "\n\n")
            + "\n"
    }

    /// About what `report` takes, without writing it.
    var weight: Int {
        let headers = [requestHeaders, responseHeaders].joined().reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
        return url.utf8.count + requestBody.utf8.count + responseBody.utf8.count + headers
    }

    /// False for a body the log only holds as a size note (binary) or cut at the cap: it cannot be reused as is.
    /// "bytes binarios>" is how sessions recorded before the English conversion marked a binary body.
    static func whole(_ body: String) -> Bool {
        !(body.hasPrefix("<") && (body.hasSuffix("binary bytes>") || body.hasSuffix("bytes binarios>")) || body.contains("\n… ("))
    }

    var curl: String {
        let quote = { (text: String) in "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        var parts = ["curl -X \(method) \(quote(url))"]
        // curl computes the length itself and, with Accept-Encoding, would return the response compressed.
        parts += requestHeaders.filter { !["accept-encoding", "content-length"].contains($0.key.lowercased()) }
            .sorted { $0.key < $1.key }.map { "-H " + quote("\($0.key): \($0.value)") }
        // A binary or truncated body cannot be replayed: it is left out.
        if !requestBody.isEmpty, Self.whole(requestBody) { parts.append("--data " + quote(requestBody)) }
        return parts.joined(separator: " \\\n  ")
    }
}

/// A message: what the app prints (level "app" or "stderr") or the console of a web view.
struct ConsoleEntry: Identifiable, Decodable {
    struct Message: Decodable {
        let level: String, message: String, page: String
        let origin: String?  // os_log subsystem and category, or the library that emitted it
    }
    /// "web": console of a web view. "system": Apple frameworks talking inside the app. "app": everything else.
    var kind: String {
        if !console.page.isEmpty { return "web" }
        return console.origin?.hasPrefix("com.apple.") == true ? "system" : "app"
    }

    /// The origin filters, in the order the picker shows them: stable id, localization key of its label and
    /// the plain English name written to exported files.
    static let origins: [(id: String, key: String, name: String)] = [
        ("appweb", "monitor.app_web", "App & Web"), ("app", "monitor.app", "App"), ("web", "monitor.web", "Web"),
        ("system", "common.system", "System"), ("errors", "monitor.errors", "Errors"), ("all", "monitor.all", "All"),
    ]
    /// Localization key of the label of an origin id (also valid for a `kind`).
    static func originKey(_ id: String) -> String { origins.first { $0.id == id }?.key ?? id }
    /// Plain English name of an origin id, for exported text.
    static func originName(_ id: String) -> String { origins.first { $0.id == id }?.name ?? id }
    let id = UUID()
    let app: String, time: Double, console: Message
    private enum CodingKeys: String, CodingKey { case app, time, console }

    /// Origin filter of the log: "all", "app", "web", "system", "appweb" or "errors".
    func matches(_ origin: String) -> Bool {
        origin == "all" || origin == kind || (origin == "appweb" && kind != "system")
            || (origin == "errors" && console.level == "error")
    }

    /// One line of text to export: date, origin, level, message and where it came from.
    var exported: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let source = console.page.isEmpty ? console.origin ?? "" : console.page
        return "\(format.string(from: Date(timeIntervalSince1970: time))) [\(kind.uppercased())] [\(console.level)] \(console.message)"
            + (source.isEmpty ? "" : "  (\(source))")
    }

    /// The log of a whole session (the text of its file) as plain text, with the given filter.
    /// It comes from the file and not from what is on screen, which in long sessions only keeps the latest.
    static func export(session text: String, origin: String, filter: String) -> String {
        text.split(separator: "\n").compactMap { try? JSONDecoder().decode(ConsoleEntry.self, from: Data($0.utf8)) }
            .filter { $0.matches(origin) && (filter.isEmpty || $0.console.message.localizedCaseInsensitiveContains(filter)) }
            .map(\.exported).joined(separator: "\n")
    }
    var clock: String { Date(timeIntervalSince1970: time).formatted(date: .omitted, time: .standard) }
}

/// The screen the connected app is showing, as the library describes it: the visible controllers
/// from the outside in and the accessibility elements.
struct ScreenInfo: Decodable {
    struct Controller: Decodable, Identifiable {
        let id = UUID()
        let name: String, title: String, depth: Int, how: String
        private enum CodingKeys: String, CodingKey { case name, title, depth, how }

        /// In SwiftUI the controller is always a generic `UIHostingController<…>`: what matters is the
        /// app's own view inside it (the first one that is not SwiftUI's), when it can be known.
        var view: String? {
            guard name.contains("UIHostingController<"),
                let match = name.range(of: #"(?<![\w.])(?!SwiftUI\.|Swift\.)[A-Za-z_]\w*\.[A-Za-z_][\w.]*"#, options: .regularExpression)
            else { return nil }
            return String(name[match])
        }
    }
    struct Element: Codable, Identifiable, Equatable {
        static func == (a: Element, b: Element) -> Bool {
            a.type == b.type && a.identifier == b.identifier && a.label == b.label && a.value == b.value && a.frame == b.frame
                && a.traits == b.traits && a.accessible == b.accessible
        }
        let id = UUID()
        let type: String, identifier: String, label: String, value: String, frame: String
        /// "button,selected"… and whether VoiceOver reads it. Absent with a library older than these fields.
        let traits: String?, accessible: Bool?
        private enum CodingKeys: String, CodingKey { case type, identifier, label, value, frame, traits, accessible }
    }
    let id: String, app: String, time: Double
    let controllers: [Controller], elements: [Element]
    /// The values of `how` the library sends. Each is shown with the key `monitor.how.<value>`.
    static let hows = ["root", "stack", "tab", "child", "presented"]

    /// Another screen, not the same one with something changed (a clock, a list that scrolled): it has other
    /// controllers, or shares less than half of its names.
    func isAnother(than old: ScreenInfo) -> Bool {
        if app != old.app || controllers.map({ $0.name + "\n" + $0.title }) != old.controllers.map({ $0.name + "\n" + $0.title }) {
            return true
        }
        let (mine, theirs) = (
            Set(elements.map { $0.identifier + "\n" + $0.label }), Set(old.elements.map { $0.identifier + "\n" + $0.label })
        )
        return mine.intersection(theirs).count * 2 < max(mine.count, theirs.count)
    }

    /// Plain text to copy or for the `simulacro screen` command. Plain English, never localized.
    var text: String {
        var lines = ["App: \(app)", "Controllers (outermost first):"]
        lines += controllers.map { controller in
            String(repeating: "  ", count: controller.depth + 1) + (controller.view.map { "\($0)  [SwiftUI]" } ?? controller.name)
                + (controller.title.isEmpty ? "" : "  \"\(controller.title)\"") + "  (\(controller.how))"
        }
        lines.append("Elements (\(elements.count)): identifier | label | value | position and size | traits")
        lines += elements.map {
            "  \($0.identifier.isEmpty ? "—" : $0.identifier) | \($0.label) | \($0.value) | \($0.frame) | \($0.traits ?? "")"
        }
        return lines.joined(separator: "\n")
    }

    static let commandPath = "/tmp/simulacro-command", donePath = "/tmp/simulacro-done"
    static let slowPath = "/tmp/simulacro-slow", path = "/tmp/simulacro-screen.json"
    /// Localization key, for the interface.
    static let noAnswer = "monitor.no_connected_app_answered_it"
    /// The same message in plain English, for the command.
    static let noAnswerText =
        "No connected app answered. It must be in the foreground and connected with this version: "
        + "if you connected it before updating Simulacro, relaunch it connected."

    /// Sends a command (shake, memory, screen or inspect) to the connected app in the foreground and waits
    /// up to three seconds for its acknowledgement (an app relaunched a moment ago needs a little over two to listen). Blocks: do not call from the app's main thread.
    /// Returns the id of the command if some app obeyed.
    static func send(_ name: String, seconds: Int = 3) -> String? {
        // One sender at a time, across processes: the panel, the monitor, a `simulacro` command and an MCP call share
        // one command file and one acknowledgement, and two at once would lose one of the commands.
        let lock = open(commandPath + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer {
            if lock >= 0 {
                flock(lock, LOCK_UN)
                close(lock)
            }
        }
        let id = String(Int(Date().timeIntervalSince1970 * 1000))
        guard (try? SharedFile.write(Data("\(id) \(name)".utf8), to: commandPath)) != nil else { return nil }
        defer { unlink(commandPath) }  // it may carry a password to type: gone once obeyed, or once nobody did
        for _ in 0..<seconds * 10 {
            Thread.sleep(forTimeInterval: 0.1)
            if SharedFile.read(donePath) == Data(id.utf8) { return id }
        }
        return nil
    }

    /// Asks for the current screen. `nil` if no app answered.
    static func capture() -> ScreenInfo? {
        guard let id = send("screen"), let data = SharedFile.read(path),
            let screen = try? JSONDecoder().decode(ScreenInfo.self, from: data), screen.id == id
        else { return nil }
        return screen
    }
}

/// One run of a connected app: a log file with its header.
struct Session: Identifiable, Hashable {
    let url: URL
    let app: String, name: String
    let kind: AppKind
    let pid: pid_t
    let start: Date
    /// The physical device it ran on, and its name; empty for the simulator. Of such a run there are only logs.
    let device: String, place: String
    var end: Date  // last event logged
    var running: Bool

    var id: URL { url }

    init?(url: URL) {
        struct Header: Decodable {
            struct Info: Decodable {
                let app: String, name: String, kind: String?, pid: Int32, start: Double, device: String?, place: String?
            }
            let session: Info
        }
        // The header is the first line of the file.
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let head = file.readData(ofLength: 4096)
        guard let line = head.split(separator: UInt8(ascii: "\n")).first,
            let info = try? JSONDecoder().decode(Header.self, from: Data(line)).session
        else { return nil }
        self.url = url
        app = info.app
        name = info.name
        kind = info.kind.flatMap(AppKind.init) ?? .native  // an older library does not say it
        pid = info.pid
        device = info.device ?? ""
        place = info.place ?? ""
        start = Date(timeIntervalSince1970: info.start)
        end = Self.modified(url) ?? start
        running = Self.alive(pid: pid, since: start)
    }

    /// Is the process that opened the session still alive? Simulator processes are Mac processes.
    /// The pid alone is not enough: the system reuses them, and an old session would show as running (and the
    /// app as connected) because of another process. The session's own had to start before writing its header.
    static func alive(pid: pid_t, since start: Date) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return false }
        if info.kp_proc.p_stat == SZOMB { return false }
        let began = Date(timeIntervalSince1970: Double(info.kp_proc.p_starttime.tv_sec))
        return began <= start.addingTimeInterval(2)  // slack for the rounding to seconds
    }

    private static func modified(_ url: URL) -> Date? {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return try? fresh.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    func refreshed() -> Session {
        var copy = self
        copy.end = Self.modified(url) ?? end
        copy.running = running && Self.alive(pid: pid, since: start)
        return copy
    }

    /// Everything the file holds, each line as what it is, events in the order things happened (a screen is written
    /// a moment after it appeared). Reads the whole file: not for the main thread with a long session.
    func read() -> (requests: [NetEntry], console: [ConsoleEntry], events: [EventEntry]) {
        var requests: [NetEntry] = []
        var console: [ConsoleEntry] = []
        var events: [EventEntry] = []
        let decoder = JSONDecoder()
        for line in ((try? Data(contentsOf: url)) ?? Data()).split(separator: UInt8(ascii: "\n")) {
            if let entry = try? decoder.decode(NetEntry.self, from: Data(line)) {
                requests.append(entry)
            } else if let entry = try? decoder.decode(ConsoleEntry.self, from: Data(line)) {
                console.append(entry)
            } else if let entry = try? decoder.decode(EventEntry.self, from: Data(line)) {
                events.append(entry)
            }
        }
        events.sort { $0.time < $1.time }
        return (requests, console, events)
    }

    /// "Shop Dev · today 7:24–7:31" or "… · running".
    var title: String {
        let day = Calendar.current.isDateInToday(start) ? L("monitor.today") : start.formatted(.dateTime.day().month(.abbreviated))
        let from = start.formatted(date: .omitted, time: .shortened)
        return "\(name) · \(place.isEmpty ? "" : place + " · ")\(day) \(from)–"
            + (running ? L("monitor.running") : end.formatted(date: .omitted, time: .shortened))
    }
}

struct SimApp: Identifiable {
    let id: String  // bundle id
    let name: String
    var icon: NSImage
    var kind = AppKind.native
    var groups: [String] = []  // app groups it belongs to: each has its own user defaults

    static let placeholder = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    @MainActor private static var cache: [URL: NSImage] = [:]
    /// Of the apps of a physical device, by bundle id.
    @MainActor static var deviceIcons: [String: NSImage] = [:]

    /// Small copy: menus draw the image at its natural size.
    var menuIcon: NSImage {
        let small = icon.copy() as? NSImage ?? icon
        small.size = NSSize(width: 18, height: 18)
        return small
    }

    /// The largest icon the app ships loose in its bundle (named by `CFBundleIcons`).
    // ponytail: an app whose icon is only inside Assets.car gets the generic one.
    @MainActor static func icon(bundle: URL) -> NSImage {
        if let cached = cache[bundle] { return cached }
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist"))
        let primary = (info?["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = primary?["CFBundleIconFiles"] as? [String] ?? []
        let files = (try? FileManager.default.contentsOfDirectory(at: bundle, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let size = { (file: URL) in (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        let best = files.filter { file in file.pathExtension == "png" && names.contains { file.lastPathComponent.hasPrefix($0) } }
            .max { size($0) < size($1) }
        let image = best.flatMap { NSImage(contentsOf: $0) } ?? placeholder
        cache[bundle] = image
        return image
    }
}

/// A named link, location, push or text, to fire with one click from the panel.
struct SavedAction: Codable, Identifiable {
    var id = UUID()
    var kind = "link"  // "link", "location", "push" or "text"
    var name = ""
    var value = ""
    /// Only for a text. Its value is in the keychain (`Secret`), and here `hidden`, or nothing until it is typed.
    var secret = false
    var app = ""  // only for a text: the one app it is offered in; empty = any

    static let hidden = "••••••"

    var symbol: String {
        ["link": "link", "push": "bell.badge", "text": secret ? "key" : "character.cursor.ibeam"][kind] ?? "mappin.and.ellipse"
    }
    var title: String { name.isEmpty ? value : name }

    /// Whether the panel offers it. A text is for the simulator, and may be for one app only.
    func offered(to chosen: String, physical: Bool) -> Bool {
        !value.isEmpty && (kind != "text" || !physical && (app.isEmpty || app == chosen))
    }

    init(kind: String = "link", value: String = "", secret: Bool = false) {
        self.kind = kind
        self.value = value
        self.secret = secret
    }

    /// Actions saved before the ids became English stored the kind in Spanish.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        kind = Self.currentKind(try values.decode(String.self, forKey: .kind))
        name = try values.decode(String.self, forKey: .name)
        value = try values.decode(String.self, forKey: .value)
        secret = try values.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        app = try values.decodeIfPresent(String.self, forKey: .app) ?? ""
    }

    static func currentKind(_ stored: String) -> String {
        ["enlace": "link", "ubicaci\u{F3}n": "location"][stored] ?? stored
    }
}

/// A custom network condition, besides the built-in ones.
struct NetProfile: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var latency = 200  // ms
    var kbps = 0  // 0 = unlimited
    var failures = 0  // %
}
