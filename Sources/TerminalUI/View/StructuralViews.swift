/// A view that shows nothing and takes no space.
public struct EmptyView: View, PrimitiveView {
    public typealias Body = Never

    public init() {}

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        []
    }
}

/// Groups views without affecting layout. Its children become children of the enclosing container.
public struct Group<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    public let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        [ChildSpec(view: content)]
    }
}

/// A type-erased view. Replacing the wrapped view with one of another type discards the old subtree.
public struct AnyView: View, PrimitiveView {
    public typealias Body = Never

    let storage: any View

    public init<Content: View>(_ view: Content) {
        self.storage = (view as? Self)?.storage ?? view
    }

    public init(erasing view: any View) {
        self.storage = (view as? Self)?.storage ?? view
    }

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        [ChildSpec(view: storage)]
    }
}

/// Skips its subtree while the wrapped value compares equal and the inherited environment is unchanged.
public struct EquatableView<Content: View & Equatable>: View, PrimitiveView {
    public typealias Body = Never

    private struct Record {
        var content: Content
        var environmentVersion: UInt64
    }

    public let content: Content

    public init(content: Content) {
        self.content = content
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let version = node.environment.version
        if let record = node.storage as? Record, record.content == content, record.environmentVersion == version {
            node.reusesChildren = true
            return []
        }
        node.storage = Record(content: content, environmentVersion: version)
        return [ChildSpec(view: content)]
    }
}

extension View where Self: Equatable {
    /// Prevents this view from being evaluated again while it compares equal to its previous value.
    public func equatable() -> EquatableView<Self> {
        EquatableView(content: self)
    }
}

/// An identity boundary. The child is keyed by `id` before its body is evaluated, so a new `id` unmounts the
/// old subtree with its state and tasks and mounts a fresh one.
struct IdentifiedView<Content: View, ID: Hashable & Sendable>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let id: ID

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.traits.scrollID = AnyHashable(id)
        return [ChildSpec(view: content, explicitID: AnyHashable(id))]
    }
}

extension View {
    /// Binds this view's identity to `id`. When `id` changes the view is torn down and rebuilt from scratch.
    public func id<ID: Hashable & Sendable>(_ id: ID) -> some View {
        IdentifiedView(content: self, id: id)
    }
}
