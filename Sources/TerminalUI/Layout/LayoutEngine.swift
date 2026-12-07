/// Measurement, placement, and layout invalidation.
extension ViewGraph {
    /// Marks `node` and its ancestors as needing layout. Stops at the first ancestor that is already
    /// marked, because that ancestor's own ancestors were marked with it.
    func invalidateLayout(from node: ViewNode) {
        var current: ViewNode? = node
        while let target = current {
            if target === layoutBoundary {
                target.layout.flattened = nil
                target.layout.cacheIsStale = true
                return
            }
            if target.layout.isInvalid { return }
            target.layout.invalidate()
            current = target.parent
        }
    }

    /// The layout nodes a container arranges: its descendants through transparent nodes.
    func layoutChildren(of node: ViewNode) -> [ViewNode] {
        if let cached = node.layout.flattened { return cached }
        var result: [ViewNode] = []
        for child in node.children {
            collect(child, into: &result)
        }
        node.layout.flattened = result
        return result
    }

    /// The layout nodes found at or below one child of a container.
    func layoutNodes(under child: ViewNode) -> [ViewNode] {
        var result: [ViewNode] = []
        collect(child, into: &result)
        return result
    }

    func subviews(of node: ViewNode) -> LayoutSubviews {
        LayoutSubviews(nodes: layoutChildren(of: node), graph: self)
    }

    func subviews(under child: ViewNode) -> LayoutSubviews {
        LayoutSubviews(nodes: layoutNodes(under: child), graph: self)
    }

    /// The size of `node` for `proposal`, from the node's sixteen-entry cache when it is there.
    func measure(_ node: ViewNode, _ proposal: ProposedViewSize) -> TerminalSize {
        guard let element = node.element else { return .zero }
        node.layout.isInvalid = false
        if let cached = node.layout.sizes.value(for: proposal) { return cached }
        counters.layoutVisits += 1
        let size = element.sizeThatFits(proposal, node: node, graph: self)
        node.layout.sizes.insert(proposal, size)
        return size
    }

    /// Gives `node` its frame. A clean node that keeps its size and proposal is a relayout boundary: its
    /// subtree is not placed again.
    func place(_ node: ViewNode, at origin: TerminalPoint, proposal: ProposedViewSize) {
        guard let element = node.element else { return }
        let size = measure(node, proposal)
        let unchanged = node.layout.frame.size == size && node.layout.placedProposal == proposal
        node.layout.frame = TerminalRect(origin: origin, size: size)
        node.layout.isPlaced = true
        guard node.layout.needsPlacement || !unchanged else { return }
        node.layout.needsPlacement = false
        node.layout.placedProposal = proposal
        counters.layoutVisits += 1
        for child in layoutChildren(of: node) {
            child.layout.isPlaced = false
        }
        element.placeChildren(in: size, proposal: proposal, node: node, graph: self)
    }

    /// Lays out the whole tree when anything in it is marked or the terminal size changed.
    /// Shapes text through the layout cache and counts the misses.
    func shape(_ request: TextShapeRequest) -> ShapedText {
        let before = textCache.misses
        let shaped = textCache.shape(request)
        counters.shapedTexts += textCache.misses - before
        return shaped
    }

    /// Notes a shape the coming layout will need, so it can be prepared off the layout path.
    func requestShape(_ request: TextShapeRequest) {
        if !textCache.contains(request) {
            pendingShapes.append(request)
        }
    }

    func layout(size: TerminalSize) {
        guard let root else { return }
        let record = root.layout
        guard record.isInvalid || record.needsPlacement || record.frame.size != size else { return }
        place(root, at: .zero, proposal: ProposedViewSize(size))
        needsPaint = true
    }

    /// Reads a trait of a layout node. Transparent ancestors up to the container apply to it, and a unary
    /// modifier passes the question on to its single child.
    func trait<Value>(of node: ViewNode, _ read: (ViewTraits) -> Value?) -> Value? {
        if let value = read(node.traits) { return value }
        var ancestor = node.parent
        while let current = ancestor, current.element == nil {
            if let value = read(current.traits) { return value }
            ancestor = current.parent
        }
        guard let child = node.element?.traitChild(of: node, graph: self) else { return nil }
        return trait(of: child, read)
    }

    /// Runs `body` while `node` resolves children during its own placement.
    func resolvingLazily<Result>(in node: ViewNode, _ body: () -> Result) -> Result {
        let previous = layoutBoundary
        layoutBoundary = node
        defer { layoutBoundary = previous }
        return GraphContext.$activeNodeID.withValue(node.ownerID, operation: body)
    }

    private func collect(_ node: ViewNode, into result: inout [ViewNode]) {
        if node.element != nil {
            result.append(node)
            return
        }
        node.layout.isInvalid = false
        for child in node.children {
            collect(child, into: &result)
        }
    }
}
