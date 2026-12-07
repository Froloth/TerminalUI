import Synchronization

/// A request to move a scroll view, applied when the scroll view next places its content.
enum ScrollMotion: Sendable, Equatable {
    case lines(Int)
    case columns(Int)
    case pages(Int)
    case toStart
    case toEnd
    case toID(AnyID, anchor: UnitPoint?)
    /// Bring a rectangle of the content into view.
    case reveal(TerminalRect)
}

/// The inbox of one scroll view. Any task may post a motion; only placement consumes them.
final class ScrollController: Sendable {
    let node: NodeID
    private let store: GraphStore
    private let pending = Mutex<[ScrollMotion]>([])

    init(node: NodeID, store: GraphStore) {
        self.node = node
        self.store = store
    }

    func send(_ motion: ScrollMotion) {
        pending.withLock { $0.append(motion) }
        store.invalidateLayout(node)
    }

    func drain() -> [ScrollMotion] {
        pending.withLock { pending in
            let taken = pending
            pending.removeAll()
            return taken
        }
    }
}

/// The scroll views inside one `ScrollViewReader`.
final class ScrollRegistry: Sendable {
    private let controllers = Mutex<[NodeID: ScrollController]>([:])

    func register(_ controller: ScrollController) {
        controllers.withLock { $0[controller.node] = controller }
    }

    func unregister(_ node: NodeID) {
        controllers.withLock { $0[node] = nil }
    }

    var all: [ScrollController] {
        controllers.withLock { Array($0.values) }
    }
}

/// Scrolls the scroll views inside a `ScrollViewReader`.
public struct ScrollViewProxy: Sendable {
    let registry: ScrollRegistry

    /// Scrolls to the view or list row identified by `id`. With no anchor the row is moved the least
    /// distance that makes it visible.
    public func scrollTo<ID: Hashable & Sendable>(_ id: ID, anchor: UnitPoint? = nil) {
        let motion = ScrollMotion.toID(AnyID(id), anchor: anchor)
        for controller in registry.all {
            controller.send(motion)
        }
    }
}

/// Gives its content a proxy for scrolling the scroll views it contains.
public struct ScrollViewReader<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let content: @Sendable (ScrollViewProxy) -> Content

    public init(@ViewBuilder content: @escaping @Sendable (ScrollViewProxy) -> Content) {
        self.content = content
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let registry = node.storage as? ScrollRegistry ?? ScrollRegistry()
        node.storage = registry
        node.deriveChildEnvironment("scrollRegistry", value: ObjectIdentifier(registry)) { environment in
            environment.builtins.scrollRegistry = registry
        }
        return [ChildSpec(view: content(ScrollViewProxy(registry: registry)))]
    }
}

extension View {
    /// Where a scroll view starts and, for `.bottom`, where it stays while content is appended.
    public func defaultScrollAnchor(_ anchor: UnitPoint?) -> some View {
        builtinEnvironment(\.defaultScrollAnchor, anchor)
    }
}
