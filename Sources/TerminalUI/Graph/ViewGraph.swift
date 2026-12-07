import Observation

/// The persistent tree of view nodes behind one scene. Confined to the render pipeline actor.
///
/// A node is identified by its parent, structural slot, view type, and explicit identity. A view value that
/// resolves to the same key reuses the node and its state; any other key mounts a new node, and a node no
/// spec asks for is unmounted with its whole subtree.
final class ViewGraph {
    let store: GraphStore
    private(set) var root: ViewNode?
    private(set) var nodes: [NodeID: ViewNode] = [:]
    private var index: [NodeKey: ViewNode] = [:]
    private var released: [NodeID] = []
    private var effects: [LifecycleEffect] = []
    private var pass: UInt64 = 0
    private var stamp: UInt64 = 0

    var counters = FrameCounters()
    var textCache = TextLayoutCache()
    var pendingShapes: [TextShapeRequest] = []
    var context: EvaluationContext?
    var focusedNode: NodeID?
    var needsPaint = true
    /// A node that is resolving children while it is being placed. Invalidation stops there.
    var layoutBoundary: ViewNode?
    var observerNodes: Set<NodeID> = []

    init(store: GraphStore) {
        self.store = store
    }

    // MARK: - Entry points

    func mountRoot(_ view: any View, environment: EnvironmentValues) {
        let wrapped = RootView(content: AnyView(erasing: view))
        let key = NodeKey(parent: nil, slot: 0, type: ObjectIdentifier(RootView.self), explicitID: nil)
        let node = ViewNode(key: key, view: wrapped, parent: nil, environment: environment)
        root = node
        nodes[node.id] = node
        index[key] = node
        pass += 1
        GraphContext.$activeNodeID.withValue(nil) { resolve(node) }
    }

    /// Resolves the nodes whose state changed, parents first. A node an ancestor already resolved in this
    /// pass is skipped.
    func update(_ pending: GraphStore.Pending) {
        pass += 1
        for id in pending.layout {
            guard let node = nodes[id] else { continue }
            invalidateLayout(from: node)
            needsPaint = true
        }
        let dirty = pending.nodes.compactMap { nodes[$0] }
        for node in dirty.sorted(by: Self.isShallower) where node.isMounted && node.resolvedPass != pass {
            GraphContext.$activeNodeID.withValue(node.ownerID) { resolve(node) }
        }
    }

    func teardown() {
        if let root { unmount(root) }
        root = nil
    }

    func append(_ effect: LifecycleEffect) {
        effects.append(effect)
    }

    /// The lifecycle work gathered since the last call, ending with the release of unmounted nodes.
    func takeEffects() -> [LifecycleEffect] {
        var taken = effects
        effects = []
        if !released.isEmpty {
            taken.append(.release(released))
            released = []
        }
        return taken
    }

    func node(_ id: NodeID) -> ViewNode? {
        nodes[id]
    }

    // MARK: - Resolve

    /// Evaluates one node and reconciles its children. The caller has set `activeNodeID` to the node's owner.
    func resolve(_ node: ViewNode) {
        node.resolvedPass = pass
        counters.resolvedNodes += 1
        needsPaint = true
        invalidateLayout(from: node)
        node.resetDeclarations()
        if let primitive = node.view as? any PrimitiveView {
            let specs = tracked(node) { primitive.resolve(node, in: self) }
            finish(node, specs)
            return
        }
        prepareComposite(node)
        GraphContext.$activeNodeID.withValue(node.id) {
            let specs = tracked(node) { [ChildSpec(view: evaluateBody(of: node))] }
            finish(node, specs)
        }
    }

    /// Runs `body` as an evaluation of `node`: observable reads and state reads made inside register it.
    func tracked<Result>(_ node: ViewNode, _ body: () -> Result) -> Result {
        let graphStore = store
        let id = node.id
        let onChange: @Sendable () -> Void = { graphStore.markDirty(id) }
        let result = withObservationTracking(body, onChange: onChange)
        if let context {
            let reads = context.drainReads()
            if !reads.isEmpty || node.hasDependencies {
                graphStore.setDependencies(id, reads)
                node.hasDependencies = !reads.isEmpty
            }
        }
        return result
    }

    /// Replaces the children of `node` with the nodes `specs` describe, reusing nodes whose key is unchanged.
    func reconcile(_ node: ViewNode, _ specs: [ChildSpec]) {
        stamp += 1
        let current = stamp
        var next: [ViewNode] = []
        next.reserveCapacity(specs.count)
        for (offset, spec) in specs.enumerated() {
            next.append(child(for: spec, at: offset, under: node, stamp: current))
        }
        let removed = node.children.filter { $0.reconcileStamp != current }
        node.children = next
        for child in removed {
            unmount(child)
        }
    }

    /// Mounts or updates one child without touching its siblings. Lazy containers use it during placement.
    func ensureChild(_ spec: ChildSpec, under node: ViewNode) -> ViewNode {
        let key = key(for: spec, at: 0, under: node)
        if let existing = index[key] { return existing }
        let child = mount(spec, key: key, under: node)
        node.children.append(child)
        return child
    }

    func existingChild(_ spec: ChildSpec, under node: ViewNode) -> ViewNode? {
        index[key(for: spec, at: 0, under: node)]
    }

    /// Gives an existing child a new view value and resolves it.
    func refresh(_ child: ViewNode, view: any View, under node: ViewNode) {
        child.view = view
        child.environment = node.childEnvironment ?? node.environment
        resolve(child)
    }

    func removeChild(_ child: ViewNode, from node: ViewNode) {
        node.children.removeAll { $0 === child }
        unmount(child)
    }

    // MARK: - Private

    private static func isShallower(_ lhs: ViewNode, _ rhs: ViewNode) -> Bool {
        lhs.depth == rhs.depth ? lhs.id < rhs.id : lhs.depth < rhs.depth
    }

    private static func body(of view: some View) -> any View {
        view.body
    }

    private func finish(_ node: ViewNode, _ specs: [ChildSpec]) {
        if !node.reusesChildren {
            reconcile(node, specs)
        }
        node.isFresh = false
    }

    private func prepareComposite(_ node: ViewNode) {
        node.isComposite = true
        if node.isFresh {
            store.registerOwner(node.id, parent: node.ownerID)
        }
        let host = (node.view as? any BodyProvider)?.propertyHost ?? node.view
        DynamicPropertyInstaller.install(host, node: node.id, store: store, environment: node.environment)
    }

    private func evaluateBody(of node: ViewNode) -> any View {
        counters.evaluatedBodies += 1
        if let provider = node.view as? any BodyProvider {
            return provider.evaluateBody()
        }
        return Self.body(of: node.view)
    }

    private func key(for spec: ChildSpec, at offset: Int, under node: ViewNode) -> NodeKey {
        NodeKey(
            parent: node.id,
            slot: spec.slot ?? (spec.explicitID == nil ? offset : 0),
            type: ObjectIdentifier(type(of: spec.view)),
            explicitID: spec.explicitID
        )
    }

    private func child(for spec: ChildSpec, at offset: Int, under node: ViewNode, stamp: UInt64) -> ViewNode {
        var key = key(for: spec, at: offset, under: node)
        if let existing = index[key], existing.reconcileStamp == stamp {
            // Two children claim one identity. The later one is keyed by position instead.
            key.slot = -(offset + 1)
        }
        guard let existing = index[key] else {
            let child = mount(spec, key: key, under: node)
            child.reconcileStamp = stamp
            return child
        }
        existing.reconcileStamp = stamp
        refresh(existing, view: spec.view, under: node)
        return existing
    }

    private func mount(_ spec: ChildSpec, key: NodeKey, under node: ViewNode) -> ViewNode {
        let environment = node.childEnvironment ?? node.environment
        let child = ViewNode(key: key, view: spec.view, parent: node, environment: environment)
        nodes[child.id] = child
        index[key] = child
        resolve(child)
        return child
    }

    /// Removes a subtree: disappear actions, task cancellation, and state release for every node in it.
    private func unmount(_ node: ViewNode) {
        for child in node.children {
            unmount(child)
        }
        node.children = []
        node.isMounted = false
        if let action = node.lifecycle.onDisappear {
            effects.append(.run(owner: node.ownerID, action: action))
        }
        if node.lifecycle.hasTask {
            effects.append(.cancelTask(node: node.id))
        }
        for hook in node.unmountHooks {
            hook()
        }
        observerNodes.remove(node.id)
        released.append(node.id)
        nodes[node.id] = nil
        index[node.key] = nil
        needsPaint = true
        invalidateLayout(from: node)
    }
}
