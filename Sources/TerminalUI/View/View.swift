/// A piece of user interface. Views are immutable `Sendable` values evaluated off the main actor.
public protocol View: Sendable {
    associatedtype Body: View

    @ViewBuilder var body: Body { get }
}

extension Never: View {
    public typealias Body = Never

    public var body: Never {
        fatalError("Never has no body.")
    }
}

extension View where Body == Never {
    /// Primitive views are resolved by the graph and never asked for a body.
    public var body: Never {
        fatalError("\(Self.self) is a primitive view and has no body.")
    }
}

/// One child a node asks the graph to keep under it.
struct ChildSpec {
    var view: any View
    /// Identity that survives reordering, from `id(_:)` or `ForEach`.
    var explicitID: AnyHashable?
    /// Overrides the structural slot. Without it the position in the list is the slot.
    var slot: Int?
}

/// A view the graph resolves itself: it declares its children, layout element, and interaction.
protocol PrimitiveView {
    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec]
}

/// A composite whose dynamic properties and body come from something other than the view value itself.
protocol BodyProvider {
    var propertyHost: Any { get }

    func evaluateBody() -> any View
}
