/// A value views pass up to their ancestors.
public protocol PreferenceKey {
    associatedtype Value: Sendable
    static var defaultValue: Value { get }

    /// Combines the value gathered so far with the next one in tree order.
    static func reduce(value: inout Value, nextValue: () -> Value)
}

/// A preference value set on a node, with the way to fold it into an accumulated value.
struct PreferenceEntry {
    var value: any Sendable
    var combine: (inout any Sendable, any Sendable) -> Void
}

/// Watches the reduced preference value of a subtree.
struct PreferenceObserver {
    var key: ObjectIdentifier
    var initial: any Sendable
    /// Returns the action to run when `value` differs from the last one seen, and remembers `value`.
    var check: (any Sendable) -> (@Sendable () -> Void)?
}

struct PreferenceWriter<Content: View, Key: PreferenceKey>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let value: Key.Value

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let entry = PreferenceEntry(value: value) { accumulated, next in
            guard var typed = accumulated as? Key.Value, let nextValue = next as? Key.Value else { return }
            Key.reduce(value: &typed) { nextValue }
            accumulated = typed
        }
        node.preferences = [ObjectIdentifier(Key.self): entry]
        return [ChildSpec(view: content)]
    }
}

struct PreferenceChangeView<Content: View, Key: PreferenceKey>: View, PrimitiveView where Key.Value: Equatable {
    typealias Body = Never

    /// The last value reported, kept on the node across resolves.
    private final class Memory {
        var last: Key.Value?
    }

    let content: Content
    let action: @Sendable (Key.Value) -> Void

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        let memory = node.storage as? Memory ?? Memory()
        node.storage = memory
        let perform = action
        node.preferenceObserver = PreferenceObserver(
            key: ObjectIdentifier(Key.self), initial: Key.defaultValue
        ) { value in
            guard let typed = value as? Key.Value, memory.last != typed else { return nil }
            memory.last = typed
            return { perform(typed) }
        }
        graph.observerNodes.insert(node.id)
        return [ChildSpec(view: content)]
    }
}

extension View {
    /// Sets a value for a preference key, visible to ancestors.
    public func preference<Key: PreferenceKey>(key _: Key.Type, value: Key.Value) -> some View {
        PreferenceWriter<Self, Key>(content: self, value: value)
    }

    /// Runs `action` when the reduced value of a preference in this subtree changes. The action may write
    /// state; the frame takes one more pass to show the result, and no more than two passes in total.
    public func onPreferenceChange<Key: PreferenceKey>(
        _: Key.Type, perform action: @escaping @Sendable (Key.Value) -> Void
    ) -> some View where Key.Value: Equatable {
        PreferenceChangeView<Self, Key>(content: self, action: action)
    }
}

extension ViewGraph {
    /// Recomputes every observed preference and runs the actions of those that changed.
    func notifyPreferenceObservers() {
        guard !observerNodes.isEmpty else { return }
        var actions: [LifecycleEffect] = []
        for id in observerNodes.sorted() {
            guard let node = nodes[id], let observer = node.preferenceObserver else { continue }
            var value = observer.initial
            reduce(node, key: observer.key, into: &value)
            if let action = observer.check(value) {
                actions.append(.run(owner: node.ownerID, action: action))
            }
        }
        for case let .run(owner, action) in actions {
            GraphContext.perform(as: owner, action)
        }
    }

    private func reduce(_ node: ViewNode, key: ObjectIdentifier, into value: inout any Sendable) {
        if let entry = node.preferences?[key] {
            entry.combine(&value, entry.value)
        }
        for child in node.children {
            reduce(child, key: key, into: &value)
        }
    }
}
