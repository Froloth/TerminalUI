/// A value that follows keyboard focus. Setting it moves focus; moving focus sets it.
@propertyWrapper
public struct FocusState<Value: Hashable & Sendable>: DynamicProperty, InstallableProperty {
    /// A reference to a focus state, passed to `focused(_:)` and `focused(_:equals:)`.
    public struct Binding: Sendable {
        let handle: StateHandle<Value>
        let owner: NodeID?
        let resetValue: Value

        public var wrappedValue: Value {
            get { handle.get(owner: owner) }
            nonmutating set { handle.set(newValue, owner: owner) }
        }
    }

    private let handle: StateHandle<Value>
    private let resetValue: Value

    public init() where Value == Bool {
        self.handle = StateHandle(seed: false) { $0 == $1 }
        self.resetValue = false
    }

    public init<Wrapped: Hashable & Sendable>() where Value == Wrapped? {
        self.handle = StateHandle(seed: nil) { $0 == $1 }
        self.resetValue = nil
    }

    public var wrappedValue: Value {
        get { handle.get() }
        nonmutating set { handle.set(newValue) }
    }

    public var projectedValue: Binding {
        Binding(handle: handle, owner: handle.boundNode(), resetValue: resetValue)
    }

    func install(_ installation: PropertyInstallation) {
        handle.bind(installation)
    }
}

/// An identity that stays the same for as long as the declaring view stays in the graph.
@propertyWrapper
public struct Namespace: DynamicProperty, InstallableProperty {
    public struct Identifier: Hashable, Sendable {
        let rawValue: UInt64
    }

    private let handle = StateHandle<UInt64>(seed: NodeID.next().rawValue, isEqual: nil)

    public init() {}

    public var wrappedValue: Identifier {
        Identifier(rawValue: handle.get())
    }

    func install(_ installation: PropertyInstallation) {
        handle.bind(installation)
    }
}

extension ViewNode {
    /// Declares this node a focus target. It takes the focus binding and keyboard shortcut waiting in the
    /// environment, so they do not reach a second control further down. A disabled node declares nothing.
    func declareFocusTarget(_ interaction: NodeInteraction) {
        let builtins = environment.builtins
        guard builtins.isEnabled else { return }
        var declared = interaction
        declared.isFocusable = true
        declared.shortcut = builtins.shortcut
        if let link = builtins.focusLink {
            declared.focusLink = link
            declared.isFocusRequested = link.isRequested()
        }
        self.interaction = declared
        guard builtins.focusLink != nil || builtins.shortcut != nil else { return }
        deriveChildEnvironment("focusTarget", value: 0) { inherited in
            inherited.builtins.focusLink = nil
            inherited.builtins.shortcut = nil
        }
    }
}

/// Makes its content a focus target without giving it any behavior of its own.
struct FocusableView<Content: View>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let isFocusable: Bool

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        if isFocusable {
            node.declareFocusTarget(NodeInteraction())
        }
        return [ChildSpec(view: content)]
    }
}

extension View {
    /// Binds focus of the first focusable view inside this view to a Boolean focus state.
    public func focused(_ binding: FocusState<Bool>.Binding) -> some View {
        focused(binding, equals: true)
    }

    /// Binds focus of the first focusable view inside this view to one value of a focus state. The view has
    /// focus exactly while the state equals `value`.
    public func focused<Value: Hashable & Sendable>(
        _ binding: FocusState<Value>.Binding, equals value: Value
    ) -> some View {
        let link = FocusLink(
            isRequested: { binding.wrappedValue == value },
            update: { isFocused in
                if isFocused {
                    binding.wrappedValue = value
                } else if binding.wrappedValue == value {
                    binding.wrappedValue = binding.resetValue
                }
            }
        )
        return EnvironmentWriter(content: self) { $0.builtins.focusLink = link }
    }

    /// Lets this view take keyboard focus.
    public func focusable(_ isFocusable: Bool = true) -> some View {
        FocusableView(content: self, isFocusable: isFocusable)
    }
}
