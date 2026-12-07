private struct FontSignature: Hashable, Sendable {
    var modifiers: FontModifiers
}

extension View {
    /// Sets the text color of this view and its descendants.
    public func foregroundStyle(_ color: Color) -> some View {
        builtinEnvironment(\.foregroundStyle, color)
    }

    /// Sets the cell background behind text drawn by this view and its descendants.
    public func backgroundStyle(_ color: Color) -> some View {
        builtinEnvironment(\.backgroundStyle, color)
    }

    public func bold(_ isActive: Bool = true) -> some View { font(.bold, isActive) }
    public func italic(_ isActive: Bool = true) -> some View { font(.italic, isActive) }
    public func underline(_ isActive: Bool = true) -> some View { font(.underline, isActive) }
    public func strikethrough(_ isActive: Bool = true) -> some View { font(.strikethrough, isActive) }
    public func dim(_ isActive: Bool = true) -> some View { font(.dim, isActive) }
    public func monospacedDigit() -> some View { font(.monospacedDigit, true) }

    /// Limits text to `number` lines. `nil` removes the limit.
    public func lineLimit(_ number: Int?) -> some View {
        builtinEnvironment(\.lineLimit, number.map { max(1, $0) })
    }

    public func multilineTextAlignment(_ alignment: TextAlignment) -> some View {
        builtinEnvironment(\.multilineTextAlignment, alignment)
    }

    public func truncationMode(_ mode: TruncationMode) -> some View {
        builtinEnvironment(\.truncationMode, mode)
    }

    /// Disables controls in this view. A disabled control cannot take focus and is drawn dimmed.
    public func disabled(_ isDisabled: Bool) -> some View {
        EnvironmentWriter(content: self, signature: AnyID(isDisabled)) { environment in
            environment.builtins.isEnabled = environment.builtins.isEnabled && !isDisabled
        }
    }

    private func font(_ modifiers: FontModifiers, _ isActive: Bool) -> some View {
        let added: FontModifiers = isActive ? modifiers : []
        return EnvironmentWriter(content: self, signature: AnyID(FontSignature(modifiers: added))) { environment in
            environment.builtins.fontModifiers.formUnion(added)
        }
    }
}
