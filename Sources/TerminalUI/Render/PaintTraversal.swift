/// What painting one frame produces.
struct PaintOutput {
    var buffer: CellBuffer
    var interaction: InteractionSnapshot
}

extension ViewGraph {
    /// Paints every placed node into a fresh buffer and gathers the input targets on the way.
    func paint(size: TerminalSize) -> PaintOutput {
        var painter = Painter(size: size, focused: focusedNode)
        if let root {
            paint(root, in: &painter)
        }
        return PaintOutput(buffer: painter.result, interaction: painter.interaction.snapshot)
    }

    /// The node tree as indented text: type, identity, frame, and the element's own summary. State values
    /// are never printed.
    func debugDump() -> String {
        var lines: [String] = []
        if let root {
            dump(root, depth: 0, into: &lines)
        }
        return lines.joined(separator: "\n")
    }

    private func paint(_ node: ViewNode, in painter: inout Painter) {
        guard let element = node.element else {
            paintTransparent(node, in: &painter)
            return
        }
        guard node.layout.isPlaced else { return }
        let outerOrigin = painter.origin
        let outerClip = painter.clip
        painter.origin = outerOrigin.offset(by: node.layout.frame.origin)
        let frame = TerminalRect(origin: painter.origin, size: node.layout.frame.size)
        let visible = frame.intersection(outerClip)
        if element.clipsContent {
            painter.clip = visible
        }
        let scope = painter.interaction.enter(node, frame: frame, visible: visible)
        if !visible.isEmpty {
            element.paint(node: node, graph: self, in: &painter)
        }
        for child in node.children {
            paint(child, in: &painter)
        }
        if !visible.isEmpty {
            element.paintOverlay(node: node, in: &painter)
        }
        painter.interaction.leave(scope)
        painter.origin = outerOrigin
        painter.clip = outerClip
    }

    /// A transparent node has no frame of its own. Its input target covers the layout nodes below it.
    private func paintTransparent(_ node: ViewNode, in painter: inout Painter) {
        var scope = InteractionCollector.Scope()
        if node.interaction != nil {
            let frames = layoutNodes(under: node).filter(\.layout.isPlaced).map(\.layout.frame)
            let frame = frames.reduce(TerminalRect.zero) { $0.union($1) }.offset(by: painter.origin)
            scope = painter.interaction.enter(node, frame: frame, visible: frame.intersection(painter.clip))
        }
        for child in node.children {
            paint(child, in: &painter)
        }
        painter.interaction.leave(scope)
    }

    private func dump(_ node: ViewNode, depth: Int, into lines: inout [String]) {
        var line = String(repeating: "  ", count: depth) + "\(node.typeName) \(node.id)"
        if let element = node.element {
            let frame = node.layout.frame
            line += node.layout.isPlaced
                ? " (\(frame.minX), \(frame.minY), \(frame.width)x\(frame.height))"
                : " unplaced"
            if let summary = element.debugSummary(node: node) {
                line += " \(summary)"
            }
        }
        lines.append(line)
        for child in node.children {
            dump(child, depth: depth + 1, into: &lines)
        }
    }
}
