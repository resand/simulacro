import AppKit
import ImageIO

/// The screens a flow goes through: a screenshot taken before each step and one where it ended, kept in a folder
/// next to the flow (`Demo.flow` → `Demo.shots/`). Made by running the flow with `--map`, roughly while recording,
/// and travels with the flow in an exported package.
struct FlowMap: Codable, Equatable {
    struct Shot: Codable, Equatable {
        /// The step's line as written (never filled: a placeholder stays a placeholder); empty for the final screen.
        var text: String
        var image: String
        /// Where the step tapped, in points: the image is one pixel per point.
        var x: Double?, y: Double?
        /// Where the person left this screen on the board, at 100 % zoom; nil = its place in the row.
        var px: Double?, py: Double?
    }

    /// A loose note left anywhere on the board (not tied to a step: those are comments in the flow's text).
    struct Sticky: Codable, Equatable, Identifiable {
        var id: String
        var text: String
        /// Its place on the board, at 100 % zoom.
        var x: Double, y: Double
    }

    var shots: [Shot] = []
    /// Optional so a map written before there were notes still reads.
    var stickies: [Sticky]?

    /// Notes that came from someone else's package: a bounded number, bounded text, a place on the board, ids of ours.
    static func sane(_ stickies: [Sticky]?) -> [Sticky]? {
        guard let stickies, !stickies.isEmpty else { return nil }
        return stickies.prefix(100).enumerated().map { index, note in
            func place(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 20000) : 0 }
            return Sticky(id: "n\(index)", text: String(note.text.prefix(2000)), x: place(note.x), y: place(note.y))
        }
    }

    static let manifest = "map.json"

    static func folder(for flow: URL) -> URL { flow.deletingPathExtension().appendingPathExtension("shots") }

    static func load(for flow: URL) -> FlowMap? {
        guard
            var map = (try? Data(contentsOf: folder(for: flow).appendingPathComponent(manifest))).flatMap({
                try? JSONDecoder().decode(FlowMap.self, from: $0)
            })
        else { return nil }
        // A flow that came in a repository brings its own map: an image named "../../x" would have any file of this Mac
        // shown on the board and put in the package when exporting.
        map.shots.removeAll { $0.image != ($0.image as NSString).lastPathComponent || $0.image.hasPrefix(".") || $0.image.isEmpty }
        return map
    }

    /// An empty folder for a new set of screenshots; whatever an earlier run left is gone.
    static func reset(for flow: URL) -> URL? {
        let folder = folder(for: flow)
        try? FileManager.default.removeItem(at: folder)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        return folder
    }

    /// Where a run takes its screenshots: aside, so the map on show stays as it is until the run is over.
    static func staging(for flow: URL) -> URL? {
        let folder = folder(for: flow).appendingPathExtension("new")
        try? FileManager.default.removeItem(at: folder)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return nil }
        return folder
    }

    /// A run that got to the end replaces the map. One that stopped on the way does not: the map of the last
    /// whole run says more than half of a new one. Unless there was none, and then half is better than nothing.
    static func settle(_ staged: URL, for flow: URL, finished: Bool) {
        let folder = folder(for: flow)
        let manager = FileManager.default
        if finished || !manager.fileExists(atPath: folder.appendingPathComponent(manifest).path) {
            try? manager.removeItem(at: folder)
            try? manager.moveItem(at: staged, to: folder)
        } else {
            try? manager.removeItem(at: staged)
        }
    }

    func save(in folder: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        let file = folder.appendingPathComponent(Self.manifest)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The simulator's screen at one pixel per point, written to `file`. False when there is no booted simulator.
    @discardableResult
    static func capture(to file: URL) -> Bool {
        let full = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-map-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: full) }
        guard run("/usr/bin/xcrun", ["simctl", "io", "booted", "screenshot", full.path]).status == 0,
            let source = CGImageSourceCreateWithURL(full as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let data = MCP.points(image), (try? data.write(to: file, options: .atomic)) != nil
        else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return true
    }

    /// The center of an element's frame as `screen` writes it ("24,80 40×40").
    static func center(_ frame: String) -> (x: Double, y: Double)? {
        let numbers = frame.split(whereSeparator: { !"0123456789.-".contains($0) }).compactMap { Double($0) }
        return numbers.count == 4 ? (numbers[0] + numbers[2] / 2, numbers[1] + numbers[3] / 2) : nil
    }

    struct Card: Equatable {
        /// Line of the flow; nil for the final screen.
        var line: Int?
        var shot: Shot
    }

    /// Which screenshot belongs to which step of the flow as it is written now. The flow is edited as text, so a
    /// line number is no key: each step takes the next screenshot taken for that same text, in order. Steps
    /// without one (added or changed since the last run) are simply not in the result.
    static func cards(_ steps: [Flow.Step], _ shots: [Shot]) -> [Card] {
        var cards: [Card] = []
        var next = 0
        for step in steps {
            guard let found = shots[next...].firstIndex(where: { $0.text == step.text }) else { continue }
            cards.append(Card(line: step.line, shot: shots[found]))
            next = found + 1
        }
        // The final screen only stands for the flow's end if the last step is still the one it followed.
        if let last = shots.last, last.text.isEmpty, cards.last?.line == steps.last?.line, !cards.isEmpty {
            cards.append(Card(line: nil, shot: last))
        }
        return cards
    }

    /// Which stop of the board the step now running belongs to: `step` counts the steps started (1 = the first),
    /// `lines` is each stop's line (nil for the end). A step with no stop of its own (a swipe counted in the stop
    /// before it, or one added since the last run) points at the last stop before it.
    static func runningStop(step: Int, steps: [Flow.Step], lines: [Int?]) -> Int? {
        guard step >= 1, !steps.isEmpty else { return nil }
        let line = steps[min(step, steps.count) - 1].line
        return lines.indices.last { index in lines[index].map { $0 <= line } ?? false }
    }

    /// The cards worth a place on the board: what matters there is from which screen to which, not every scroll
    /// on the way. A run of swipes is one card, the screen as the run found it, with how many there were; the
    /// screen it ended on is the next card's own screenshot.
    static func condensed(_ cards: [Card]) -> [(card: Card, swipes: Int, images: [String])] {
        var stops: [(card: Card, swipes: Int, images: [String])] = []
        for card in cards {
            let swipe = card.line != nil && card.shot.text.hasPrefix("swipe")
            if swipe, let last = stops.last, last.swipes > 0 {
                stops[stops.count - 1].swipes += 1
                stops[stops.count - 1].images.append(card.shot.image)
            } else {
                stops.append((card, swipe ? 1 : 0, [card.shot.image]))
            }
        }
        return stops
    }

    /// A new run takes new screenshots; the places the person gave the old ones on the board go to the steps with the
    /// same text, in order (the same rule that ties screenshots to steps).
    static func placed(_ fresh: [Shot], like old: [Shot]) -> [Shot] {
        var next = 0
        return fresh.map { shot in
            guard let found = old[next...].firstIndex(where: { $0.text == shot.text }) else { return shot }
            next = found + 1
            var shot = shot
            (shot.px, shot.py) = (old[found].px, old[found].py)
            return shot
        }
    }

    /// The line from where a step touched to the screen it led to: it arrives at the side of that screen that faces
    /// the start, and leaves and arrives square to it, wherever the two have been dragged.
    static func link(from: CGPoint, to rect: CGRect) -> (end: CGPoint, control1: CGPoint, control2: CGPoint) {
        if from.x < rect.minX || from.x > rect.maxX {
            let right = from.x < rect.minX
            let end = CGPoint(x: right ? rect.minX - 5 : rect.maxX + 5, y: rect.midY)
            let reach = max(abs(end.x - from.x) * 0.5, 40) * (right ? 1 : -1)
            return (end, CGPoint(x: from.x + reach, y: from.y), CGPoint(x: end.x - reach, y: end.y))
        }
        let down = from.y < rect.minY
        let end = CGPoint(x: rect.midX, y: down ? rect.minY - 5 : rect.maxY + 5)
        let reach = max(abs(end.y - from.y) * 0.5, 40) * (down ? 1 : -1)
        return (end, CGPoint(x: from.x, y: from.y + reach), CGPoint(x: end.x, y: end.y - reach))
    }

    // MARK: What each screen is made of

    /// A request the app made, as far as a shared package should tell: no query, headers or bodies.
    struct Call: Codable, Equatable {
        var method: String, host: String, path: String
        var status: Int, ms: Int
        var mocked: Bool?
        /// When it ended, as its line in the session says: what finds it again in the Requests tab.
        var at: Double?
        var failed: Bool { status == 0 || status >= 400 }
        var line: String {
            "\(status == 0 ? "ERR" : String(status)) \(method) \(host)\(path) \(ms) ms" + (mocked == true ? " (mocked)" : "")
        }
    }

    /// What the step's tap landed on, and the code it leads to ("touchUpInside → Type.method — File.swift:12").
    struct Touched: Codable, Equatable {
        var identifier: String, label: String, control: String
        var code: [String]
    }

    /// What is known about one screenshot besides the picture, kept next to it (`003.png` → `003.json`): the
    /// accessibility elements on screen at that moment, what the step touched, and what the app did between the step
    /// before and this screenshot, which is what put this screen together: its requests and what it logged.
    struct Detail: Codable, Equatable {
        var at: Double = 0
        var elements: [ScreenInfo.Element] = []
        var touched: Touched?
        var calls: [Call] = []
        var logs: [String] = []
    }

    static func detailName(_ image: String) -> String {
        ((image as NSString).deletingPathExtension as NSString).appendingPathExtension("json") ?? image
    }

    static func detail(_ image: String, in folder: URL) -> Detail? {
        let file = folder.appendingPathComponent(detailName((image as NSString).lastPathComponent))
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int, size <= 1_048_576,
            let data = try? Data(contentsOf: file)
        else { return nil }
        return try? JSONDecoder().decode(Detail.self, from: data)
    }

    static func save(_ detail: Detail, for image: String, in folder: URL) {
        guard let data = try? JSONEncoder().encode(detail) else { return }
        let file = folder.appendingPathComponent(detailName(image))
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The screenshot something belongs to: the first one taken after it happened. A screenshot is taken right before
    /// its step, so what a step sets off shows on the next one, the screen it led to. Nil for what happened before
    /// the flow started or after its last screenshot.
    static func window(of time: Double, in times: [Double], from start: Double) -> Int? {
        time < start ? nil : times.firstIndex { time < $0 }
    }

    /// Shares out what the sessions say happened since `began` among the screenshots, by time (`Detail.at`):
    /// requests and log lines to the screen they happened on.
    /// Of a request only method, host, path, status and time are kept: no query, headers or bodies.
    static func fill(
        _ details: inout [String: Detail], images: [String], began: Double, bundle: String?, in folder: URL = PanelModel.sessionsFolder
    ) {
        let times = images.map { details[$0]?.at ?? .infinity }
        let files =
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        // `relaunch` in a flow opens a second session: every one written to since the flow began is read.
        for file in files {
            let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard (changed?.timeIntervalSince1970 ?? 0) >= began - 1 else { continue }
            for line in ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n") {
                guard let item = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                    let time = item["time"] as? Double, bundle == nil || item["app"] as? String == bundle
                else { continue }
                if let url = item["url"] as? String {
                    // A request belongs where it started: its line is written when it ends.
                    let ms = item["ms"] as? Int ?? 0
                    guard let index = window(of: time - Double(ms) / 1000, in: times, from: began) else { continue }
                    let parts = URLComponents(string: url)
                    details[images[index]]?.calls.append(
                        .init(
                            method: item["method"] as? String ?? "", host: parts?.host ?? "", path: parts?.path ?? "",
                            status: item["status"] as? Int ?? 0, ms: ms, mocked: item["mocked"] as? Bool, at: time))
                } else if let console = item["console"] as? [String: Any],
                    !(console["origin"] as? String ?? "").hasPrefix("com.apple."),
                    let index = window(of: time, in: times, from: began), (details[images[index]]?.logs.count ?? 60) < 60
                {
                    let text = "[\(console["level"] as? String ?? "")] \(console["message"] as? String ?? "")"
                    details[images[index]]?.logs.append(String(text.prefix(500)))
                }
            }
        }
    }

    /// A detail that came in someone else's package: bounded in every direction.
    static func sane(_ detail: Detail) -> Detail {
        func cut(_ text: String, _ length: Int = 300) -> String { String(text.prefix(length)) }
        return Detail(
            at: detail.at.isFinite ? detail.at : 0,
            elements: detail.elements.prefix(400).map {
                .init(
                    type: cut($0.type), identifier: cut($0.identifier), label: cut($0.label), value: cut($0.value),
                    frame: cut($0.frame, 60),
                    traits: $0.traits.map { cut($0) }, accessible: $0.accessible)
            },
            touched: detail.touched.map {
                Touched(
                    identifier: cut($0.identifier), label: cut($0.label), control: cut($0.control), code: $0.code.prefix(12).map { cut($0) }
                )
            },
            calls: detail.calls.prefix(100).map {
                Call(
                    method: cut($0.method, 16), host: cut($0.host), path: cut($0.path), status: $0.status, ms: $0.ms, mocked: $0.mocked,
                    at: $0.at.flatMap { $0.isFinite ? $0 : nil })
            },
            logs: detail.logs.prefix(60).map { cut($0, 500) })
    }

    /// The whole request behind a call of a flow screen, read back from the session it was logged in: the one that
    /// ended at that moment, or, for a map saved without the moment, the latest one to the same method, host and path.
    static func entry(of call: Call, in folder: URL = PanelModel.sessionsFolder) -> NetEntry? {
        let manager = FileManager.default
        func changed(_ url: URL) -> Double {
            let date = (try? manager.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return date?.timeIntervalSince1970 ?? 0
        }
        let all: [URL] = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let files: [URL] = all.filter { $0.pathExtension == "jsonl" }.sorted { changed($0) > changed($1) }
        // ponytail: reads every kept session whole, newest first, until found; index by time if that gets slow.
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() where line.contains("\"method\"") {
                guard let entry = try? JSONDecoder().decode(NetEntry.self, from: Data(line.utf8)) else { continue }
                if let at = call.at {
                    if abs(entry.time - at) < 0.001 { return entry }
                } else if entry.method == call.method, entry.host == call.host, entry.path == call.path {
                    return entry
                }
            }
        }
        return nil
    }

    /// The whole flow as text, screen by screen: what was tapped and the code behind it, the accessibility elements
    /// and what is wrong with them, and the services called. To paste into a ticket or hand to an agent. Plain
    /// English, never localized.
    /// One entry of a flow's report: a step, the screen it is done on, and what is known about that screen.
    struct Stop: Equatable {
        var title: String
        /// See `screenName`.
        var screen: String?
        /// The comment written above the step.
        var note: String?
        var detail: Detail?
    }

    /// The one rule for what a screen is called, wherever it is shown: the name written in the flow
    /// ("# screen: …") as it is; else the screen's heading, as VoiceOver would announce it; else nothing, and
    /// whoever shows it numbers it.
    static func screenName(written: String?, detail: Detail?) -> String? {
        // Trimmed here and not where it is read from the text: the field it is typed in needs its trailing space back.
        if let name = written?.trimmingCharacters(in: .whitespaces), !name.isEmpty { return name }
        return detail?.elements.first { ($0.traits ?? "").contains("header") && !$0.label.isEmpty }?.label
    }

    /// What several screenshots of the same stop (a run of swipes) know between them, as one.
    static func merged(_ images: [String], _ lookup: (String) -> Detail?) -> Detail? {
        guard let first = images.first, var detail = lookup(first) else { return nil }
        for image in images.dropFirst() {
            detail.calls += lookup(image)?.calls ?? []
            detail.logs += lookup(image)?.logs ?? []
        }
        return detail
    }

    /// The name of each stop's screen, given which stops show the same screen (`screenOf`, as `groups` returns it):
    /// a name written above any step done on a screen is that screen's name on every one of its steps; a screen with
    /// neither a written name nor a heading is numbered in the order the flow first reaches it ("Screen 2").
    static func names(screenOf: [Int], written: [String?], details: [Detail?]) -> [String] {
        var order: [Int: Int] = [:]
        for group in screenOf where order[group] == nil { order[group] = order.count + 1 }
        return screenOf.indices.map { index in
            let members = screenOf.indices.filter { screenOf[$0] == screenOf[index] }
            let own = members.lazy.compactMap { screenName(written: written[$0], detail: nil) }.first
            return own ?? screenName(written: nil, detail: members.first.flatMap { details[$0] })
                ?? "Screen \(order[screenOf[index]] ?? index + 1)"
        }
    }

    /// A saved flow as the entries of its report, read from its files: every step it has now, the ones with no
    /// screenshot included (added since the last run, or never run with the map).
    static func stops(text: String, flow: URL) -> [Stop] {
        let shots = folder(for: flow)
        let notes = Flow.notes(text)
        let written = Flow.screens(text)
        let steps = Flow.steps(text)
        let all = cards(steps, load(for: flow)?.shots ?? [])
        let known = condensed(all)
        // The same screen seen twice is one screen, as on the board: compared by what the screenshots look like.
        let signatures = known.map { stop -> [UInt8]? in
            CGImageSourceCreateWithURL(shots.appendingPathComponent(stop.card.shot.image) as CFURL, nil)
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(signature)
        }
        let details = known.map { stop in merged(stop.images) { self.detail($0, in: shots) } }
        let names = names(
            screenOf: groups(signatures), written: known.map { written[$0.card.line ?? Flow.endLine] }, details: details)
        let captured = Set(all.compactMap(\.line))
        var result: [Stop] = []
        for step in steps {
            if let index = known.firstIndex(where: { $0.card.line == step.line }) {
                let swipes = known[index].swipes
                result.append(
                    Stop(
                        title: swipes > 1 ? "\(step.text) (\(swipes) swipes)" : step.text, screen: names[index], note: notes[step.line],
                        detail: details[index]))
            } else if !captured.contains(step.line) {
                // No screenshot: what the flow's text says about it is still worth reading. (One in `captured` and
                // not in `known` is a swipe counted in the stop before it.)
                result.append(
                    Stop(
                        title: step.text, screen: screenName(written: written[step.line], detail: nil), note: notes[step.line], detail: nil)
                )
            }
        }
        if let index = known.firstIndex(where: { $0.card.line == nil }) {
            result.append(Stop(title: "end of the flow", screen: names[index], note: nil, detail: details[index]))
        }
        return result
    }

    static func report(name: String, stops: [Stop]) -> String {
        var lines = ["Flow: \(name)"]
        for (index, stop) in stops.enumerated() {
            lines.append("")
            lines.append("Step \(index + 1): \(stop.title)")
            if let screen = stop.screen { lines.append("  Screen: \(screen)") }
            if let note = stop.note, !note.isEmpty { lines.append("  Note: " + note.replacingOccurrences(of: "\n", with: "\n        ")) }
            guard let detail = stop.detail else {
                lines.append("  (nothing recorded: run the flow with --map)")
                continue
            }
            if !detail.calls.isEmpty {
                // Which services, no more: headers, bodies and the log stay in the Network and Logs tabs.
                lines.append("  Services called on the way to this screen:")
                lines += detail.calls.map { "    " + $0.line }
            }
            if let touched = detail.touched {
                let name = [
                    touched.label.isEmpty ? "no accessibility label" : "label \"\(touched.label)\"", touched.identifier, touched.control,
                ]
                lines.append("  Tapped here: " + name.filter { !$0.isEmpty }.joined(separator: ", "))
                lines += touched.code.map { "    " + $0 }
            }
            let read = detail.elements.filter { $0.accessible != false }
            let issues = Audit.issues(detail.elements)
            if detail.elements.isEmpty { continue }
            lines.append("  Accessibility: \(read.count) elements, \(issues.count) to review")
            lines += issues.map { "    ! \($0.element) [\($0.frame)]: \($0.detail)" }
            lines += read.map {
                "    \($0.label.isEmpty ? "(no label)" : "\"\($0.label)\"")\t\($0.identifier.isEmpty ? "-" : $0.identifier)\t\($0.traits ?? "")\t\($0.frame)"
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: The same screen twice

    /// A screenshot reduced to what tells one screen from another: a small grey picture, without the status bar
    /// (its clock would make every screenshot different).
    static func signature(_ image: CGImage) -> [UInt8] {
        let (width, height) = (24, 48)
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return Array(pixels.dropFirst(width * 3))
    }

    /// Whether two screenshots show the same screen: nearly equal on the whole and different in few places (a
    /// counter, a blinking cursor). A list scrolled or another tab chosen is another screen.
    /// ponytail: a guess from pixels; a screen that differs only in a small label counts as the same one.
    static func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var total = 0
        var changed = 0
        for index in a.indices {
            let difference = abs(Int(a[index]) - Int(b[index]))
            total += difference
            if difference > 24 { changed += 1 }
        }
        // Measured on TestApp: the same screen differs by up to 0.9 on average and 1.5 % of its cells; a list
        // scrolled half a page, by 4.9 and 4.5 %.
        return total <= a.count * 2 && changed * 40 <= a.count
    }

    /// For each screenshot, the first one that shows the same screen (itself if none before does): the screens a
    /// flow goes through, each once, however many times it comes back.
    static func groups(_ signatures: [[UInt8]?]) -> [Int] {
        var firsts: [Int] = []
        return signatures.indices.map { index in
            if let own = signatures[index], let first = firsts.first(where: { signatures[$0].map { same($0, own) } == true }) {
                return first
            }
            firsts.append(index)
            return index
        }
    }

    // MARK: Package (export and import)

    enum Problem: Error, Equatable {
        case unreadable, tooBig
        case unsafePath(String)
        case noFlow, manyFlows, notText

        var key: String {
            switch self {
            case .unreadable: return "flows.import.unreadable"
            case .tooBig: return "flows.import.too_big"
            case .unsafePath: return "flows.import.unsafe"
            case .noFlow: return "flows.import.no_flow"
            case .manyFlows: return "flows.import.many_flows"
            case .notText: return "flows.import.not_text"
            }
        }
    }

    static let maxEntries = 700, maxBytes = 200 * 1024 * 1024, maxFlowBytes = 256 * 1024, maxImageBytes = 8 * 1024 * 1024

    /// A zip with the flow and its screenshots, to hand to someone with the same project. Nothing leaves this Mac
    /// by itself: it is a file.
    /// `logs` false leaves out what the app logged on each screen: apps print tokens and personal data there.
    static func export(flow: URL, to package: URL, logs: Bool = true) -> Bool {
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-export-\(UUID().uuidString)")
        let inside = stage.appendingPathComponent(flow.deletingPathExtension().lastPathComponent)
        defer { try? FileManager.default.removeItem(at: stage) }
        do {
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: flow, to: inside.appendingPathComponent(flow.lastPathComponent))
            // Only the screenshots of the steps the flow has now: one of a step since deleted is of a screen nobody chose to share.
            let text = (try? String(contentsOf: flow, encoding: .utf8)) ?? ""
            let shown = cards(Flow.steps(text), load(for: flow)?.shots ?? []).map(\.shot)
            if !shown.isEmpty {
                let shots = inside.appendingPathComponent(folder(for: flow).lastPathComponent)
                try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
                for name in Set(shown.map(\.image)) {
                    try FileManager.default.copyItem(
                        at: folder(for: flow).appendingPathComponent(name), to: shots.appendingPathComponent(name))
                    // What is known about that screen goes with it (nothing if the flow was never run with the map).
                    if var known = detail(name, in: folder(for: flow)) {
                        if !logs { known.logs = [] }
                        save(known, for: name, in: shots)
                    }
                }
                FlowMap(shots: shown, stickies: load(for: flow)?.stickies).save(in: shots)
            }
        } catch { return false }
        try? FileManager.default.removeItem(at: package)
        return run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--keepParent", inside.path, package.path]).status == 0
    }

    /// What a zip's own listing says, checked before a single byte is extracted: entry names that climb out of
    /// the folder, and archives too large to be a flow.
    static func check(names: [String], bytes: Int) -> Problem? {
        if names.count > maxEntries || bytes > maxBytes { return .tooBig }
        for name in names {
            if name.hasPrefix("/") || name.hasPrefix("~") || name.split(separator: "/").contains("..") { return .unsafePath(name) }
        }
        return nil
    }

    /// The total a zip listing ends with ("1 file, 3 bytes uncompressed, …"). What cannot be read counts as too large.
    static func uncompressed(_ listing: String) -> Int {
        guard let end = listing.range(of: " bytes uncompressed", options: .backwards) else { return Int.max }
        return Int(listing[..<end.lowerBound].split(whereSeparator: { !$0.isNumber }).last ?? "") ?? Int.max
    }

    struct Imported: Equatable {
        var name: String
        var text: String
        /// Lines that do more than tap, type, swipe and wait: shown before the flow is kept, it came from someone else.
        var unusual: [String]
    }

    /// The commands a recording produces. Anything else in a flow someone sent (`add` a certificate, `defaults`,
    /// `open`, `network`…) is worth reading before running it.
    static let usual: Set<String> = ["tap", "type", "swipe", "wait", "expect", "relaunch"]

    static func unusual(_ text: String) -> [String] {
        Flow.steps(text).filter { !usual.contains(Flow.words($0.text)?.first ?? "") }.map(\.text)
    }

    /// A name is a file name: what `saveFlow` accepts.
    static func safeName(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return cleaned.isEmpty ? "Imported" : String(cleaned.prefix(80))
    }

    /// Reads a package (or a bare `.flow`) and copies the flow and its screenshots into `folder` under a name
    /// that is free there. Nothing in the archive is trusted: it is unpacked in a temporary folder and only a text
    /// file and images that really decode are copied, one by one, by names made here. The flow is never run.
    static func importPackage(_ package: URL, into folder: URL) -> Result<Imported, Problem> {
        let manager = FileManager.default
        var source = package
        let stage = manager.temporaryDirectory.appendingPathComponent("simulacro-import-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: stage) }
        if package.pathExtension != "flow" {
            let listing = run("/usr/bin/zipinfo", ["-1", package.path])
            let long = run("/usr/bin/zipinfo", [package.path])
            guard listing.status == 0, long.status == 0 else { return .failure(.unreadable) }
            if let problem = check(names: listing.output.split(separator: "\n").map(String.init), bytes: uncompressed(long.output)) {
                return .failure(problem)
            }
            // A link is refused before anything is written: extracting one and then an entry under it could write outside.
            if let link = long.output.split(separator: "\n").first(where: { $0.hasPrefix("l") }) {
                return .failure(.unsafePath(String(link.split(separator: " ").last ?? "")))
            }
            guard run("/usr/bin/ditto", ["-x", "-k", package.path, stage.path]).status == 0 else { return .failure(.unreadable) }
            // Regular files only, links never followed: a link in the archive could point anywhere on this Mac.
            var flows: [URL] = []
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            guard let walker = manager.enumerator(at: stage, includingPropertiesForKeys: keys, options: []) else {
                return .failure(.unreadable)
            }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { return .failure(.unsafePath(url.lastPathComponent)) }
                if values?.isRegularFile == true, url.pathExtension == "flow" { flows.append(url) }
            }
            guard let only = flows.first else { return .failure(.noFlow) }
            guard flows.count == 1 else { return .failure(.manyFlows) }
            source = only
        }
        guard let size = (try? manager.attributesOfItem(atPath: source.path))?[.size] as? Int, size <= maxFlowBytes,
            let data = manager.contents(atPath: source.path), let text = String(data: data, encoding: .utf8), !text.contains("\0")
        else { return .failure(.notText) }

        var name = safeName(source.deletingPathExtension().lastPathComponent)
        let base = name
        var copy = 2
        while manager.fileExists(atPath: folder.appendingPathComponent(name + ".flow").path) {
            name = "\(base) \(copy)"
            copy += 1
        }
        let target = folder.appendingPathComponent(name + ".flow")
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try text.write(to: target, atomically: true, encoding: .utf8)
        } catch { return .failure(.unreadable) }

        // The screenshots, if it brought any: re-encoded here, so what lands on disk is an image and nothing else.
        let shots = FlowMap.folder(for: source)
        if let map = (try? Data(contentsOf: shots.appendingPathComponent(manifest))).flatMap({ $0.count <= 1_048_576 ? $0 : nil })
            .flatMap({ try? JSONDecoder().decode(FlowMap.self, from: $0) }), let out = reset(for: target)
        {
            var kept = FlowMap()
            for (index, shot) in map.shots.prefix(300).enumerated() {
                let file = shots.appendingPathComponent((shot.image as NSString).lastPathComponent)
                guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                    let bytes = (try? manager.attributesOfItem(atPath: file.path))?[.size] as? Int, bytes <= maxImageBytes,
                    let image = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap({ CGImageSourceCreateImageAtIndex($0, 0, nil) }),
                    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { continue }
                let fresh = String(format: "%03d.png", index)
                guard (try? png.write(to: out.appendingPathComponent(fresh))) != nil else { continue }
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: out.appendingPathComponent(fresh).path)
                if let detail = detail(shot.image, in: shots) { save(sane(detail), for: fresh, in: out) }
                func place(_ value: Double?) -> Double? { value.flatMap { abs($0) < 1e5 ? $0 : nil } }
                kept.shots.append(
                    Shot(
                        text: String(shot.text.prefix(2000)), image: fresh, x: place(shot.x), y: place(shot.y), px: place(shot.px),
                        py: place(shot.py)))
            }
            kept.stickies = sane(map.stickies)
            kept.save(in: out)
        }
        return .success(Imported(name: name, text: text, unusual: unusual(text)))
    }

    static func run(_ binary: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
