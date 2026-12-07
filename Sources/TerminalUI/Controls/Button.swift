/// What a button is for. A destructive button is drawn in red.
public enum ButtonRole: String, Sendable, Hashable {
    case destructive
    case cancel
}

/// A control that runs an action when it is activated with Return, Space, a click, or its shortcut.
public struct Button<Label: View>: View, PrimitiveView {
    public typealias Body = Never

    let action: NodeAction
    let role: ButtonRole?
    let label: Label

    public init(
        role: ButtonRole? = nil, action: @escaping @Sendable () -> Void, @ViewBuilder label: () -> Label
    ) {
        self.action = .sync(action)
        self.role = role
        self.label = label()
    }

    /// Creates a button with an asynchronous action. While an exclusive action runs, further activations
    /// of the button are ignored.
    public init(
        role: ButtonRole? = nil,
        exclusive: Bool = true,
        action: @escaping @Sendable () async -> Void,
        @ViewBuilder label: () -> Label
    ) {
        self.action = .async(exclusive: exclusive, operation: action)
        self.role = role
        self.label = label()
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        var interaction = NodeInteraction()
        interaction.activation = action
        node.declareFocusTarget(interaction)
        if role == .destructive {
            node.deriveChildEnvironment("buttonRole", value: 0) { $0.builtins.foregroundStyle = .red }
        }
        node.element = ControlElement()
        return [ChildSpec(view: label)]
    }
}

extension Button where Label == Text {
    public init(_ title: some StringProtocol, role: ButtonRole? = nil, action: @escaping @Sendable () -> Void) {
        self.init(role: role, action: action) { Text(title) }
    }

    public init(
        _ title: some StringProtocol,
        role: ButtonRole? = nil,
        exclusive: Bool = true,
        action: @escaping @Sendable () async -> Void
    ) {
        self.init(role: role, exclusive: exclusive, action: action) { Text(title) }
    }
}

/// A control that is as large as its label and is drawn inverted while it has focus.
struct ControlElement: UnaryElement {
    /// Columns reserved in front of the label for the control's own marker.
    var lead = 0

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let insets = EdgeInsets(leading: lead)
        return group(node, graph).sizeThatFits(proposal.inset(by: insets)).expanded(by: insets)
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let insets = EdgeInsets(leading: lead)
        group(node, graph).place(at: TerminalPoint(x: lead, y: 0), proposal: proposal.inset(by: insets))
    }

    func paintOverlay(node: ViewNode, in painter: inout Painter) {
        guard painter.focused == node.id else { return }
        painter.addModifiers(.inverse, in: TerminalRect(origin: .zero, size: node.layout.frame.size))
    }
}

/// A control that switches a Boolean value.
public struct Toggle<Label: View>: View, PrimitiveView {
    public typealias Body = Never

    let isOn: Binding<Bool>
    let label: Label

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.isOn = isOn
        self.label = label()
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let binding = isOn
        var interaction = NodeInteraction()
        interaction.activation = .sync { binding.wrappedValue.toggle() }
        node.declareFocusTarget(interaction)
        node.element = ToggleElement(isOn: binding.wrappedValue, style: CellStyle(node.environment))
        return [ChildSpec(view: label)]
    }
}

extension Toggle where Label == Text {
    public init(_ title: some StringProtocol, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }
}

struct ToggleElement: UnaryElement {
    static let lead = 4

    let isOn: Bool
    let style: CellStyle

    private var control: ControlElement { ControlElement(lead: Self.lead) }

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let fitted = control.sizeThatFits(proposal, node: node, graph: graph)
        return TerminalSize(width: fitted.width, height: max(1, fitted.height))
    }

    func placeChildren(in size: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        control.placeChildren(in: size, proposal: proposal, node: node, graph: graph)
    }

    func paint(node _: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        painter.write(isOn ? "[x]" : "[ ]", x: 0, y: 0, style: style)
    }

    func paintOverlay(node: ViewNode, in painter: inout Painter) {
        control.paintOverlay(node: node, in: &painter)
    }

    func debugSummary(node _: ViewNode) -> String? {
        isOn ? "on" : "off"
    }
}
