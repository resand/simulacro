import CoreGraphics
import Foundation
import ImageIO

/// Commands with a JSON payload for the connected app in the foreground (`Injected/Agent.m`): tap, type,
/// swipe, and reading and writing its user defaults.
enum Remote {
    static let resultPath = "/tmp/simulacro-result.json", defaultsPath = "/tmp/simulacro-defaults.json"
    /// While it exists (and Simulacro keeps touching it) the app draws a dot under every finger.
    static let touchesPath = "/tmp/simulacro-touches"
    /// What the library answers when the order was for one app and another has the screen (`Injected/Agent.m`).
    static let otherApp = "Another app is in front now."

    /// The line the library reads after the id: the name and its payload as one-line JSON.
    static func command(_ name: String, _ payload: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        return name + " " + String(decoding: data, as: UTF8.self)
    }

    /// Sends the command and returns the app's answer, or the reason there is none. Blocks up to `seconds`.
    static func request(_ name: String, _ payload: [String: Any] = [:], seconds: Int = 3) -> Result<[String: Any], Failure> {
        guard let id = ScreenInfo.send(command(name, payload), seconds: seconds) else {
            return .failure(Failure(message: ScreenInfo.noAnswerText, silent: true))
        }
        guard let data = SharedFile.read(resultPath),
            let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any], answer["id"] as? String == id
        else { return .failure(Failure(message: ScreenInfo.noAnswerText, silent: true)) }
        if answer["ok"] as? Bool == true { return .success(answer) }
        return .failure(Failure(message: answer["error"] as? String ?? "The app refused the command.", silent: false))
    }

    /// `silent`: nobody answered at all (as opposed to an app that answered "no").
    struct Failure: Error, Sendable {
        let message: String
        let silent: Bool
    }

    /// The defaults of the app (`suite` empty) or of one of its app groups, as the app itself sees them.
    static func defaults(suite: String) -> Result<DefaultsDump, Failure> {
        switch request("defaults", ["suite": suite]) {
        case .failure(let failure): return .failure(failure)
        case .success(let answer):
            guard let data = SharedFile.read(defaultsPath),
                let dump = try? JSONDecoder().decode(DefaultsDump.self, from: data), dump.id == answer["id"] as? String
            else { return .failure(Failure(message: ScreenInfo.noAnswerText, silent: true)) }
            return .success(dump)
        }
    }
}

struct DefaultsDump: Decodable {
    let id: String, app: String, suite: String
    let items: [DefaultsItem]

    /// Plain text for the command: key, type and value, tab-separated; new lines in a value are escaped.
    var text: String {
        items.map { "\($0.key)\t\($0.type)\t\($0.value.replacingOccurrences(of: "\n", with: "\\n"))" }.joined(separator: "\n")
    }
}

struct DefaultsItem: Decodable, Identifiable, Hashable {
    let key: String, type: String, value: String
    let truncated: Bool
    var id: String { key }

    /// The types the library can write back. Dates, data and anything cut at the cap are read-only.
    static let writable = ["string", "bool", "int", "real", "json"]
    var editable: Bool { !truncated && Self.writable.contains(type) }

    /// Why `text` cannot be stored as `type` (an id: the interface shows `data.problem.<id>`), or nil if it can.
    /// Mirrors `SMCDefaultsWrite`: keep both alike.
    static func problem(type: String, text: String) -> String? {
        switch type {
        case "string": return nil
        case "bool": return ["true", "false"].contains(text) ? nil : "bool"
        case "int": return Int64(text) == nil ? "int" : nil
        case "real": return Double(text) == nil ? "real" : nil
        case "json":
            guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)), value is [Any] || value is [String: Any] else {
                return "json"
            }
            return PropertyListSerialization.propertyList(value, isValidFor: .binary) ? nil : "null"
        default: return "type"
        }
    }

    /// The same reasons in plain English, for the command.
    static let problems = [
        "bool": "The value must be true or false.", "int": "The value must be a whole number.", "real": "The value must be a number.",
        "json": "The value must be a JSON array or object.", "null": "JSON null cannot be stored in user defaults.",
        "type": "Type must be string, bool, int, real or json.",
    ]
}

/// A quick accessibility check over the elements of the screen. It finds what can be told from the
/// accessibility tree alone; it is not Xcode's audit.
// ponytail: no contrast, no Dynamic Type clipping, no hit-region overlap (they need pixels or layout);
// add them if the check is ever fed a screenshot.
enum Audit {
    struct Issue: Identifiable, Equatable {
        let id = UUID()
        let kind: String  // "label", "image", "target", "duplicate", "contrast"
        let element: String  // identifier, or the label, or the type
        let frame: String
        let detail: String  // plain English, for the command
        var measure = ""  // a number worth showing next to the kind: "2.9:1"

        static func == (a: Issue, b: Issue) -> Bool { a.kind == b.kind && a.element == b.element && a.frame == b.frame }
    }

    /// "16,668 370×52" → the size.
    static func size(_ frame: String) -> CGSize? { rect(frame)?.size }

    /// "16,668 370×52" → the rectangle, in points.
    static func rect(_ frame: String) -> CGRect? {
        let numbers = frame.split(whereSeparator: { " ,×".contains($0) }).compactMap { Double($0) }
        // It comes from an app, or from a flow someone sent: a number no screen has would stop the app when made an integer.
        guard numbers.allSatisfy({ abs($0) < 1e6 }) else { return nil }
        return numbers.count == 4 ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) : nil
    }

    /// WCAG contrast ratio of two sRGB colours (components 0...1): from 1 (the same) to 21 (black on white).
    static func ratio(_ a: [Double], _ b: [Double]) -> Double {
        let luminance = { (color: [Double]) -> Double in
            let linear = color.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        let (one, two) = (luminance(a), luminance(b))
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    /// The best contrast found in a patch of RGBA pixels: its commonest colour against the colour furthest from it
    /// that covers at least 0.3 % of the patch. Nil when the patch is one flat colour.
    static func bestContrast(rgba: [UInt8]) -> Double? {
        var buckets: [Int: (count: Int, sum: [Double])] = [:]
        let total = rgba.count / 4
        for pixel in 0..<total {
            let (r, g, b) = (rgba[pixel * 4], rgba[pixel * 4 + 1], rgba[pixel * 4 + 2])
            let key = Int(r >> 4) << 8 | Int(g >> 4) << 4 | Int(b >> 4)
            var bucket = buckets[key] ?? (0, [0, 0, 0])
            bucket.count += 1
            bucket.sum = [bucket.sum[0] + Double(r), bucket.sum[1] + Double(g), bucket.sum[2] + Double(b)]
            buckets[key] = bucket
        }
        guard let background = buckets.values.max(by: { $0.count < $1.count }) else { return nil }
        let back = background.sum.map { $0 / Double(background.count) / 255 }
        // Low on purpose: a short label in a full-width row is well under 1 % of it. Seen with TestApp: at 1.5 % the
        // ink of "Scheme" was not counted and the row read 1.2:1.
        let floor = max(6, total * 3 / 1000)
        let ratios = buckets.values.filter { $0.count >= floor }.map { bucket in
            ratio(back, bucket.sum.map { $0 / Double(bucket.count) / 255 })
        }
        guard let best = ratios.max(), best > 1.05 else { return nil }
        return best
    }

    /// Text elements whose best contrast in the screenshot is below WCAG AA: 4.5:1, or 3:1 for tall (large) text.
    // ponytail: a reading of pixels, not of the app's colours. It takes the commonest colour of the element's
    // rectangle as background and the strongest other colour as text, so it reports the best contrast in there:
    // weak text next to strong text in one element is missed, and text over a photo or gradient reads wrong.
    static func contrast(_ elements: [ScreenInfo.Element], in image: CGImage) -> [Issue] {
        let rects = elements.compactMap { rect($0.frame) }
        guard let widest = rects.map(\.maxX).max(), widest > 0 else { return [] }
        let scale = min(3, max(1, (Double(image.width) / widest).rounded()))
        var issues: [Issue] = []
        // A label of one or two characters has too little ink to measure (a lone dash read 1.2:1).
        for element in elements where element.accessible != false && element.label.count >= 3 {
            let traits = Set((element.traits ?? "").split(separator: ",").map(String.init))
            guard !traits.contains("image"), !traits.contains("disabled"), let frame = rect(element.frame), frame.width >= 8,
                frame.height >= 8, frame.height <= 100
            else { continue }
            let pixels = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
            guard let patch = image.cropping(to: pixels.integral), let best = bestContrast(rgba: rgba(patch)) else { continue }
            let wanted = frame.height >= 28 ? 3.0 : 4.5
            guard best < wanted else { continue }
            let measured = String(format: "%.1f:1", best)
            issues.append(
                Issue(
                    kind: "contrast", element: [element.identifier, element.label].first { !$0.isEmpty } ?? "", frame: element.frame,
                    detail: "Contrast \(measured), below \(wanted == 3 ? "3" : "4.5"):1", measure: measured))
        }
        return issues
    }

    /// The pixels of an image as sRGB RGBA, at most 600 wide: thin strokes do not survive more shrinking.
    static func rgba(_ image: CGImage) -> [UInt8] {
        let shrink = min(1, 600 / Double(max(1, image.width)))
        let width = max(1, Int(Double(image.width) * shrink))
        let height = max(1, Int(Double(image.height) * shrink))
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return [] }
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .none
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return data
    }

    /// Takes a screenshot of the simulator and checks the contrast of the elements on it. Blocks.
    static func contrast(_ elements: [ScreenInfo.Element]) -> [Issue] {
        screenshot().map { contrast(elements, in: $0) } ?? []
    }

    /// The simulator's screen as it is now, at full size.
    static func screenshot() -> CGImage? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-audit-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "io", "booted", "screenshot", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        // From memory, not from the file: the image is decoded when first drawn, and by then the file is gone.
        guard let data = try? Data(contentsOf: file), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func issues(_ elements: [ScreenInfo.Element]) -> [Issue] {
        var issues: [Issue] = []
        var labels: [String: Int] = [:]
        let interactive = { (element: ScreenInfo.Element) -> Bool in
            let traits = Set((element.traits ?? "").split(separator: ",").map(String.init))
            return !traits.isDisjoint(with: ["button", "link", "adjustable", "control", "search"]) && !traits.contains("disabled")
        }
        for element in elements where element.accessible != false {
            let name = [element.identifier, element.label, element.type].first { !$0.isEmpty } ?? ""
            let traits = (element.traits ?? "").split(separator: ",")
            if interactive(element) {
                if element.label.isEmpty, element.value.isEmpty {
                    issues.append(
                        Issue(
                            kind: "label", element: name, frame: element.frame,
                            detail: "Control with no label: VoiceOver has nothing to read"))
                } else {
                    labels[element.label, default: 0] += 1
                }
                if let size = size(element.frame), size.width > 0, size.width < 44 || size.height < 44 {
                    let measured = "\(Int(size.width))×\(Int(size.height))"
                    issues.append(
                        Issue(
                            kind: "target", element: name, frame: element.frame, detail: "Touch target \(measured) pt, smaller than 44×44"))
                }
            } else if traits.contains("image"), element.label.isEmpty {
                issues.append(
                    Issue(
                        kind: "image", element: name, frame: element.frame,
                        detail: "Image with no label: describe it or hide it from VoiceOver"))
            } else if element.accessible == true, traits.isEmpty, element.label.isEmpty, element.value.isEmpty {
                // A gesture on something that says nothing: not even that it can be tapped.
                issues.append(
                    Issue(kind: "label", element: name, frame: element.frame, detail: "VoiceOver stops here and has nothing to read"))
            }
        }
        for (label, count) in labels.sorted(by: { $0.key < $1.key }) where count > 1 && !label.isEmpty {
            issues.append(
                Issue(kind: "duplicate", element: label, frame: "", detail: "\(count) controls share this label: they sound the same"))
        }
        return issues
    }

    static func text(_ issues: [Issue]) -> String {
        if issues.isEmpty {
            return "No issues found: labels, touch targets, duplicate names and text contrast."
        }
        return issues.map { "\($0.kind)\t\($0.element)\t\($0.frame)\t\($0.detail)" }.joined(separator: "\n")
    }
}

/// A request from the monitor, edited or not, for the connected app to send again.
struct Resend: Equatable {
    var method: String
    var url: String
    /// One "Name: value" per line, as the editor shows them.
    var headers: String
    var body: String
    /// The log kept only part of the original body (too long, or binary): it cannot be sent again as it was.
    var bodyLost = false

    init(method: String, url: String, headers: String, body: String) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    init(_ entry: NetEntry) {
        // Content-Length would no longer match an edited body; the session computes it again.
        let kept = entry.requestHeaders.filter { $0.key.caseInsensitiveCompare("Content-Length") != .orderedSame }
        self.init(
            method: entry.method, url: entry.url,
            headers: kept.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"),
            body: NetEntry.whole(entry.requestBody) ? entry.requestBody : "")
        bodyLost = !NetEntry.whole(entry.requestBody)
    }

    /// The largest command the library reads, with room for the id and the name.
    static let limit = 30 * 1024

    /// What to send to the app, or the id of what is wrong: `url`, `method`, `header` or `size`.
    var payload: Result<[String: Any], Problem> {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: address), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
            !(parts.host ?? "").isEmpty
        else { return .failure(.url) }
        let verb = method.trimmingCharacters(in: .whitespaces).uppercased()
        guard !verb.isEmpty, verb.allSatisfy({ $0.isASCII && $0.isLetter }) else { return .failure(.method) }
        var fields: [String: String] = [:]
        for line in headers.split(whereSeparator: \.isNewline) {
            guard let header = HTTPHeader.parse(line) else { return .failure(.header) }
            fields[header.name] = header.value
        }
        let payload: [String: Any] = ["method": verb, "url": address, "headers": fields, "body": body]
        guard Remote.command("request", payload).utf8.count <= Self.limit else { return .failure(.size) }
        return .success(payload)
    }

    enum Problem: String, Error {
        case url, method, header, size
        /// Plain English for the command; the window shows `monitor.resend.problem.<id>`.
        var text: String {
            switch self {
            case .url: return "Not an http or https URL."
            case .method: return "The method must be a word such as GET or POST."
            case .header: return "Each header goes on its own line as \"Name: value\"."
            case .size: return "Too large to send: the whole request must fit in 30 KB."
            }
        }
    }
}
