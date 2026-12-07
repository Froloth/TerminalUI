/// Insets the content by a number of cells.
struct PaddingElement: UnaryElement {
    let insets: EdgeInsets

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        group(node, graph).sizeThatFits(proposal.inset(by: insets)).expanded(by: insets)
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let origin = TerminalPoint(x: insets.leading, y: insets.top)
        group(node, graph).place(at: origin, proposal: proposal.inset(by: insets))
    }
}

/// The line set a border is drawn with.
public enum BorderStyle: String, Sendable, Hashable, CaseIterable {
    case rounded
    case single
    case double
    case heavy

    /// Corners clockwise from the top-left, then the horizontal and the vertical line.
    var glyphs: [String] {
        switch self {
        case .rounded: ["╭", "╮", "╯", "╰", "─", "│"]
        case .single: ["┌", "┐", "┘", "└", "─", "│"]
        case .double: ["╔", "╗", "╝", "╚", "═", "║"]
        case .heavy: ["┏", "┓", "┛", "┗", "━", "┃"]
        }
    }
}

/// Draws a box around the content, one cell thick, with an optional title in the top edge.
struct BorderElement: UnaryElement {
    static let insets = EdgeInsets(.all, 1)

    let border: BorderStyle
    let title: String?
    let color: Color?

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        group(node, graph).sizeThatFits(proposal.inset(by: Self.insets)).expanded(by: Self.insets)
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        group(node, graph).place(at: TerminalPoint(x: 1, y: 1), proposal: proposal.inset(by: Self.insets))
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        let size = node.layout.frame.size
        guard size.width >= 2, size.height >= 2 else { return }
        var style = CellStyle(node.environment)
        if let color { style.foreground = color }
        let glyphs = border.glyphs
        let right = size.width - 1
        let bottom = size.height - 1
        painter.fill(TerminalRect(x: 1, y: 0, width: right - 1, height: 1), grapheme: glyphs[4], style: style)
        painter.fill(TerminalRect(x: 1, y: bottom, width: right - 1, height: 1), grapheme: glyphs[4], style: style)
        painter.fill(TerminalRect(x: 0, y: 1, width: 1, height: bottom - 1), grapheme: glyphs[5], style: style)
        painter.fill(TerminalRect(x: right, y: 1, width: 1, height: bottom - 1), grapheme: glyphs[5], style: style)
        painter.put(glyphs[0], width: 1, x: 0, y: 0, style: style)
        painter.put(glyphs[1], width: 1, x: right, y: 0, style: style)
        painter.put(glyphs[2], width: 1, x: right, y: bottom, style: style)
        painter.put(glyphs[3], width: 1, x: 0, y: bottom, style: style)
        if let title, size.width > 6 {
            painter.write(" \(title) ", x: 2, y: 0, style: style, maxCols: size.width - 4)
        }
    }

    func debugSummary(node _: ViewNode) -> String? {
        title.map { "title \"\($0)\"" }
    }
}

/// Restricts drawing of the content to the node's frame.
struct ClipElement: UnaryElement {
    var clipsContent: Bool { true }

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        group(node, graph).sizeThatFits(proposal)
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        group(node, graph).place(at: .zero, proposal: proposal)
    }
}

/// Content with a second view behind it or in front of it. The content alone decides the size.
struct LayeredElement: NodeElement {
    let alignment: Alignment
    /// Position of the content among the node's two children. The other child is the layer.
    let contentIndex: Int

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        content(node, graph).sizeThatFits(proposal)
    }

    func placeChildren(in size: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        content(node, graph).place(at: .zero, proposal: proposal)
        guard node.children.count == 2 else { return }
        let layer = SubviewGroup(subviews: graph.subviews(under: node.children[1 - contentIndex]))
        layer.place(in: TerminalRect(origin: .zero, size: size), alignment: alignment, proposal: ProposedViewSize(size))
    }

    func traitChild(of node: ViewNode, graph: ViewGraph) -> ViewNode? {
        guard node.children.indices.contains(contentIndex) else { return nil }
        let nodes = graph.layoutNodes(under: node.children[contentIndex])
        return nodes.count == 1 ? nodes[0] : nil
    }

    private func content(_ node: ViewNode, _ graph: ViewGraph) -> SubviewGroup {
        guard node.children.indices.contains(contentIndex) else {
            return SubviewGroup(subviews: LayoutSubviews(nodes: [], graph: graph))
        }
        return SubviewGroup(subviews: graph.subviews(under: node.children[contentIndex]))
    }
}

struct LayeredView<Content: View, Layer: View>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let layer: Layer
    let alignment: Alignment
    let isOverlay: Bool

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = LayeredElement(alignment: alignment, contentIndex: isOverlay ? 0 : 1)
        return isOverlay
            ? [ChildSpec(view: content, slot: 0), ChildSpec(view: layer, slot: 1)]
            : [ChildSpec(view: layer, slot: 1), ChildSpec(view: content, slot: 0)]
    }
}

extension Color: View, PrimitiveView {
    public typealias Body = Never

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = ColorElement(color: self)
        return []
    }
}

/// Fills all the space it is offered with a background color.
struct ColorElement: NodeElement {
    let color: Color

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        proposal.replacingUnspecifiedDimensions(by: TerminalSize(width: 1, height: 1))
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        let bounds = TerminalRect(origin: .zero, size: node.layout.frame.size)
        painter.fill(bounds, style: CellStyle(background: color))
    }
}

extension View {
    /// Adds one cell of padding on every edge, or `length` cells.
    public func padding(_ length: Int = 1) -> some View {
        UnaryView(content: self, element: PaddingElement(insets: EdgeInsets(.all, length)))
    }

    public func padding(_ edges: Edge.Set, _ length: Int = 1) -> some View {
        UnaryView(content: self, element: PaddingElement(insets: EdgeInsets(edges, length)))
    }

    public func padding(_ insets: EdgeInsets) -> some View {
        UnaryView(content: self, element: PaddingElement(insets: insets))
    }

    /// Draws a box one cell thick around this view.
    public func border(_ style: BorderStyle = .single, title: String? = nil, color: Color? = nil) -> some View {
        UnaryView(content: self, element: BorderElement(border: style, title: title, color: color))
    }

    /// Hides whatever this view draws outside its frame.
    public func clipped() -> some View {
        UnaryView(content: self, element: ClipElement())
    }

    /// Draws `background` behind this view, sized to this view.
    public func background<Background: View>(
        _ background: Background, alignment: Alignment = .center
    ) -> some View {
        LayeredView(content: self, layer: background, alignment: alignment, isOverlay: false)
    }

    public func background<Background: View>(
        alignment: Alignment = .center, @ViewBuilder content: () -> Background
    ) -> some View {
        LayeredView(content: self, layer: content(), alignment: alignment, isOverlay: false)
    }

    /// Draws `overlay` in front of this view, sized to this view.
    public func overlay<Overlay: View>(_ overlay: Overlay, alignment: Alignment = .center) -> some View {
        LayeredView(content: self, layer: overlay, alignment: alignment, isOverlay: true)
    }

    public func overlay<Overlay: View>(
        alignment: Alignment = .center, @ViewBuilder content: () -> Overlay
    ) -> some View {
        LayeredView(content: self, layer: content(), alignment: alignment, isOverlay: true)
    }
}
