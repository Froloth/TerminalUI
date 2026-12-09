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

/// The vertical offset a scroll view last reported to `onScrollOffsetChange(_:)`, and where to report it.
struct ScrollOffsetReport {
    var action: (@Sendable (Int) -> Void)?
    /// Starts at the initial offset, so only a change is reported.
    private var last = 0

    /// Records the offset a placement settled on. A changed offset is reported to the action after the
    /// render pass, never during layout, so the action may write state.
    mutating func settle(_ offset: Int, node: ViewNode, graph: ViewGraph) {
        guard offset != last else { return }
        last = offset
        guard let action else { return }
        graph.append(.run(owner: node.ownerID) { action(offset) })
    }
}

extension ViewNode {
    /// The `onScrollOffsetChange(_:)` action meant for this scroll view. Scroll views nested inside it
    /// no longer see the action.
    func claimScrollOffsetAction() -> (@Sendable (Int) -> Void)? {
        guard let action = environment.builtins.scrollOffsetAction else { return nil }
        deriveChildEnvironment("scrollOffsetAction", value: 0) { $0.builtins.scrollOffsetAction = nil }
        return action
    }
}

extension View {
    /// Where a scroll view starts and, for `.bottom`, where it stays while content is appended.
    public func defaultScrollAnchor(_ anchor: UnitPoint?) -> some View {
        builtinEnvironment(\.defaultScrollAnchor, anchor)
    }

    /// Calls `action` with the vertical scroll offset whenever scrolling changes it inside the `List` or
    /// `ScrollView` this modifier is applied to. Scroll views nested inside that one do not report.
    ///
    /// The offset is reported after the layout that settled it, whatever moved it: the wheel, keys, a
    /// `ScrollViewProxy`, a focus change, or a change of the content. It is always within
    /// `0...maxOffset`, and an unchanged offset is not reported again, so neither idle renders nor
    /// scrolling against an end call `action`. The initial offset is not reported; a list that starts
    /// at its end with `defaultScrollAnchor(.bottom)` reports that end once.
    ///
    /// What the offset counts depends on the scroll view:
    /// - A `ScrollView`, and a `List` of fixed rows, report the content row at the top of the viewport.
    /// - A `List` of data, and a `ScrollView` whose content is a `LazyVStack` of a `ForEach`, realize rows
    ///   lazily and report the index of the first row that is at least partly visible. For rows one line
    ///   tall this equals the content row. For taller rows it is the item index, so `scrollTo(data[i].id,
    ///   anchor: .top)` reports `i`, and scrolling within a tall row reports nothing.
    public func onScrollOffsetChange(_ action: @escaping @Sendable (Int) -> Void) -> some View {
        EnvironmentWriter(content: self) { $0.builtins.scrollOffsetAction = action }
    }
}
