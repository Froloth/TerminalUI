/// A type that sizes and positions the subviews of a container, in whole terminal cells.
public protocol Layout: Sendable {
    associatedtype Cache = Void
    typealias Subviews = LayoutSubviews

    func makeCache(subviews: Subviews) -> Cache
    func updateCache(_ cache: inout Cache, subviews: Subviews)
    /// The size the container needs for `proposal`. Must not change any state.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> TerminalSize
    /// Places every subview. `bounds` is the container in its own coordinate space.
    func placeSubviews(in bounds: TerminalRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache)
}

extension Layout {
    public func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = makeCache(subviews: subviews)
    }

    /// Builds a container view that arranges `content` with this layout.
    public func callAsFunction<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        LayoutView(layout: self, content: content())
    }
}

extension Layout where Cache == Void {
    public func makeCache(subviews _: Subviews) {}
}

/// A key for a value a view passes to its container's layout.
public protocol LayoutValueKey {
    associatedtype Value: Sendable
    static var defaultValue: Value { get }
}

/// A proxy for one subview of a layout container.
public struct LayoutSubview {
    let node: ViewNode
    let graph: ViewGraph

    /// The subview's layout priority. It reaches the container through padding, borders, and styling.
    public var priority: Double {
        graph.trait(of: node) { $0.layoutPriority } ?? 0
    }

    public subscript<Key: LayoutValueKey>(key: Key.Type) -> Key.Value {
        let stored = graph.trait(of: node) { $0.layoutValues[ObjectIdentifier(key)] }
        return stored as? Key.Value ?? Key.defaultValue
    }

    public func sizeThatFits(_ proposal: ProposedViewSize) -> TerminalSize {
        graph.measure(node, proposal)
    }

    public func dimensions(in proposal: ProposedViewSize) -> TerminalSize {
        graph.measure(node, proposal)
    }

    /// Places the subview so that `anchor` of its frame is at `position` in the container's space.
    public func place(at position: TerminalPoint, anchor: UnitPoint = .topLeading, proposal: ProposedViewSize) {
        let size = graph.measure(node, proposal)
        let origin = TerminalPoint(
            x: position.x - Int((Double(size.width) * anchor.x).rounded(.down)),
            y: position.y - Int((Double(size.height) * anchor.y).rounded(.down))
        )
        graph.place(node, at: origin, proposal: proposal)
    }

    var frame: TerminalRect { node.layout.frame }
}

/// The subviews of a layout container, in order.
public struct LayoutSubviews: RandomAccessCollection {
    let nodes: [ViewNode]
    let graph: ViewGraph

    public var startIndex: Int { 0 }
    public var endIndex: Int { nodes.count }

    public subscript(position: Int) -> LayoutSubview {
        LayoutSubview(node: nodes[position], graph: graph)
    }
}

/// A container that arranges its content with a `Layout`.
struct LayoutView<Engine: Layout, Content: View>: View, PrimitiveView {
    typealias Body = Never

    let layout: Engine
    let content: Content
    var axis: Axis?

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = LayoutElement(layout: layout)
        if node.environment.builtins.layoutAxis != axis {
            let direction = axis
            node.deriveChildEnvironment("layoutAxis", value: direction) { $0.builtins.layoutAxis = direction }
        }
        return [ChildSpec(view: content)]
    }
}

struct LayoutPrioritySetting: TraitSetting {
    let value: Double

    func apply(to traits: inout ViewTraits) {
        traits.layoutPriority = value
    }
}

struct LayoutValueSetting<Key: LayoutValueKey>: TraitSetting {
    let value: Key.Value

    func apply(to traits: inout ViewTraits) {
        traits.layoutValues[ObjectIdentifier(Key.self)] = value
    }
}

extension View {
    /// Raises or lowers the order in which a stack gives this view space. Higher values are served first.
    public func layoutPriority(_ value: Double) -> some View {
        TraitWriter(content: self, setting: LayoutPrioritySetting(value: value))
    }

    public func layoutValue<Key: LayoutValueKey>(key _: Key.Type, value: Key.Value) -> some View {
        TraitWriter(content: self, setting: LayoutValueSetting<Key>(value: value))
    }
}
