import Synchronization

/// The tags of a picker's options, in order. Placement writes them; the key handler reads them.
final class PickerOptions: Sendable {
    private let tags = Mutex<[AnyID]>([])

    var all: [AnyID] {
        get { tags.withLock { $0 } }
        set { tags.withLock { $0 = newValue } }
    }
}

/// A control that selects one of several tagged options. Left and Right move through the options.
public struct Picker<SelectionValue: Hashable & Sendable, Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let title: String
    let selection: Binding<SelectionValue>
    let content: Content

    public init(
        _ title: some StringProtocol, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content
    ) {
        self.title = String(title)
        self.selection = selection
        self.content = content()
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let options = node.storage as? PickerOptions ?? PickerOptions()
        node.storage = options
        let binding = selection
        var interaction = NodeInteraction()
        interaction.keyHandler = { press in
            Self.handle(press, binding: binding, options: options)
        }
        node.declareFocusTarget(interaction)
        node.element = PickerElement(
            title: title,
            selected: AnyID(binding.wrappedValue),
            options: options,
            style: CellStyle(node.environment)
        )
        return [ChildSpec(view: content)]
    }

    private static func handle(
        _ press: KeyPress, binding: Binding<SelectionValue>, options: PickerOptions
    ) -> KeyPress.Result {
        let step: Int
        switch press.key {
        case .leftArrow: step = -1
        case .rightArrow, .space, .return: step = 1
        default: return .ignored
        }
        let tags = options.all
        guard !tags.isEmpty else { return .handled }
        let current = tags.firstIndex(of: AnyID(binding.wrappedValue)) ?? (step > 0 ? -1 : 0)
        let next = (current + step + tags.count) % tags.count
        if let value = tags[next].base as? SelectionValue {
            binding.wrappedValue = value
        }
        return .handled
    }
}

struct PickerElement: NodeElement {
    let title: String
    let selected: AnyID
    let options: PickerOptions
    let style: CellStyle

    private var prefix: String { title.isEmpty ? "◂ " : "\(title): ◂ " }
    private var lead: Int { GraphemeWidth.width(of: prefix) }

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let fitted = chosen(node, graph)?.sizeThatFits(.unspecified) ?? .zero
        let natural = lead + fitted.width + 2
        return TerminalSize(width: min(natural, proposal.width ?? natural), height: max(1, fitted.height))
    }

    func placeChildren(in size: TerminalSize, proposal _: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let subviews = graph.subviews(of: node)
        options.all = subviews.compactMap { subview in graph.trait(of: subview.node) { $0.tag } }
        let available = max(0, size.width - lead - 2)
        chosen(node, graph)?.place(
            at: TerminalPoint(x: lead, y: 0), proposal: ProposedViewSize(width: available, height: size.height)
        )
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        painter.write(prefix, x: 0, y: 0, style: style)
        painter.write("▸", x: node.layout.frame.width - 1, y: 0, style: style)
    }

    func paintOverlay(node: ViewNode, in painter: inout Painter) {
        guard painter.focused == node.id else { return }
        painter.addModifiers(.inverse, in: TerminalRect(origin: .zero, size: node.layout.frame.size))
    }

    private func chosen(_ node: ViewNode, _ graph: ViewGraph) -> LayoutSubview? {
        graph.subviews(of: node).first { subview in
            graph.trait(of: subview.node) { $0.tag } == selected
        }
    }
}
