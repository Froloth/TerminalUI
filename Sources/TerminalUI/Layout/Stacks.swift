/// Arranges subviews in a column.
public struct VStackLayout: Layout {
    public var alignment: HorizontalAlignment
    public var spacing: Int

    public init(alignment: HorizontalAlignment = .center, spacing: Int? = nil) {
        self.alignment = alignment
        self.spacing = max(0, spacing ?? 0)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> TerminalSize {
        StackSolver(axis: .vertical, spacing: spacing).solve(proposal: proposal, subviews: subviews).total
    }

    public func placeSubviews(
        in bounds: TerminalRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void
    ) {
        let solver = StackSolver(axis: .vertical, spacing: spacing)
        let solution = solver.solve(proposal: proposal, subviews: subviews)
        solver.place(
            solution, in: bounds, alignment: Alignment(horizontal: alignment, vertical: .top), subviews: subviews
        )
    }
}

/// Arranges subviews in a row.
public struct HStackLayout: Layout {
    public var alignment: VerticalAlignment
    public var spacing: Int

    public init(alignment: VerticalAlignment = .center, spacing: Int? = nil) {
        self.alignment = alignment
        self.spacing = max(0, spacing ?? 1)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> TerminalSize {
        StackSolver(axis: .horizontal, spacing: spacing).solve(proposal: proposal, subviews: subviews).total
    }

    public func placeSubviews(
        in bounds: TerminalRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void
    ) {
        let solver = StackSolver(axis: .horizontal, spacing: spacing)
        let solution = solver.solve(proposal: proposal, subviews: subviews)
        solver.place(
            solution, in: bounds, alignment: Alignment(horizontal: .leading, vertical: alignment), subviews: subviews
        )
    }
}

/// Overlays subviews, aligning them inside the largest one.
public struct ZStackLayout: Layout {
    public var alignment: Alignment

    public init(alignment: Alignment = .center) {
        self.alignment = alignment
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void) -> TerminalSize {
        var size = TerminalSize.zero
        for subview in subviews {
            let fitted = subview.sizeThatFits(proposal)
            size = TerminalSize(width: max(size.width, fitted.width), height: max(size.height, fitted.height))
        }
        return size
    }

    public func placeSubviews(
        in bounds: TerminalRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout Void
    ) {
        for subview in subviews {
            let size = subview.sizeThatFits(proposal)
            subview.place(at: alignment.origin(in: bounds, for: size), proposal: proposal)
        }
    }
}

/// A column of views. The default spacing is zero rows.
public struct VStack<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    private let layout: VStackLayout
    private let content: Content

    public init(alignment: HorizontalAlignment = .center, spacing: Int? = nil, @ViewBuilder content: () -> Content) {
        self.layout = VStackLayout(alignment: alignment, spacing: spacing)
        self.content = content()
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        LayoutView(layout: layout, content: content, axis: .vertical).resolve(node, in: graph)
    }
}

/// A row of views. The default spacing is one column.
public struct HStack<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    private let layout: HStackLayout
    private let content: Content

    public init(alignment: VerticalAlignment = .center, spacing: Int? = nil, @ViewBuilder content: () -> Content) {
        self.layout = HStackLayout(alignment: alignment, spacing: spacing)
        self.content = content()
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        LayoutView(layout: layout, content: content, axis: .horizontal).resolve(node, in: graph)
    }
}

/// Views drawn on top of each other, later ones above earlier ones.
public struct ZStack<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    private let layout: ZStackLayout
    private let content: Content

    public init(alignment: Alignment = .center, @ViewBuilder content: () -> Content) {
        self.layout = ZStackLayout(alignment: alignment)
        self.content = content()
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        LayoutView(layout: layout, content: content, axis: nil).resolve(node, in: graph)
    }
}

/// Flexible empty space. Inside a stack it expands along the stack's axis only.
public struct Spacer: View, PrimitiveView {
    public typealias Body = Never

    public var minLength: Int

    public init(minLength: Int = 0) {
        self.minLength = max(0, minLength)
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = SpacerElement(axis: node.environment.builtins.layoutAxis, minLength: minLength)
        return []
    }
}

struct SpacerElement: NodeElement {
    let axis: Axis?
    let minLength: Int

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        let width = max(minLength, proposal.width ?? minLength)
        let height = max(minLength, proposal.height ?? minLength)
        switch axis {
        case .horizontal: return TerminalSize(width: width, height: 0)
        case .vertical: return TerminalSize(width: 0, height: height)
        case nil: return TerminalSize(width: width, height: height)
        }
    }
}

/// A line that separates content: horizontal in a column, vertical in a row.
public struct Divider: View, PrimitiveView {
    public typealias Body = Never

    public init() {}

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let isVertical = node.environment.builtins.layoutAxis == .horizontal
        node.element = DividerElement(isVertical: isVertical, style: CellStyle(node.environment))
        return []
    }
}

struct DividerElement: NodeElement {
    let isVertical: Bool
    let style: CellStyle

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        isVertical
            ? TerminalSize(width: 1, height: proposal.height ?? 1)
            : TerminalSize(width: proposal.width ?? 1, height: 1)
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        let bounds = TerminalRect(origin: .zero, size: node.layout.frame.size)
        painter.fill(bounds, grapheme: isVertical ? "│" : "─", style: style)
    }
}
