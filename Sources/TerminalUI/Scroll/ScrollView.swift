/// Scroll position of a scroll view. Written only while the scroll view places its content.
final class ScrollState {
    let controller: ScrollController
    var offset = TerminalPoint.zero
    /// Whether the view follows the end of its content. `nil` until the first placement.
    var isPinned: Bool?
    var report = ScrollOffsetReport()

    init(controller: ScrollController) {
        self.controller = controller
    }
}

extension ViewGraph {
    /// The scroll inbox of `node`, created once and registered with the enclosing `ScrollViewReader`.
    func scrollController(for node: ViewNode, existing: ScrollController?) -> ScrollController {
        let controller = existing ?? ScrollController(node: node.id, store: store)
        if let registry = node.environment.builtins.scrollRegistry {
            registry.register(controller)
            if existing == nil {
                let id = node.id
                node.unmountHooks.append { registry.unregister(id) }
            }
        }
        var interaction = NodeInteraction()
        interaction.scroll = controller
        node.interaction = interaction
        return controller
    }
}

/// A view that scrolls its content. A vertical scroll view whose content is a `LazyVStack` of a `ForEach`
/// realizes rows lazily, like `List`.
public struct ScrollView<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let axes: Axis.Set
    let content: Content

    public init(_ axes: Axis.Set = .vertical, @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.content = content()
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        if axes == .vertical, let source = (content as? any LazyStackContent)?.rowSource {
            return LazyListSupport.resolve(node, in: graph, source: source)
        }
        let existing = node.storage as? ScrollState
        let state = existing ?? ScrollState(controller: graph.scrollController(for: node, existing: nil))
        if existing != nil {
            _ = graph.scrollController(for: node, existing: state.controller)
        }
        node.storage = state
        state.report.action = node.claimScrollOffsetAction()
        let builtins = node.environment.builtins
        node.element = ScrollElement(axes: axes, followsEnd: builtins.defaultScrollAnchor?.y == 1, state: state)
        let direction: Axis = axes == .horizontal ? .horizontal : .vertical
        node.deriveChildEnvironment("layoutAxis", value: direction) { $0.builtins.layoutAxis = direction }
        return [ChildSpec(view: content)]
    }
}

struct ScrollElement: NodeElement {
    let axes: Axis.Set
    /// Start at the end of the content and stay there while content is appended.
    let followsEnd: Bool
    let state: ScrollState

    private struct Pass {
        let viewport: TerminalSize
        let node: ViewNode
        let graph: ViewGraph
    }

    var clipsContent: Bool { true }

    /// Offers the content no limit along the scroll axes and the proposal along the others. Reads no
    /// scroll state and changes none.
    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let content = group(node, graph).sizeThatFits(contentProposal(proposal))
        return TerminalSize(width: proposal.width ?? content.width, height: proposal.height ?? content.height)
    }

    /// The only place scroll state changes: pending motions are applied, the offset is limited to the
    /// content, and the result is committed.
    func placeChildren(in size: TerminalSize, proposal _: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let group = group(node, graph)
        let proposal = contentProposal(ProposedViewSize(size))
        let content = group.sizeThatFits(proposal)
        let limit = TerminalPoint(x: max(0, content.width - size.width), y: max(0, content.height - size.height))
        var offset = state.offset
        var isPinned = state.isPinned ?? followsEnd
        let motions = state.controller.drain()
        if !motions.isEmpty {
            group.place(at: TerminalPoint(x: -offset.x, y: -offset.y), proposal: proposal)
            isPinned = false
            let pass = Pass(viewport: size, node: node, graph: graph)
            for motion in motions {
                offset = motion == .toEnd ? limit : apply(motion, to: offset, in: pass)
            }
        }
        if isPinned { offset.y = limit.y }
        offset = TerminalPoint(x: min(max(0, offset.x), limit.x), y: min(max(0, offset.y), limit.y))
        state.offset = offset
        state.isPinned = followsEnd && offset.y >= limit.y
        state.report.settle(offset.y, node: node, graph: graph)
        group.place(at: TerminalPoint(x: -offset.x, y: -offset.y), proposal: proposal)
    }

    private func group(_ node: ViewNode, _ graph: ViewGraph) -> SubviewGroup {
        SubviewGroup(subviews: graph.subviews(of: node))
    }

    private func contentProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(
            width: axes.contains(.horizontal) ? nil : proposal.width,
            height: axes.contains(.vertical) ? nil : proposal.height
        )
    }

    private func apply(_ motion: ScrollMotion, to offset: TerminalPoint, in pass: Pass) -> TerminalPoint {
        switch motion {
        case .lines(let count): TerminalPoint(x: offset.x, y: offset.y + count)
        case .columns(let count): TerminalPoint(x: offset.x + count, y: offset.y)
        case .pages(let count): TerminalPoint(x: offset.x, y: offset.y + count * max(1, pass.viewport.height))
        case .toStart: .zero
        case .toEnd: offset
        case .reveal(let rect): Self.revealing(rect, offset: offset, viewport: pass.viewport)
        case let .toID(id, anchor): scrolled(to: id, anchor: anchor, offset: offset, in: pass)
        }
    }

    /// The offset that brings the view with identity `id` into the viewport.
    private func scrolled(to id: AnyID, anchor: UnitPoint?, offset: TerminalPoint, in pass: Pass) -> TerminalPoint {
        let found = pass.graph.frame(ofScrollID: id.hashable, under: pass.node, origin: .zero)
        guard let rect = found else { return offset }
        let viewport = pass.viewport
        guard let anchor else { return Self.revealing(rect, offset: offset, viewport: viewport) }
        let spareWidth = Double(max(0, viewport.width - rect.width))
        let spareHeight = Double(max(0, viewport.height - rect.height))
        return TerminalPoint(
            x: axes.contains(.horizontal) ? offset.x + rect.minX - Int(spareWidth * anchor.x) : offset.x,
            y: axes.contains(.vertical) ? offset.y + rect.minY - Int(spareHeight * anchor.y) : offset.y
        )
    }

    /// The smallest change of `offset` that makes `rect`, given in viewport coordinates, visible.
    private static func revealing(
        _ rect: TerminalRect, offset: TerminalPoint, viewport: TerminalSize
    ) -> TerminalPoint {
        var result = offset
        if rect.minY < 0 {
            result.y += rect.minY
        } else if rect.maxY > viewport.height {
            result.y += min(rect.minY, rect.maxY - viewport.height)
        }
        if rect.minX < 0 {
            result.x += rect.minX
        } else if rect.maxX > viewport.width {
            result.x += min(rect.minX, rect.maxX - viewport.width)
        }
        return result
    }
}

extension ViewGraph {
    /// The frame of the view marked with `id(_:)`, in the coordinate space of `node`.
    func frame(ofScrollID id: AnyHashable, under node: ViewNode, origin: TerminalPoint) -> TerminalRect? {
        for child in node.children {
            let childOrigin = child.element == nil ? origin : origin.offset(by: child.layout.frame.origin)
            if child.traits.scrollID == id {
                let frames = layoutNodes(under: child).filter(\.layout.isPlaced).map(\.layout.frame)
                let union = frames.reduce(TerminalRect.zero) { $0.union($1) }
                return child.element == nil ? union.offset(by: origin) : child.layout.frame.offset(by: origin)
            }
            if child.element != nil, !child.layout.isPlaced { continue }
            if let found = frame(ofScrollID: id, under: child, origin: childOrigin) { return found }
        }
        return nil
    }
}
