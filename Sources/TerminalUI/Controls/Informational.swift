/// Shows progress of a task as a bar. Without a value it shows an indeterminate pattern that does not move,
/// because the framework runs no timer while the scene is at rest.
public struct ProgressView: View, PrimitiveView {
    public typealias Body = Never

    let label: String
    let fraction: Double?

    /// Creates an indeterminate progress view.
    public init() {
        self.init("")
    }

    public init(_ label: some StringProtocol) {
        self.label = String(label)
        self.fraction = nil
    }

    public init(value: Double?, total: Double = 1) {
        self.init("", value: value, total: total)
    }

    /// Creates a bar that shows `value` out of `total`. Without a value the view is indeterminate.
    public init(_ label: some StringProtocol, value: Double?, total: Double = 1) {
        self.label = String(label)
        self.fraction = value.map { total > 0 ? min(1, max(0, $0 / total)) : 0 }
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = ProgressElement(label: label, fraction: fraction, style: CellStyle(node.environment))
        return []
    }
}

struct ProgressElement: NodeElement {
    static let idealBarWidth = 10

    let label: String
    let fraction: Double?
    let style: CellStyle

    private var lead: Int { label.isEmpty ? 0 : GraphemeWidth.width(of: label) + 1 }

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        TerminalSize(width: proposal.width ?? lead + Self.idealBarWidth, height: 1)
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        let width = node.layout.frame.width
        painter.write(label, x: 0, y: 0, style: style, maxCols: width)
        let bar = max(0, width - lead)
        guard bar > 0 else { return }
        guard let fraction else {
            painter.fill(TerminalRect(x: lead, y: 0, width: bar, height: 1), grapheme: "▒", style: style)
            return
        }
        let filled = Int((Double(bar) * fraction).rounded())
        painter.fill(TerminalRect(x: lead, y: 0, width: filled, height: 1), grapheme: "█", style: style)
        painter.fill(TerminalRect(x: lead + filled, y: 0, width: bar - filled, height: 1), grapheme: "░", style: style)
    }

    func debugSummary(node _: ViewNode) -> String? {
        fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "indeterminate"
    }
}

/// A title with an icon in front of it.
public struct Label<Title: View, Icon: View>: View {
    private let title: Title
    private let icon: Icon

    public init(@ViewBuilder title: () -> Title, @ViewBuilder icon: () -> Icon) {
        self.title = title()
        self.icon = icon()
    }

    public var body: some View {
        HStack(spacing: 1) {
            icon
            title
        }
    }
}

extension Label where Title == Text, Icon == Text {
    /// Creates a label from a title and a glyph, such as an emoji or a symbol character.
    public init(_ title: some StringProtocol, icon: some StringProtocol) {
        self.init(title: { Text(title) }, icon: { Text(icon) })
    }
}

/// A group of views with an optional header and footer.
public struct Section<Parent: View, Content: View, Footer: View>: View {
    private let header: Parent
    private let content: Content
    private let footer: Footer

    public init(
        @ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent, @ViewBuilder footer: () -> Footer
    ) {
        self.header = header()
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        Group {
            header.bold()
            content
            footer.dim()
        }
    }
}

extension Section where Footer == EmptyView {
    public init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent) {
        self.init(content: content, header: header) { EmptyView() }
    }
}

extension Section where Parent == EmptyView, Footer == EmptyView {
    public init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension Section where Parent == Text, Footer == EmptyView {
    public init(_ title: some StringProtocol, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

/// A placeholder for a view that has nothing to show.
public struct ContentUnavailableView<Label: View, Description: View, Actions: View>: View {
    private let label: Label
    private let description: Description
    private let actions: Actions

    public init(
        @ViewBuilder label: () -> Label,
        @ViewBuilder description: () -> Description,
        @ViewBuilder actions: () -> Actions
    ) {
        self.label = label()
        self.description = description()
        self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: 1) {
            label.bold()
            description.dim()
            actions
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ContentUnavailableView where Label == Text, Description == Text, Actions == EmptyView {
    public init(_ title: some StringProtocol, description: String = "") {
        self.init(label: { Text(title) }, description: { Text(description) }, actions: { EmptyView() })
    }

    /// The placeholder for a search that found nothing.
    public static var search: Self {
        Self("No Results", description: "Check the spelling or try a new search.")
    }

    /// The placeholder for a search for `text` that found nothing.
    public static func search(text: some StringProtocol) -> Self {
        Self("No Results for \u{201C}\(text)\u{201D}", description: "Check the spelling or try a new search.")
    }
}
