public import Observation
import Synchronization

/// A thread-safe observable model. Reads made while a view's `body` runs register that view; a write to the
/// same key path marks it dirty.
///
/// Tracking is per exact key path. `store.profile.name` reads and writes `\.profile`, so it composes. A
/// compound key path passed explicitly is tracked as itself and does not overlap `\.profile`.
///
/// The lock order is fixed. A read registers with the registrar before it takes the storage lock. A write
/// announces `willSet` and `didSet` while it holds the storage lock, so a reader that registers late blocks
/// until the new value is stored. An observation `onChange` handler must not read the store.
@dynamicMemberLookup
public final class ObservableStore<State: Sendable>: Observable, Sendable {
    private let storage: Mutex<State>
    private let registrar = ObservationRegistrar()

    public init(_ initialState: State) {
        self.storage = Mutex(initialState)
    }

    /// Marker for a mutation of the state as a whole.
    private var wholeState: Void { () }
    /// Marker for a mutation of any single key path.
    private var anyMember: Void { () }

    /// The whole state. Reading it observes every mutation.
    public var state: State {
        get {
            registrar.access(self, keyPath: \.wholeState)
            registrar.access(self, keyPath: \.anyMember)
            return storage.withLock { $0 }
        }
        set {
            update { $0 = newValue }
        }
    }

    public subscript<Member: Sendable>(
        dynamicMember keyPath: any WritableKeyPath<State, Member> & Sendable
    ) -> Member {
        get { self[keyPath] }
        set { self[keyPath] = newValue }
    }

    public subscript<Member: Sendable>(_ keyPath: any WritableKeyPath<State, Member> & Sendable) -> Member {
        get {
            registrar.access(self, keyPath: \.[keyPath])
            registrar.access(self, keyPath: \.wholeState)
            return storage.withLock { $0[keyPath: keyPath] }
        }
        set {
            storage.withLock { state in
                registrar.willSet(self, keyPath: \.[keyPath])
                registrar.willSet(self, keyPath: \.anyMember)
                state[keyPath: keyPath] = newValue
                registrar.didSet(self, keyPath: \.anyMember)
                registrar.didSet(self, keyPath: \.[keyPath])
            }
        }
    }

    /// Mutates the whole state in one critical section. Every observer of this store is invalidated.
    @discardableResult
    public func update<Result: Sendable>(_ body: (inout State) -> Result) -> Result {
        storage.withLock { state in
            registrar.willSet(self, keyPath: \.wholeState)
            let result = body(&state)
            registrar.didSet(self, keyPath: \.wholeState)
            return result
        }
    }

    public func binding<Member: Sendable>(
        _ keyPath: any WritableKeyPath<State, Member> & Sendable
    ) -> Binding<Member> {
        Binding(get: { self[keyPath] }, set: { self[keyPath] = $0 })
    }
}

/// Projects bindings to the members of an `ObservableStore`.
@propertyWrapper
@dynamicMemberLookup
public struct Bindable<State: Sendable>: DynamicProperty {
    public var wrappedValue: ObservableStore<State>

    public init(wrappedValue: ObservableStore<State>) {
        self.wrappedValue = wrappedValue
    }

    public init(_ store: ObservableStore<State>) {
        self.wrappedValue = store
    }

    public var projectedValue: Self { self }

    public subscript<Member: Sendable>(
        dynamicMember keyPath: any WritableKeyPath<State, Member> & Sendable
    ) -> Binding<Member> {
        wrappedValue.binding(keyPath)
    }
}
