/// A run of read-only text. Texts joined with `+` keep their own styling.
public struct Text: View, PrimitiveView, Equatable {
    public typealias Body = Never

    struct SegmentStyle: Sendable, Equatable {
        var foreground: Color?
        var background: Color?
        var modifiers: FontModifiers = []
    }

    struct Segment: Sendable, Equatable {
        var text: String
        var style = SegmentStyle()
    }

    var segments: [Segment]

    public init(_ content: some StringProtocol) {
        self.segments = [Segment(text: String(content))]
    }

    public init(verbatim content: String) {
        self.segments = [Segment(text: content)]
    }

    /// The characters of every segment, without styling.
    public var content: String {
        segments.map(\.text).joined()
    }

    public static func + (lhs: Self, rhs: Self) -> Self {
        var joined = lhs
        joined.segments += rhs.segments
        return joined
    }

    public func bold(_ isActive: Bool = true) -> Self { adding(.bold, isActive) }
    public func italic(_ isActive: Bool = true) -> Self { adding(.italic, isActive) }
    public func underline(_ isActive: Bool = true) -> Self { adding(.underline, isActive) }
    public func strikethrough(_ isActive: Bool = true) -> Self { adding(.strikethrough, isActive) }
    public func dim(_ isActive: Bool = true) -> Self { adding(.dim, isActive) }
    public func monospacedDigit() -> Self { adding(.monospacedDigit, true) }

    public func foregroundStyle(_ color: Color) -> Self {
        styled { $0.foreground = $0.foreground ?? color }
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        let builtins = node.environment.builtins
        let element = TextElement(
            text: content,
            segmentLengths: segments.count > 1 ? segments.map(\.text.count) : [],
            styles: segments.map(\.style),
            lineLimit: builtins.lineLimit ?? 0,
            truncation: builtins.truncationMode,
            alignment: builtins.multilineTextAlignment,
            base: CellStyle(node.environment)
        )
        node.element = element
        graph.requestShape(element.request(width: nil, lineLimit: element.lineLimit))
        return []
    }

    private func adding(_ modifiers: FontModifiers, _ isActive: Bool) -> Self {
        isActive ? styled { $0.modifiers.formUnion(modifiers) } : self
    }

    private func styled(_ change: (inout SegmentStyle) -> Void) -> Self {
        var copy = self
        for index in copy.segments.indices {
            change(&copy.segments[index].style)
        }
        return copy
    }
}

struct TextElement: NodeElement {
    let text: String
    let segmentLengths: [Int]
    let styles: [Text.SegmentStyle]
    let lineLimit: Int
    let truncation: TruncationMode
    let alignment: TextAlignment
    let base: CellStyle

    func request(width: Int?, lineLimit: Int) -> TextShapeRequest {
        TextShapeRequest(
            text: text,
            segmentLengths: segmentLengths,
            maxWidth: max(1, min(width ?? TextShaper.unbounded, TextShaper.unbounded)),
            lineLimit: lineLimit,
            truncation: truncation
        )
    }

    /// The lines for a box of `width` by `height`. A height that cannot hold the wrapped text limits the
    /// lines, and the last one ends with an ellipsis.
    func shaped(width: Int?, height: Int?, graph: ViewGraph) -> ShapedText {
        let natural = graph.shape(request(width: width, lineLimit: lineLimit))
        guard let height, height < natural.lines.count else { return natural }
        return graph.shape(request(width: width, lineLimit: max(1, height)))
    }

    /// A text can be squeezed to no width at all, but once it has width it is never lower than one line:
    /// a container that offers no height gets the one-line, truncated form, not a text that vanished.
    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph: ViewGraph) -> TerminalSize {
        if proposal.width == 0 || text.isEmpty { return .zero }
        let shaped = shaped(width: proposal.width, height: proposal.height.map { max(1, $0) }, graph: graph)
        return TerminalSize(width: shaped.usedCols, height: shaped.lines.count)
    }

    func paint(node: ViewNode, graph: ViewGraph, in painter: inout Painter) {
        let size = node.layout.frame.size
        guard size.width > 0, size.height > 0 else { return }
        let shaped = shaped(width: size.width, height: size.height, graph: graph)
        for (row, line) in shaped.lines.enumerated() {
            var column = lead(for: line.cols, in: size.width)
            for run in line.runs {
                column += painter.write(run.text, x: column, y: row, style: style(for: run.segment))
            }
        }
    }

    func debugSummary(node _: ViewNode) -> String? {
        "\"\(text)\""
    }

    private func lead(for cols: Int, in width: Int) -> Int {
        switch alignment {
        case .leading: 0
        case .center: max(0, (width - cols) / 2)
        case .trailing: max(0, width - cols)
        }
    }

    private func style(for segment: Int) -> CellStyle {
        guard styles.indices.contains(segment) else { return base }
        let own = styles[segment]
        return CellStyle(
            foreground: own.foreground ?? base.foreground,
            background: own.background ?? base.background,
            modifiers: base.modifiers.union(own.modifiers)
        )
    }
}
