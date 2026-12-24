import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Geometry and colour maths of the design window, kept pure so they can be tested.
enum Design {
    struct Guide: Identifiable, Equatable {
        let id = UUID()
        var vertical: Bool
        var position: CGFloat  // pixels of the screenshot, from the left or the top
    }

    /// The rectangle where an image of `size` is drawn inside `bounds`: whole, centred, never enlarged past 1:1.
    static func fit(_ size: CGSize, in bounds: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
    }

    /// The pixel of the image under a point of the view, or nil outside the image.
    static func pixel(at point: CGPoint, image: CGSize, drawn: CGRect) -> CGPoint? {
        guard drawn.contains(point), drawn.width > 0 else { return nil }
        let scale = image.width / drawn.width
        return CGPoint(
            x: min(image.width - 1, ((point.x - drawn.minX) * scale).rounded(.down)),
            y: min(image.height - 1, ((point.y - drawn.minY) * scale).rounded(.down)))
    }

    /// Gaps between neighbouring guides of one direction, in points, in order across the screen.
    static func distances(_ guides: [Guide], vertical: Bool, scale: CGFloat) -> [CGFloat] {
        let positions = guides.filter { $0.vertical == vertical }.map(\.position).sorted()
        return zip(positions, positions.dropFirst()).map { (($1 - $0) / max(1, scale) * 10).rounded() / 10 }
    }

    static func hex(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> String {
        let byte = { (value: CGFloat) in Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    static func swiftUI(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> String {
        String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", red, green, blue)
    }
}

extension PanelModel {
    func showDesign() {
        if designWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: DesignView()))
            window.title = L("design.title")
            window.styleMask.insert(.fullSizeContentView)
            window.setContentSize(NSSize(width: 980, height: 760))
            window.isReleasedWhenClosed = false
            window.center()
            designWindow = window
        }
        designWindow?.present()
    }
}

/// A screenshot of the simulator to measure on: a design laid over it, a grid, guides with the distance
/// between them, and a magnifier that reads colours. It works on the screenshot `simctl` gives, pixel for
/// pixel, so it needs no screen-recording permission.
// ponytail: a still that refreshes (once a second in live mode), not an overlay on the simulator window;
// that would need screen recording and knowing where Device Hub draws the screen.
struct DesignView: View {
    @State private var shot: NSBitmapImageRep?
    @State private var design: NSImage?
    @State private var note = ""
    @State private var live = false
    @State private var guides: [Design.Guide] = []
    @State private var dragging: UUID?
    @State private var hover: CGPoint?
    @State private var pinned: CGPoint?
    @AppStorage("design.opacity") private var opacity = 0.5
    @AppStorage("design.difference") private var difference = false
    @AppStorage("design.grid") private var grid = false
    @AppStorage("design.grid_size") private var gridSize = 8.0
    @AppStorage("design.scale") private var scale = 3.0

    private var size: CGSize { shot.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? .zero }
    private var target: CGPoint? { pinned ?? hover }
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { area in
                let drawn = Design.fit(size, in: area.size)
                canvas(drawn)
                    .contentShape(.rect)
                    .onContinuousHover { phase in
                        if case .active(let point) = phase {
                            hover = Design.pixel(at: point, image: size, drawn: drawn)
                        } else {
                            hover = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag(to: $0.location, from: $0.startLocation, drawn: drawn) }
                            .onEnded { value in
                                // A click that moved no guide pins (or releases) the magnifier.
                                if dragging == nil, abs(value.translation.width) + abs(value.translation.height) < 3 {
                                    pinned = pinned == nil ? Design.pixel(at: value.location, image: size, drawn: drawn) : nil
                                }
                                dragging = nil
                            }
                    )
                    .accessibilityLabel("design.canvas")
            }
            .frame(minWidth: 420, minHeight: 480)
            .background(.background.secondary)
            Divider()
            Form { inspector }
                .formStyle(.grouped)
                .frame(width: 290)
        }
        .onAppear { refresh() }
        .onReceive(timer) { _ in if live { refresh() } }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            _ = providers.first?.loadObject(ofClass: URL.self) { url, _ in
                let image = url.flatMap { NSImage(contentsOf: $0) }
                DispatchQueue.main.async { if let image { design = image } }
            }
            return true
        }
    }

    private func canvas(_ drawn: CGRect) -> some View {
        Canvas { context, _ in
            guard let shot, let image = shot.cgImage, drawn.width > 0 else { return }
            context.draw(Image(decorative: image, scale: 1), in: drawn)
            if let design {
                var layer = context
                layer.opacity = difference ? 1 : opacity
                layer.blendMode = difference ? .difference : .normal
                layer.draw(Image(nsImage: design), in: drawn)
            }
            let perPixel = drawn.width / size.width
            if grid, gridSize >= 1 {
                let step = gridSize * scale * perPixel
                var lines = Path()
                for x in stride(from: drawn.minX, through: drawn.maxX, by: step) {
                    lines.move(to: CGPoint(x: x, y: drawn.minY))
                    lines.addLine(to: CGPoint(x: x, y: drawn.maxY))
                }
                for y in stride(from: drawn.minY, through: drawn.maxY, by: step) {
                    lines.move(to: CGPoint(x: drawn.minX, y: y))
                    lines.addLine(to: CGPoint(x: drawn.maxX, y: y))
                }
                context.stroke(lines, with: .color(.pink.opacity(0.45)), lineWidth: 0.5)
            }
            for guide in guides {
                var line = Path()
                let offset = guide.position * perPixel
                if guide.vertical {
                    line.move(to: CGPoint(x: drawn.minX + offset, y: drawn.minY))
                    line.addLine(to: CGPoint(x: drawn.minX + offset, y: drawn.maxY))
                } else {
                    line.move(to: CGPoint(x: drawn.minX, y: drawn.minY + offset))
                    line.addLine(to: CGPoint(x: drawn.maxX, y: drawn.minY + offset))
                }
                context.stroke(line, with: .color(.cyan), lineWidth: 1)
                let label = Text(verbatim: String(format: "%.1f", guide.position / scale)).font(.caption2.monospaced()).foregroundStyle(
                    .cyan)
                context.draw(
                    label,
                    at: guide.vertical
                        ? CGPoint(x: drawn.minX + offset + 4, y: drawn.minY + 8) : CGPoint(x: drawn.minX + 4, y: drawn.minY + offset - 8),
                    anchor: .leading)
            }
            if let target {
                let cell = CGRect(
                    x: drawn.minX + target.x * perPixel, y: drawn.minY + target.y * perPixel, width: max(2, perPixel),
                    height: max(2, perPixel))
                context.stroke(Path(cell.insetBy(dx: -3, dy: -3)), with: .color(pinned == nil ? .yellow : .orange), lineWidth: 1.5)
            }
        }
    }

    @ViewBuilder private var inspector: some View {
        Section {
            HStack {
                Button("monitor.refresh", systemImage: "arrow.clockwise") { refresh() }.help("design.refresh_help")
                Spacer()
                Toggle("design.live", isOn: $live).toggleStyle(.switch).controlSize(.small).help("design.live_help")
            }
            Picker("design.scale", selection: $scale) {
                ForEach([1.0, 2, 3], id: \.self) { Text(verbatim: "@\(Int($0))x").tag($0) }
            }
            .help("design.scale_help")
            if size != .zero {
                LabeledContent("design.size") {
                    Text(verbatim: "\(Int(size.width / scale))×\(Int(size.height / scale)) pt").monospacedDigit().foregroundStyle(
                        .secondary)
                }
            }
            if !note.isEmpty { Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red) }
        } header: {
            Text("panel.simulator")
        }
        Section {
            HStack {
                Button("design.choose") { choose() }.help("design.choose_help")
                if design != nil { Button("design.remove") { design = nil } }
            }
            Slider(value: $opacity, in: 0...1) { Text("design.opacity") }.disabled(design == nil || difference)
            Toggle("design.difference", isOn: $difference).disabled(design == nil).help("design.difference_help")
        } header: {
            Text("design.design")
        }
        Section {
            Toggle("design.grid", isOn: $grid)
            Stepper(value: $gridSize, in: 2...64, step: 2) {
                LabeledContent("design.grid_size") { Text(verbatim: "\(Int(gridSize)) pt").monospacedDigit() }
            }
            .disabled(!grid)
        } header: {
            Text("design.grid")
        }
        Section {
            HStack {
                Button("design.add_vertical", systemImage: "arrow.left.and.right") { addGuide(vertical: true) }
                Button("design.add_horizontal", systemImage: "arrow.up.and.down") { addGuide(vertical: false) }
            }
            .labelStyle(.titleAndIcon).help("design.guides_help")
            ForEach([true, false], id: \.self) { vertical in
                let gaps = Design.distances(guides, vertical: vertical, scale: scale)
                if !gaps.isEmpty {
                    LabeledContent(LocalizedStringKey(vertical ? "design.gaps_horizontal" : "design.gaps_vertical")) {
                        Text(verbatim: gaps.map { String(format: "%g", $0) }.joined(separator: " · ") + " pt").monospacedDigit()
                            .textSelection(.enabled)
                    }
                }
            }
            if !guides.isEmpty { Button("design.clear_guides", role: .destructive) { guides = [] } }
        } header: {
            Text("design.guides")
        }
        Section {
            if let target, let color = color(at: target) {
                loupe(around: target).frame(height: 132).frame(maxWidth: .infinity)
                LabeledContent("design.position") {
                    Text(verbatim: String(format: "%.1f, %.1f pt", target.x / scale, target.y / scale)).monospacedDigit()
                }
                LabeledContent("design.color") {
                    Text(verbatim: Design.hex(color.0, color.1, color.2)).font(.body.monospaced()).textSelection(.enabled)
                }
                HStack {
                    Button("design.copy_hex") { copy(Design.hex(color.0, color.1, color.2)) }
                    Button("design.copy_code") { copy(Design.swiftUI(color.0, color.1, color.2)) }.help("design.copy_code_help")
                }
            } else {
                Text("design.magnifier_hint").foregroundStyle(.secondary)
            }
        } header: {
            Text("design.magnifier")
        }
    }

    /// The pixels around the target, enlarged, with the one in the middle outlined.
    private func loupe(around target: CGPoint) -> some View {
        Canvas { context, area in
            let reach = 5
            let cell = min(area.width, area.height) / CGFloat(reach * 2 + 1)
            let origin = CGPoint(x: (area.width - cell * CGFloat(reach * 2 + 1)) / 2, y: 0)
            for row in -reach...reach {
                for column in -reach...reach {
                    guard let color = color(at: CGPoint(x: target.x + CGFloat(column), y: target.y + CGFloat(row))) else { continue }
                    let box = CGRect(
                        x: origin.x + CGFloat(column + reach) * cell, y: origin.y + CGFloat(row + reach) * cell, width: cell + 0.5,
                        height: cell + 0.5)
                    context.fill(Path(box), with: .color(Color(.sRGB, red: color.0, green: color.1, blue: color.2)))
                }
            }
            let middle = CGRect(x: origin.x + CGFloat(reach) * cell, y: origin.y + CGFloat(reach) * cell, width: cell, height: cell)
            context.stroke(Path(middle), with: .color(.white), lineWidth: 2)
            context.stroke(Path(middle.insetBy(dx: -1, dy: -1)), with: .color(.black), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private func color(at pixel: CGPoint) -> (CGFloat, CGFloat, CGFloat)? {
        guard let shot, pixel.x >= 0, pixel.y >= 0, Int(pixel.x) < shot.pixelsWide, Int(pixel.y) < shot.pixelsHigh,
            let color = shot.colorAt(x: Int(pixel.x), y: Int(pixel.y))?.usingColorSpace(.sRGB)
        else { return nil }
        return (color.redComponent, color.greenComponent, color.blueComponent)
    }

    private func addGuide(vertical: Bool) {
        guard size != .zero else { return }
        // Each new one lands a little further in, so two guides never start on top of each other.
        let count = CGFloat(guides.filter { $0.vertical == vertical }.count)
        let full = vertical ? size.width : size.height
        guides.append(Design.Guide(vertical: vertical, position: min(full - 1, (full / 4 + count * 24 * scale).rounded())))
    }

    private func drag(to point: CGPoint, from start: CGPoint, drawn: CGRect) {
        guard drawn.width > 0 else { return }
        let perPixel = drawn.width / size.width
        if dragging == nil {
            // Grab the guide under the pointer, if any (within 6 points of it).
            dragging =
                guides.first {
                    abs(($0.vertical ? drawn.minX + $0.position * perPixel - start.x : drawn.minY + $0.position * perPixel - start.y)) < 6
                }?.id
        }
        guard let index = guides.firstIndex(where: { $0.id == dragging }) else { return }
        let vertical = guides[index].vertical
        let moved = ((vertical ? point.x - drawn.minX : point.y - drawn.minY) / perPixel).rounded()
        guides[index].position = min((vertical ? size.width : size.height) - 1, max(0, moved))
    }

    private func refresh() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-design-\(getpid()).png")
        Simctl.run(["io", "booted", "screenshot", url.path]) { status, _, stderr in
            defer { try? FileManager.default.removeItem(at: url) }
            guard status == 0, let data = try? Data(contentsOf: url), let image = NSBitmapImageRep(data: data) else {
                note = stderr.isEmpty ? L("panel.no_booted_simulator") : stderr
                return
            }
            note = ""
            shot = image
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) { design = image }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
