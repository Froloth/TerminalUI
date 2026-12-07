/// Shows the first of its children whose ideal size fits the proposed size along the chosen axes. When
/// none fits, the last one is shown.
public struct ViewThatFits<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let axes: Axis.Set
    let content: Content

    public init(in axes: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.content = content()
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = ViewThatFitsElement(axes: axes)
        return [ChildSpec(view: content)]
    }
}

struct ViewThatFitsElement: NodeElement {
    let axes: Axis.Set

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        chosen(proposal, graph.subviews(of: node))?.sizeThatFits(proposal) ?? .zero
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        chosen(proposal, graph.subviews(of: node))?.place(at: .zero, proposal: proposal)
    }

    private func chosen(_ proposal: ProposedViewSize, _ subviews: LayoutSubviews) -> LayoutSubview? {
        subviews.first { fits($0.sizeThatFits(.unspecified), proposal) } ?? subviews.last
    }

    private func fits(_ ideal: TerminalSize, _ proposal: ProposedViewSize) -> Bool {
        let fitsWidth = !axes.contains(.horizontal) || ideal.width <= proposal.width ?? .infinity
        let fitsHeight = !axes.contains(.vertical) || ideal.height <= proposal.height ?? .infinity
        return fitsWidth && fitsHeight
    }
}

/// The size a `GeometryReader` gives its content.
public struct GeometryProxy: Sendable, Equatable {
    public let size: TerminalSize
}

/// Takes all the space it is offered and builds its content from that size. The content is pinned to the
/// top-left corner.
public struct GeometryReader<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let content: @Sendable (GeometryProxy) -> Content

    public init(@ViewBuilder content: @escaping @Sendable (GeometryProxy) -> Content) {
        self.content = content
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let state = node.storage as? GeometryState ?? GeometryState()
        node.storage = state
        let make = content
        node.element = GeometryElement(state: state) { make($0) }
        node.reusesChildren = state.size == nil
        return state.size.map { [ChildSpec(view: make(GeometryProxy(size: $0)))] } ?? []
    }
}

/// The size the content of a `GeometryReader` was last built for.
final class GeometryState {
    var size: TerminalSize?
}

struct GeometryElement: NodeElement {
    let state: GeometryState
    let make: (GeometryProxy) -> any View

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The size is known only here, so a new size builds the content again before it is placed.
    func placeChildren(in size: TerminalSize, proposal _: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        if state.size != size {
            state.size = size
            graph.resolvingLazily(in: node) {
                let view = graph.tracked(node) { make(GeometryProxy(size: size)) }
                graph.reconcile(node, [ChildSpec(view: view)])
            }
        }
        for subview in graph.subviews(of: node) {
            subview.place(at: .zero, proposal: ProposedViewSize(size))
        }
    }
}
