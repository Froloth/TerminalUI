/// Editing state of a text field that is not part of its text: where the cursor is, in characters.
struct FieldState: Sendable, Equatable {
    var cursor: Int
}

/// A single-line editable text.
public struct TextField: View, PrimitiveView {
    public typealias Body = Never

    let placeholder: String
    let text: Binding<String>

    public init(_ placeholder: some StringProtocol, text: Binding<String>) {
        self.placeholder = String(placeholder)
        self.text = text
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        FieldSupport.resolve(node, in: graph, text: text, placeholder: placeholder, isSecure: false)
    }
}

/// A single-line editable text that shows one bullet for each character. The plain text never reaches the
/// cell buffer, the element, or a debug dump.
public struct SecureField: View, PrimitiveView {
    public typealias Body = Never

    let placeholder: String
    let text: Binding<String>

    public init(_ placeholder: some StringProtocol, text: Binding<String>) {
        self.placeholder = String(placeholder)
        self.text = text
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        FieldSupport.resolve(node, in: graph, text: text, placeholder: placeholder, isSecure: true)
    }
}

enum FieldSupport {
    static let bullet: Character = "•"

    static func resolve(
        _ node: ViewNode, in graph: ViewGraph, text: Binding<String>, placeholder: String, isSecure: Bool
    ) -> [ChildSpec] {
        let value = text.wrappedValue
        let count = value.count
        let state = graph.internalState(node, index: -1, seed: FieldState(cursor: count))
        let editor = FieldEditor(text: text, state: state, submit: node.environment.builtins.submitAction)
        var interaction = NodeInteraction()
        interaction.keyHandler = { editor.handle($0) }
        interaction.pasteHandler = { editor.insert($0) }
        node.declareFocusTarget(interaction)
        node.element = FieldElement(
            display: isSecure ? String(repeating: bullet, count: count) : value,
            placeholder: placeholder,
            cursor: min(state.value.cursor, count),
            style: CellStyle(node.environment),
            isSecure: isSecure
        )
        return []
    }
}

/// Applies key presses and pasted text to a field. Runs on the scene host, outside any render pass.
struct FieldEditor: Sendable {
    let text: Binding<String>
    let state: InternalState<FieldState>
    let submit: (@Sendable () -> Void)?

    func handle(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.control) || press.modifiers.contains(.command) { return .ignored }
        switch press.key {
        case .character(let character): insert(String(character))
        case .space: insert(" ")
        case .delete: delete(before: true)
        case .deleteForward: delete(before: false)
        case .return: submit?()
        default: return move(press.key)
        }
        return .handled
    }

    /// Inserts text at the cursor. Line breaks become spaces and control characters are dropped.
    func insert(_ string: String) {
        let inserted = string.compactMap { character -> Character? in
            if character.isNewline || character == "\t" { return " " }
            return GraphemeWidth.width(of: character) > 0 ? character : nil
        }
        guard !inserted.isEmpty else { return }
        var characters = Array(text.wrappedValue)
        let cursor = min(state.value.cursor, characters.count)
        characters.insert(contentsOf: inserted, at: cursor)
        text.wrappedValue = String(characters)
        state.set(FieldState(cursor: cursor + inserted.count))
    }

    private func delete(before: Bool) {
        var characters = Array(text.wrappedValue)
        let cursor = min(state.value.cursor, characters.count)
        let target = before ? cursor - 1 : cursor
        guard characters.indices.contains(target) else { return }
        characters.remove(at: target)
        text.wrappedValue = String(characters)
        state.set(FieldState(cursor: target))
    }

    private func move(_ key: KeyEquivalent) -> KeyPress.Result {
        let count = text.wrappedValue.count
        let cursor = min(state.value.cursor, count)
        switch key {
        case .leftArrow: state.set(FieldState(cursor: max(0, cursor - 1)))
        case .rightArrow: state.set(FieldState(cursor: min(count, cursor + 1)))
        case .home: state.set(FieldState(cursor: 0))
        case .end: state.set(FieldState(cursor: count))
        default: return .ignored
        }
        return .handled
    }
}

struct FieldElement: NodeElement {
    /// What is drawn: the text, or bullets for a secure field.
    let display: String
    let placeholder: String
    let cursor: Int
    let style: CellStyle
    let isSecure: Bool

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        let ideal = max(GraphemeWidth.width(of: display) + 1, GraphemeWidth.width(of: placeholder), 1)
        return TerminalSize(width: proposal.width ?? ideal, height: 1)
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        let width = node.layout.frame.width
        guard width > 0 else { return }
        painter.fill(TerminalRect(x: 0, y: 0, width: width, height: 1), style: style)
        let isFocused = painter.focused == node.id
        guard !display.isEmpty else {
            painter.write(placeholder, x: 0, y: 0, style: style.adding(.dim), maxCols: width)
            if isFocused { painter.addModifiers(.inverse, in: TerminalRect(x: 0, y: 0, width: 1, height: 1)) }
            return
        }
        let characters = Array(display)
        let cursorColumn = GraphemeWidth.width(of: String(characters.prefix(cursor)))
        let scroll = max(0, cursorColumn - (width - 1))
        var column = 0
        for character in characters {
            let cols = GraphemeWidth.width(of: character)
            if column >= scroll, column - scroll + cols <= width {
                painter.put(String(character), width: cols, x: column - scroll, y: 0, style: style)
            }
            column += cols
        }
        if isFocused {
            painter.addModifiers(.inverse, in: TerminalRect(x: cursorColumn - scroll, y: 0, width: 1, height: 1))
        }
    }

    func debugSummary(node _: ViewNode) -> String? {
        isSecure ? "secure, \(display.count) characters" : "\"\(display)\""
    }
}

extension ViewGraph {
    /// A slot of state owned by a primitive node. The seed is stored when the node first asks for it.
    func internalState<Value: Sendable & Equatable>(
        _ node: ViewNode, index: Int, seed: Value
    ) -> InternalState<Value> {
        let slot = StateSlot(node: node.id, index: index)
        store.initialize(slot, seed: seed)
        return InternalState(slot: slot, store: store, fallback: seed)
    }
}
