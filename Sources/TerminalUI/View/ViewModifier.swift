/// A reusable transformation of a view. A modifier can hold dynamic properties of its own.
public protocol ViewModifier: Sendable {
    associatedtype Body: View
    typealias Content = ModifierContent<Self>

    @ViewBuilder func body(content: Content) -> Body
}

/// The view a modifier is applied to, as seen from inside `body(content:)`.
public struct ModifierContent<Modifier: ViewModifier>: View, PrimitiveView {
    public typealias Body = Never

    let view: any View

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        [ChildSpec(view: view)]
    }
}

/// A view with a modifier applied. Its node owns the modifier's dynamic properties.
public struct ModifiedContent<Content: View, Modifier: ViewModifier>: View, BodyProvider {
    public typealias Body = Never

    public var content: Content
    public var modifier: Modifier

    public init(content: Content, modifier: Modifier) {
        self.content = content
        self.modifier = modifier
    }

    var propertyHost: Any { modifier }

    func evaluateBody() -> any View {
        modifier.body(content: ModifierContent(view: content))
    }
}

extension View {
    public func modifier<Modifier: ViewModifier>(_ modifier: Modifier) -> ModifiedContent<Self, Modifier> {
        ModifiedContent(content: self, modifier: modifier)
    }
}

/// Writes one trait onto the nodes of its content.
protocol TraitSetting: Sendable {
    func apply(to traits: inout ViewTraits)
}

struct TraitWriter<Content: View, Setting: TraitSetting>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let setting: Setting

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        setting.apply(to: &node.traits)
        return [ChildSpec(view: content)]
    }
}
