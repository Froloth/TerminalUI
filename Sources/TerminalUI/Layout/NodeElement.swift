/// Layout and paint behavior of a graph node.
protocol NodeElement {
    /// When true, descendants are painted only inside this node's frame.
    var clipsContent: Bool { get }

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize
    /// Places the layout children in the node's own coordinate space, origin at the top-left corner.
    func placeChildren(in size: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph)
    /// Paints before the children.
    func paint(node: ViewNode, graph: ViewGraph, in painter: inout Painter)
    /// Paints after the children.
    func paintOverlay(node: ViewNode, in painter: inout Painter)
    /// The child whose layout priority and layout values also apply to this node. Unary modifiers name
    /// their content, so those traits reach the container through them.
    func traitChild(of node: ViewNode, graph: ViewGraph) -> ViewNode?
    /// A one-line description for debug dumps. Must never contain secrets.
    func debugSummary(node: ViewNode) -> String?
}

extension NodeElement {
    var clipsContent: Bool { false }

    func placeChildren(in _: TerminalSize, proposal _: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) {}

    func paint(node _: ViewNode, graph _: ViewGraph, in _: inout Painter) {}

    func paintOverlay(node _: ViewNode, in _: inout Painter) {}

    func traitChild(of _: ViewNode, graph _: ViewGraph) -> ViewNode? { nil }

    func debugSummary(node _: ViewNode) -> String? { nil }
}

/// A modifier element with one content view.
protocol UnaryElement: NodeElement, Sendable {}

extension UnaryElement {
    func traitChild(of node: ViewNode, graph: ViewGraph) -> ViewNode? {
        let children = graph.layoutChildren(of: node)
        return children.count == 1 ? children[0] : nil
    }

    func group(_ node: ViewNode, _ graph: ViewGraph) -> SubviewGroup {
        SubviewGroup(subviews: graph.subviews(of: node))
    }
}

/// Applies a unary element to its content.
struct UnaryView<Content: View, Element: UnaryElement>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let element: Element

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = element
        return [ChildSpec(view: content)]
    }
}

/// The layout children of a unary container, treated as one view. Several children stack vertically.
struct SubviewGroup {
    let subviews: LayoutSubviews

    private var stack: StackSolver {
        StackSolver(axis: .vertical, spacing: 0)
    }

    var isEmpty: Bool { subviews.isEmpty }

    func sizeThatFits(_ proposal: ProposedViewSize) -> TerminalSize {
        if subviews.count == 1 { return subviews[0].sizeThatFits(proposal) }
        return stack.solve(proposal: proposal, subviews: subviews).total
    }

    func place(at origin: TerminalPoint, proposal: ProposedViewSize) {
        if subviews.count == 1 {
            subviews[0].place(at: origin, proposal: proposal)
            return
        }
        let solution = stack.solve(proposal: proposal, subviews: subviews)
        let bounds = TerminalRect(origin: origin, size: solution.total)
        stack.place(solution, in: bounds, alignment: .topLeading, subviews: subviews)
    }

    /// Places the group inside `bounds` at `alignment` and returns the size it took.
    @discardableResult
    func place(in bounds: TerminalRect, alignment: Alignment, proposal: ProposedViewSize) -> TerminalSize {
        let size = sizeThatFits(proposal)
        place(at: alignment.origin(in: bounds, for: size), proposal: proposal)
        return size
    }
}

/// Bridges a public `Layout` to a graph node.
struct LayoutElement<Engine: Layout>: NodeElement {
    let layout: Engine

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let subviews = graph.subviews(of: node)
        var cache = cache(for: node, subviews: subviews)
        let size = layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
        node.layout.cache = cache
        return TerminalSize(width: LayoutMath.clamp(size.width), height: LayoutMath.clamp(size.height))
    }

    func placeChildren(in size: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let subviews = graph.subviews(of: node)
        var cache = cache(for: node, subviews: subviews)
        let bounds = TerminalRect(origin: .zero, size: size)
        layout.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
        node.layout.cache = cache
    }

    private func cache(for node: ViewNode, subviews: LayoutSubviews) -> Engine.Cache {
        guard var cache = node.layout.cache as? Engine.Cache else {
            node.layout.cacheIsStale = false
            return layout.makeCache(subviews: subviews)
        }
        if node.layout.cacheIsStale {
            layout.updateCache(&cache, subviews: subviews)
            node.layout.cacheIsStale = false
        }
        return cache
    }
}

/// The root of a scene: fills the terminal and pins its content to the top-left corner.
struct RootView: View, PrimitiveView {
    typealias Body = Never

    let content: AnyView

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = RootElement()
        return [ChildSpec(view: content)]
    }
}

struct RootElement: NodeElement {
    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    func placeChildren(in size: TerminalSize, proposal _: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let group = SubviewGroup(subviews: graph.subviews(of: node))
        group.place(at: .zero, proposal: ProposedViewSize(size))
    }
}
