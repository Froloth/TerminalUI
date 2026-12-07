struct KeyPressView<Content: View>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let handler: KeyHandler

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        var interaction = NodeInteraction()
        interaction.keyHandler = handler
        node.interaction = interaction
        return [ChildSpec(view: content)]
    }
}

struct MouseEventView<Content: View>: View, PrimitiveView {
    typealias Body = Never

    let content: Content
    let handler: MouseEventHandler

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        var interaction = NodeInteraction()
        interaction.mouseHandler = handler
        node.interaction = interaction
        return [ChildSpec(view: content)]
    }
}

private struct TagSetting: TraitSetting {
    let tag: AnyID

    func apply(to traits: inout ViewTraits) {
        traits.tag = tag
    }
}

extension View {
    /// Handles key presses that reach this view: those a focused descendant did not handle, and, while
    /// nothing in the scene has focus, every key.
    public func onKeyPress(action: @escaping @Sendable (KeyPress) -> KeyPress.Result) -> some View {
        KeyPressView(content: self, handler: action)
    }

    /// Handles presses of one key.
    public func onKeyPress(
        _ key: KeyEquivalent, action: @escaping @Sendable () -> KeyPress.Result
    ) -> some View {
        KeyPressView(content: self) { press in
            press.key == key ? action() : .ignored
        }
    }

    /// Activates the first button inside this view when the key combination is pressed anywhere.
    public func keyboardShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = []) -> some View {
        builtinEnvironment(\.shortcut, KeyboardShortcut(key, modifiers: modifiers))
    }

    public func keyboardShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        builtinEnvironment(\.shortcut, shortcut)
    }

    /// Runs `action` when a text field inside this view is submitted with Return.
    public func onSubmit(_ action: @escaping @Sendable () -> Void) -> some View {
        EnvironmentWriter(content: self) { environment in
            let outer = environment.builtins.submitAction
            environment.builtins.submitAction = {
                action()
                outer?()
            }
        }
    }

    /// Handles pointer and wheel events whose coordinates fall inside this view's visible bounds.
    public func onMouseEvent(_ action: @escaping MouseEventHandler) -> some View {
        MouseEventView(content: self, handler: action)
    }

    /// Marks this view as one option of a `Picker`.
    public func tag<Value: Hashable & Sendable>(_ tag: Value) -> some View {
        TraitWriter(content: self, setting: TagSetting(tag: AnyID(tag)))
    }
}
