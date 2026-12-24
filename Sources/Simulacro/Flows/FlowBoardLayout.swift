import SwiftUI

/// Where everything on the board goes: which screen each step is on, where each screen sits and where a step
/// touched it. Worked out once per pass, so the cards, the lines and the rings agree.
struct FlowBoardLayout {
    static let header: CGFloat = 40
    /// Room above the screens for the lines that go around them.
    static let lift: CGFloat = 70

    typealias Stop = (card: FlowMap.Card, swipes: Int, images: [String])

    let stops: [Stop]
    /// For each step, the step whose screenshot stands for its screen (itself, unless the screen was seen before).
    let screenOf: [Int]
    let nodes: [Int]
    let slot: [Int: Int]
    let members: [Int: [Int]]
    let sizes: [CGSize]
    let widths: [CGFloat]
    let zoom: Double
    let drag: (image: String, by: CGSize)?

    var height: CGFloat { 440 * zoom }
    var gap: CGFloat { 76 * zoom }

    /// `signatures` and `pictures` are those of each screenshot, by its file name; one that is not loaded counts as a
    /// plain iPhone screen.
    init(
        _ cards: [FlowMap.Card], signatures: [String: [UInt8]], pictures: [String: CGSize], distinct: Bool, zoom: Double,
        drag: (image: String, by: CGSize)? = nil
    ) {
        stops = FlowMap.condensed(cards)
        let images = stops.map(\.card.shot.image)
        screenOf = distinct ? FlowMap.groups(images.map { signatures[$0] }) : Array(images.indices)
        nodes = Array(Set(screenOf)).sorted()
        slot = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1, $0) })
        members = Dictionary(grouping: Array(images.indices), by: { [screenOf] in screenOf[$0] })
        sizes = images.map { pictures[$0] ?? CGSize(width: 402, height: 874) }
        let height = 440 * zoom
        widths = sizes.map { $0.height > 0 ? height * $0.width / $0.height : height * 0.46 }
        self.zoom = zoom
        self.drag = drag
    }

    func shot(_ index: Int) -> FlowMap.Shot { stops[index].card.shot }

    /// Top-left corner of a screen's card, before the lift: where it was left, else its place in the row; plus
    /// the drag in course.
    func origin(_ node: Int, moved: CGSize? = nil) -> CGPoint {
        let place = slot[node] ?? 0
        let row = nodes[..<place].map { widths[$0] }.reduce(0, +) + CGFloat(place) * gap
        let by = moved ?? (drag?.image == shot(node).image ? drag?.by : nil) ?? .zero
        return CGPoint(
            x: max((shot(node).px.map { $0 * zoom } ?? row) + by.width, 0), y: max((shot(node).py ?? 0) * zoom + by.height, 0))
    }

    /// The screenshot's rectangle on the board.
    func screen(_ node: Int) -> CGRect {
        let origin = origin(node)
        return CGRect(x: origin.x, y: origin.y + Self.lift + Self.header, width: widths[node], height: height)
    }

    /// Where a step touched its screen, on the board; nil for a step that is not a tap.
    func touch(_ index: Int) -> CGPoint? {
        let node = screenOf[index]
        guard let x = shot(index).x, let y = shot(index).y, sizes[node].width > 0, sizes[node].height > 0 else { return nil }
        let rect = screen(node)
        return CGPoint(x: rect.minX + x / sizes[node].width * rect.width, y: rect.minY + y / sizes[node].height * rect.height)
    }

    /// The steps that lead from one screen to another, and for those whose straight way crosses a third screen,
    /// the lane above the screens they take instead.
    var edges: [(step: Int, lane: Int?)] {
        var lanes = 0
        return stops.indices.dropLast().compactMap { index in
            let (from, to) = (screenOf[index], screenOf[index + 1])
            guard from != to else { return nil }
            let start = touch(index) ?? CGPoint(x: screen(from).midX, y: screen(from).midY)
            let end = CGPoint(x: screen(to).midX, y: screen(to).midY)
            let blocked = nodes.contains { other in
                guard other != from, other != to else { return false }
                let rect = screen(other).insetBy(dx: -6, dy: -6)
                return (1..<24).contains { step in
                    let part = CGFloat(step) / 24
                    return rect.contains(CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
                }
            }
            guard blocked else { return (index, nil) }
            lanes += 1
            return (index, (lanes - 1) % 5)
        }
    }

    /// The line of a step that changes screen, and whether it starts at a touch.
    func line(_ index: Int, lane: Int?) -> (path: Path, tapped: Bool) {
        let own = screen(screenOf[index])
        let target = screen(screenOf[index + 1])
        var path = Path()
        func head(at end: CGPoint, angle: CGFloat) {
            path.move(to: CGPoint(x: end.x - 9 * cos(angle - 0.5), y: end.y - 9 * sin(angle - 0.5)))
            path.addLine(to: end)
            path.addLine(to: CGPoint(x: end.x - 9 * cos(angle + 0.5), y: end.y - 9 * sin(angle + 0.5)))
        }
        if let lane {
            // Around: up from the touch, along a lane above every screen, and down into the target's top.
            let top = (nodes.map { screen($0).minY }.min() ?? 0) - Self.header - 12 - CGFloat(lane) * 11
            let start = touch(index) ?? CGPoint(x: own.midX, y: own.minY)
            let end = CGPoint(x: target.maxX - 18 - CGFloat(lane) * 12, y: target.minY - 5)
            path.move(to: start)
            path.addArc(tangent1End: CGPoint(x: start.x, y: top), tangent2End: CGPoint(x: end.x, y: top), radius: 12)
            path.addArc(tangent1End: CGPoint(x: end.x, y: top), tangent2End: end, radius: 12)
            path.addLine(to: end)
            head(at: end, angle: .pi / 2)
            return (path, touch(index) != nil)
        }
        // The way there and the way back keep to their own side, or they would be one line.
        let side: CGFloat = target.midX < own.midX ? 26 : -26
        let start =
            touch(index)
            ?? (target.midX > own.maxX
                ? CGPoint(x: own.maxX, y: own.midY + side)
                : target.midX < own.minX
                    ? CGPoint(x: own.minX, y: own.midY + side)
                    : CGPoint(x: own.midX + side, y: target.midY > own.midY ? own.maxY : own.minY))
        let link = FlowMap.link(from: start, to: target.offsetBy(dx: 0, dy: side))
        path.move(to: start)
        path.addCurve(to: link.end, control1: link.control1, control2: link.control2)
        head(at: link.end, angle: atan2(link.end.y - link.control2.y, link.end.x - link.control2.x))
        return (path, touch(index) != nil)
    }
}

/// What the board, the details column and the copied report call each screen and step: one place, so they agree.
extension PanelModel {
    /// What is known of a step: its own screenshot's detail, plus what the swipes folded into it found.
    func boardDetail(of stop: FlowBoardLayout.Stop) -> FlowMap.Detail? {
        FlowMap.merged(stop.images) { flowDetails[$0] }
    }

    /// A screen's name by the rule everything shares (`FlowMap.screenName`); with none, its place in the flow.
    func boardName(_ node: Int, in layout: FlowBoardLayout) -> String {
        ownBoardName(node, in: layout) ?? String(format: L("flows.screen_n"), (layout.slot[node] ?? 0) + 1)
    }

    func ownBoardName(_ node: Int, in layout: FlowBoardLayout) -> String? {
        FlowMap.screenName(
            written: boardNameLine(node, in: layout).flatMap { Flow.screens(flowText)[$0] },
            detail: flowDetails[layout.shot(node).image])
    }

    /// The line a name written for this screen sits above: that of a step done on it that has one, else of its
    /// first step (`Flow.endLine` for the screen the flow ends on).
    func boardNameLine(_ node: Int, in layout: FlowBoardLayout) -> Int? {
        let lines = (layout.members[node] ?? []).map { layout.stops[$0].card.line ?? Flow.endLine }
        let named = Flow.screens(flowText)
        return lines.first { named[$0] != nil } ?? lines.first
    }

    func automaticBoardName(_ node: Int, in layout: FlowBoardLayout) -> String {
        FlowMap.screenName(written: nil, detail: flowDetails[layout.shot(node).image])
            ?? String(format: L("flows.screen_n"), (layout.slot[node] ?? 0) + 1)
    }

    func boardTitle(_ index: Int, in layout: FlowBoardLayout) -> String {
        let stop = layout.stops[index]
        return stop.card.line == nil
            ? L("flows.map_end")
            : stop.swipes > 1
                ? String(format: L("flows.scrolls"), stop.swipes) : stop.card.shot.text.replacingOccurrences(of: "--label ", with: "")
    }
}
