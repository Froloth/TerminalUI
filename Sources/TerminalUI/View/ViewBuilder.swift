/// Builds a view from a closure of child views.
@resultBuilder
public enum ViewBuilder {
    public static func buildBlock() -> EmptyView {
        EmptyView()
    }

    public static func buildBlock<Content: View>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<each Content: View>(
        _ content: repeat each Content
    ) -> TupleView<repeat each Content> {
        TupleView(repeat each content)
    }

    public static func buildExpression<Content: View>(_ content: Content) -> Content {
        content
    }

    public static func buildOptional<Content: View>(_ content: Content?) -> OptionalView<Content> {
        OptionalView(content)
    }

    public static func buildEither<TrueContent: View, FalseContent: View>(
        first content: TrueContent
    ) -> ConditionalContent<TrueContent, FalseContent> {
        ConditionalContent(storage: .trueContent(content))
    }

    public static func buildEither<TrueContent: View, FalseContent: View>(
        second content: FalseContent
    ) -> ConditionalContent<TrueContent, FalseContent> {
        ConditionalContent(storage: .falseContent(content))
    }

    public static func buildArray<Content: View>(_ components: [Content]) -> ArrayView<Content> {
        ArrayView(components)
    }

    public static func buildLimitedAvailability<Content: View>(_ content: Content) -> AnyView {
        AnyView(content)
    }
}

/// The children of a builder block with more than one statement. Each child keeps its own structural slot.
public struct TupleView<each Content: View>: View, PrimitiveView {
    public typealias Body = Never

    public let content: (repeat each Content)

    public init(_ content: repeat each Content) {
        self.content = (repeat each content)
    }

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        var specs: [ChildSpec] = []
        for child in repeat each content {
            specs.append(ChildSpec(view: child))
        }
        return specs
    }
}

/// The result of an `if` without `else`.
public struct OptionalView<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    public let content: Content?

    public init(_ content: Content?) {
        self.content = content
    }

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        content.map { [ChildSpec(view: $0)] } ?? []
    }
}

/// The result of `if`/`else` or `switch`. The two branches have different identities, so switching
/// branches discards the state of the old one.
public struct ConditionalContent<TrueContent: View, FalseContent: View>: View, PrimitiveView {
    public typealias Body = Never

    public enum Storage: Sendable {
        case trueContent(TrueContent)
        case falseContent(FalseContent)
    }

    public let storage: Storage

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        switch storage {
        case .trueContent(let content): [ChildSpec(view: content, slot: 0)]
        case .falseContent(let content): [ChildSpec(view: content, slot: 1)]
        }
    }
}

/// The result of a `for` loop in a builder. Children are identified by position.
public struct ArrayView<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    public let elements: [Content]

    public init(_ elements: [Content]) {
        self.elements = elements
    }

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        elements.map { ChildSpec(view: $0) }
    }
}
