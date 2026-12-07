import Synchronization

/// Location of one stored dynamic-property value: the owning node and the declaration index.
struct StateSlot: Hashable, Sendable {
    var node: NodeID
    var index: Int
}

/// Live storage of every `@State`-like value in a scene, plus the dirty set those values drive.
///
/// Writes mutate the storage in place under one lock, so two writes in a row never lose an update. A render
/// pass copies `values` (constant time, copy-on-write) and reads only from that copy.
final class GraphStore: Sendable {
    struct Pending: Sendable {
        var nodes: Set<NodeID> = []
        var layout: Set<NodeID> = []

        var isEmpty: Bool { nodes.isEmpty && layout.isEmpty }
    }

    private struct Core {
        var values: [StateSlot: any Sendable] = [:]
        var slots: [NodeID: [Int]] = [:]
        var dependents: [StateSlot: Set<NodeID>] = [:]
        var dependencies: [NodeID: Set<StateSlot>] = [:]
        var owners: [NodeID: NodeID] = [:]
        var pending = Pending()
        var isSignalled = false

        mutating func signal() -> Bool {
            if isSignalled { return false }
            isSignalled = true
            return true
        }
    }

    private let core = Mutex(Core())
    private let wake: @Sendable () -> Void

    init(wake: @escaping @Sendable () -> Void = {}) {
        self.wake = wake
    }

    var hasPending: Bool {
        core.withLock { !$0.pending.isEmpty }
    }

    var hasPendingNodes: Bool {
        core.withLock { !$0.pending.nodes.isEmpty }
    }

    func snapshot() -> [StateSlot: any Sendable] {
        core.withLock { $0.values }
    }

    func takePending() -> Pending {
        core.withLock { core in
            let pending = core.pending
            core.pending = Pending()
            core.isSignalled = false
            return pending
        }
    }

    /// Stores `seed` when the slot is new. An existing value survives every later installation.
    func initialize(_ slot: StateSlot, seed: any Sendable) {
        core.withLock { core in
            guard core.values[slot] == nil else { return }
            core.values[slot] = seed
            core.slots[slot.node, default: []].append(slot.index)
        }
    }

    func value(_ slot: StateSlot) -> (any Sendable)? {
        core.withLock { $0.values[slot] }
    }

    /// Replaces a live value in place and marks its readers dirty. A slot of an unmounted node is ignored.
    func write<Value: Sendable>(_ slot: StateSlot, _ value: Value, isEqual: (@Sendable (Value, Value) -> Bool)?) {
        let shouldWake = core.withLock { core -> Bool in
            guard let current = core.values[slot] else { return false }
            if let isEqual, let old = current as? Value, isEqual(old, value) { return false }
            core.values[slot] = value
            guard let readers = core.dependents[slot], !readers.isEmpty else { return false }
            core.pending.nodes.formUnion(readers)
            return core.signal()
        }
        if shouldWake { wake() }
    }

    func markDirty(_ node: NodeID) {
        let shouldWake = core.withLock { core -> Bool in
            core.pending.nodes.insert(node)
            return core.signal()
        }
        if shouldWake { wake() }
    }

    func invalidateLayout(_ node: NodeID) {
        let shouldWake = core.withLock { core -> Bool in
            core.pending.layout.insert(node)
            return core.signal()
        }
        if shouldWake { wake() }
    }

    func setDependencies(_ node: NodeID, _ slots: Set<StateSlot>) {
        core.withLock { core in
            let old = core.dependencies[node] ?? []
            guard old != slots else { return }
            for slot in old.subtracting(slots) {
                core.dependents[slot]?.remove(node)
            }
            for slot in slots.subtracting(old) {
                core.dependents[slot, default: []].insert(node)
            }
            core.dependencies[node] = slots.isEmpty ? nil : slots
        }
    }

    func addDependencies(_ node: NodeID, _ slots: Set<StateSlot>) {
        guard !slots.isEmpty else { return }
        core.withLock { core in
            for slot in slots {
                core.dependents[slot, default: []].insert(node)
            }
            core.dependencies[node, default: []].formUnion(slots)
        }
    }

    func registerOwner(_ node: NodeID, parent: NodeID?) {
        guard let parent else { return }
        core.withLock { $0.owners[node] = parent }
    }

    /// The closest composite ancestor of `start` that `isBound` accepts.
    func nearestOwner(from start: NodeID, where isBound: (NodeID) -> Bool) -> NodeID? {
        core.withLock { core in
            var current = core.owners[start]
            while let node = current {
                if isBound(node) { return node }
                current = core.owners[node]
            }
            return nil
        }
    }

    /// Drops everything stored for unmounted nodes. Later reads fall back and later writes do nothing.
    func remove(_ nodes: [NodeID]) {
        guard !nodes.isEmpty else { return }
        core.withLock { core in
            for node in nodes {
                for index in core.slots.removeValue(forKey: node) ?? [] {
                    let slot = StateSlot(node: node, index: index)
                    core.values[slot] = nil
                    core.dependents[slot] = nil
                }
                for slot in core.dependencies.removeValue(forKey: node) ?? [] {
                    core.dependents[slot]?.remove(node)
                }
                core.owners[node] = nil
                core.pending.nodes.remove(node)
                core.pending.layout.remove(node)
            }
            if core.pending.isEmpty {
                core.isSignalled = false
            }
        }
    }
}

/// The frozen view of state one render pass evaluates against, and the reads made through it.
final class EvaluationContext: Sendable {
    let store: GraphStore
    private let snapshot: [StateSlot: any Sendable]
    private let reads = Mutex<Set<StateSlot>>([])

    init(store: GraphStore) {
        self.store = store
        self.snapshot = store.snapshot()
    }

    /// The value the pass sees. A slot created during the pass is read live, because it is not in the copy.
    func value(_ slot: StateSlot, in owner: GraphStore) -> (any Sendable)? {
        reads.withLock { _ = $0.insert(slot) }
        return snapshot[slot] ?? owner.value(slot)
    }

    func drainReads() -> Set<StateSlot> {
        reads.withLock { reads in
            let taken = reads
            reads.removeAll(keepingCapacity: true)
            return taken
        }
    }
}
