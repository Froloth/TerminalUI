struct AppearView<Content: View>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let action: @Sendable () -> Void

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        if node.isFresh {
            graph.append(.run(owner: node.ownerID, action: action))
        }
        return [ChildSpec(view: content)]
    }
}

struct DisappearView<Content: View>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let action: @Sendable () -> Void

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.lifecycle.onDisappear = action
        return [ChildSpec(view: content)]
    }
}

/// A value kept on a node between resolves, boxed so that optional values compare as themselves.
private struct Remembered<Value> {
    let value: Value
}

/// The identity of a task that has none: it never changes, so the task runs once per mount.
struct ConstantTaskID: Equatable, Sendable {}

struct TaskView<Content: View, ID: Equatable & Sendable>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let id: ID
    let priority: TaskPriority
    let operation: @Sendable () async -> Void

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        node.lifecycle.hasTask = true
        let previous = (node.storage as? Remembered<ID>)?.value
        node.storage = Remembered(value: id)
        if previous != id {
            if previous != nil {
                graph.append(.cancelTask(node: node.id))
            }
            let start = TaskStart(node: node.id, owner: node.ownerID, priority: priority, operation: operation)
            graph.append(.startTask(start))
        }
        return [ChildSpec(view: content)]
    }
}

struct ChangeView<Content: View, Value: Equatable & Sendable>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let value: Value
    let initial: Bool
    let action: @Sendable (Value, Value) -> Void

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        let previous = (node.storage as? Remembered<Value>)?.value
        node.storage = Remembered(value: value)
        let current = value
        let perform = action
        if let previous {
            if previous != current {
                graph.append(.run(owner: node.ownerID) { perform(previous, current) })
            }
        } else if initial {
            graph.append(.run(owner: node.ownerID) { perform(current, current) })
        }
        return [ChildSpec(view: content)]
    }
}

extension View {
    /// Runs `action` after this view is added to the graph.
    public func onAppear(perform action: @escaping @Sendable () -> Void) -> some View {
        AppearView(content: self, action: action)
    }

    /// Runs `action` after this view is removed from the graph.
    public func onDisappear(perform action: @escaping @Sendable () -> Void) -> some View {
        DisappearView(content: self, action: action)
    }

    /// Starts a task when this view appears and cancels it when the view disappears.
    public func task(
        priority: TaskPriority = .userInitiated, _ action: @escaping @Sendable () async -> Void
    ) -> some View {
        TaskView(content: self, id: ConstantTaskID(), priority: priority, operation: action)
    }

    /// Starts a task when this view appears, and cancels and restarts it whenever `id` changes.
    public func task<ID: Equatable & Sendable>(
        id: ID, priority: TaskPriority = .userInitiated, _ action: @escaping @Sendable () async -> Void
    ) -> some View {
        TaskView(content: self, id: id, priority: priority, operation: action)
    }

    /// Runs `action` with the old and the new value when `value` changes between two evaluations.
    public func onChange<Value: Equatable & Sendable>(
        of value: Value, initial: Bool = false, _ action: @escaping @Sendable (Value, Value) -> Void
    ) -> some View {
        ChangeView(content: self, value: value, initial: initial, action: action)
    }

    public func onChange<Value: Equatable & Sendable>(
        of value: Value, initial: Bool = false, _ action: @escaping @Sendable () -> Void
    ) -> some View {
        ChangeView(content: self, value: value, initial: initial) { _, _ in action() }
    }
}
