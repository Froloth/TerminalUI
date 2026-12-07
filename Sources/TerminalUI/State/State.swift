import Synchronization

/// The shared reference behind one `@State` declaration.
///
/// A view value is copied freely, and the same value can be mounted at several places, so the handle maps
/// each node it is installed on to that node's slot. Before installation it holds a transient seed.
final class StateHandle<Value: Sendable>: Sendable {
    private struct Box {
        var seed: Value
        var bindings: [NodeID: Int] = [:]
        weak var store: GraphStore?
    }

    private struct Location {
        var slot: StateSlot
        var store: GraphStore
    }

    private let box: Mutex<Box>
    private let isEqual: (@Sendable (Value, Value) -> Bool)?

    init(seed: Value, isEqual: (@Sendable (Value, Value) -> Bool)?) {
        self.box = Mutex(Box(seed: seed))
        self.isEqual = isEqual
    }

    var seed: Value {
        box.withLock { $0.seed }
    }

    /// Binds the handle to a node. The first mount of the node stores the seed; a later one keeps the value.
    func bind(_ installation: PropertyInstallation) {
        let target = installation.store
        let initial = box.withLock { state -> Value in
            state.bindings[installation.node] = installation.index
            state.store = target
            return state.seed
        }
        target.initialize(installation.slot, seed: initial)
    }

    /// The node the current context addresses through this handle.
    func boundNode() -> NodeID? {
        locate(nil)?.slot.node
    }

    func get(owner: NodeID? = nil) -> Value {
        guard let location = locate(owner) else { return seed }
        let stored: (any Sendable)?
        if let context = GraphContext.evaluationContext {
            stored = context.value(location.slot, in: location.store)
        } else {
            stored = location.store.value(location.slot)
        }
        return stored as? Value ?? seed
    }

    func set(_ value: Value, owner: NodeID? = nil) {
        guard let location = locate(owner) else {
            if owner == nil { box.withLock { $0.seed = value } }
            return
        }
        location.store.write(location.slot, value, isEqual: isEqual)
    }

    func binding() -> Binding<Value> {
        let owner = boundNode()
        return Binding(get: { self.get(owner: owner) }, set: { self.set($0, owner: owner) })
    }

    private func locate(_ explicit: NodeID?) -> Location? {
        let bindings = box.withLock { $0.bindings }
        guard !bindings.isEmpty, let store = box.withLock({ $0.store }) else { return nil }
        let only = bindings.count == 1 ? bindings.first?.key : nil
        let node = HandleResolver.resolve(explicit: explicit, store: store, only: only) { bindings[$0] != nil }
        guard let node, let index = bindings[node] else { return nil }
        return Location(slot: StateSlot(node: node, index: index), store: store)
    }
}

/// A value owned by a view's place in the graph. Reads inside `body` see the render pass snapshot; writes
/// apply to live storage at once.
@propertyWrapper
public struct State<Value: Sendable>: DynamicProperty, InstallableProperty {
    let handle: StateHandle<Value>

    public init(wrappedValue: Value) {
        self.handle = StateHandle(seed: wrappedValue, isEqual: nil)
    }

    /// Equatable values drop writes that do not change the value.
    public init(wrappedValue: Value) where Value: Equatable {
        self.handle = StateHandle(seed: wrappedValue) { $0 == $1 }
    }

    public init(initialValue: Value) {
        self.init(wrappedValue: initialValue)
    }

    public init(initialValue: Value) where Value: Equatable {
        self.init(wrappedValue: initialValue)
    }

    public var wrappedValue: Value {
        get { handle.get() }
        nonmutating set { handle.set(newValue) }
    }

    public var projectedValue: Binding<Value> {
        handle.binding()
    }

    func install(_ installation: PropertyInstallation) {
        handle.bind(installation)
    }
}

/// A read-write reference to a value stored elsewhere.
@propertyWrapper
@dynamicMemberLookup
public struct Binding<Value: Sendable>: DynamicProperty {
    private let getter: @Sendable () -> Value
    private let setter: @Sendable (Value) -> Void

    public init(get: @escaping @Sendable () -> Value, set: @escaping @Sendable (Value) -> Void) {
        self.getter = get
        self.setter = set
    }

    public init(projectedValue: Self) {
        self = projectedValue
    }

    public var wrappedValue: Value {
        get { getter() }
        nonmutating set { setter(newValue) }
    }

    public var projectedValue: Self { self }

    public static func constant(_ value: Value) -> Self {
        Self(get: { value }, set: { _ in })
    }

    public subscript<Member: Sendable>(
        dynamicMember keyPath: any WritableKeyPath<Value, Member> & Sendable
    ) -> Binding<Member> {
        let read = getter
        let write = setter
        return Binding<Member>(
            get: { read()[keyPath: keyPath] },
            set: { member in
                var value = read()
                value[keyPath: keyPath] = member
                write(value)
            }
        )
    }
}

/// A slot of framework-owned state on a node, shared between the render pass and event handlers.
struct InternalState<Value: Sendable & Equatable>: Sendable {
    let slot: StateSlot
    let store: GraphStore
    let fallback: Value

    var value: Value {
        let stored: (any Sendable)?
        if let context = GraphContext.evaluationContext {
            stored = context.value(slot, in: store)
        } else {
            stored = store.value(slot)
        }
        return stored as? Value ?? fallback
    }

    func set(_ value: Value) {
        store.write(slot, value) { $0 == $1 }
    }
}
