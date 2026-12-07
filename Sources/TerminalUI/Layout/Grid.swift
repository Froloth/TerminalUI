/// Arranges views in rows and columns. Every `GridRow` contributes one row; any other child spans the
/// whole width.
public struct Grid<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let alignment: Alignment
    let horizontalSpacing: Int
    let verticalSpacing: Int
    let content: Content

    public init(
        alignment: Alignment = .center,
        horizontalSpacing: Int? = nil,
        verticalSpacing: Int? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.alignment = alignment
        self.horizontalSpacing = max(0, horizontalSpacing ?? 1)
        self.verticalSpacing = max(0, verticalSpacing ?? 0)
        self.content = content()
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = GridElement(
            alignment: alignment, horizontalSpacing: horizontalSpacing, verticalSpacing: verticalSpacing
        )
        return [ChildSpec(view: content)]
    }
}

/// One row of a `Grid`. Its children are the cells, in column order.
public struct GridRow<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    let alignment: VerticalAlignment?
    let content: Content

    public init(alignment: VerticalAlignment? = nil, @ViewBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = GridRowElement(alignment: alignment)
        return [ChildSpec(view: content)]
    }
}

/// Outside a grid a row lays its cells out like a horizontal stack. Inside one the grid places the cells.
struct GridRowElement: NodeElement {
    let alignment: VerticalAlignment?

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        StackSolver(axis: .horizontal, spacing: 1).solve(proposal: proposal, subviews: graph.subviews(of: node)).total
    }
}

private struct GridCellSetting: TraitSetting {
    var columns: Int?
    var alignment: HorizontalAlignment?

    func apply(to traits: inout ViewTraits) {
        if let columns { traits.gridCellColumns = columns }
        if let alignment { traits.gridColumnAlignment = alignment }
    }
}

extension View {
    /// Makes a grid cell span `count` columns.
    public func gridCellColumns(_ count: Int) -> some View {
        TraitWriter(content: self, setting: GridCellSetting(columns: max(1, count)))
    }

    /// Sets the horizontal alignment of every cell in this cell's column.
    public func gridColumnAlignment(_ alignment: HorizontalAlignment) -> some View {
        TraitWriter(content: self, setting: GridCellSetting(alignment: alignment))
    }
}

struct GridElement: NodeElement {
    /// One line of the grid: a row of cells, or a single view that spans every column.
    private struct Line {
        var node: ViewNode
        var cells: [ViewNode]
        var spans: [Int]
        var isRow: Bool
        var alignment: VerticalAlignment?
    }

    private struct Metrics {
        var widths: [Int]
        var heights: [Int]
        var size: TerminalSize
    }

    let alignment: Alignment
    let horizontalSpacing: Int
    let verticalSpacing: Int

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        metrics(lines(node, graph), proposal: proposal, graph: graph).size
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let lines = lines(node, graph)
        let metrics = metrics(lines, proposal: proposal, graph: graph)
        let columnAlignments = columnAlignments(lines, count: metrics.widths.count, graph: graph)
        var top = 0
        for (row, line) in lines.enumerated() {
            let height = metrics.heights[row]
            let frame = TerminalRect(x: 0, y: top, width: metrics.size.width, height: height)
            top += height + verticalSpacing
            guard line.isRow else {
                graph.place(line.node, at: frame.origin, proposal: ProposedViewSize(width: frame.width, height: nil))
                continue
            }
            graph.placeManually(line.node, frame: frame)
            place(line, in: frame.size, metrics: metrics, columnAlignments: columnAlignments, graph: graph)
        }
    }

    private func place(
        _ line: Line,
        in size: TerminalSize,
        metrics: Metrics,
        columnAlignments: [HorizontalAlignment?],
        graph: ViewGraph
    ) {
        var column = 0
        var left = 0
        for (offset, cell) in line.cells.enumerated() {
            let span = line.spans[offset]
            let width = spanWidth(metrics.widths, from: column, span: span)
            let fitted = graph.measure(cell, ProposedViewSize(width: width, height: nil))
            let horizontal = columnAlignments[column] ?? alignment.horizontal
            let vertical = line.alignment ?? alignment.vertical
            let origin = TerminalPoint(
                x: left + horizontal.offset(containerWidth: width, childWidth: fitted.width),
                y: vertical.offset(containerHeight: size.height, childHeight: fitted.height)
            )
            graph.place(cell, at: origin, proposal: ProposedViewSize(width: width, height: nil))
            left += width + horizontalSpacing
            column += span
        }
    }

    private func lines(_ node: ViewNode, _ graph: ViewGraph) -> [Line] {
        graph.layoutChildren(of: node).map { child in
            guard let row = child.element as? GridRowElement else {
                return Line(node: child, cells: [child], spans: [1], isRow: false, alignment: nil)
            }
            let cells = graph.layoutChildren(of: child)
            let spans = cells.map { cell in graph.trait(of: cell) { $0.gridCellColumns } ?? 1 }
            return Line(node: child, cells: cells, spans: spans, isRow: true, alignment: row.alignment)
        }
    }

    private func columnAlignments(_ lines: [Line], count: Int, graph: ViewGraph) -> [HorizontalAlignment?] {
        var result = [HorizontalAlignment?](repeating: nil, count: count)
        for line in lines where line.isRow {
            var column = 0
            for (offset, cell) in line.cells.enumerated() {
                if result[column] == nil {
                    result[column] = graph.trait(of: cell) { $0.gridColumnAlignment }
                }
                column += line.spans[offset]
            }
        }
        return result
    }

    private func spanWidth(_ widths: [Int], from column: Int, span: Int) -> Int {
        let range = column..<min(widths.count, column + span)
        return range.reduce(0) { $0 + widths[$1] } + horizontalSpacing * max(0, range.count - 1)
    }

    private func metrics(_ lines: [Line], proposal: ProposedViewSize, graph: ViewGraph) -> Metrics {
        let rows = lines.filter(\.isRow)
        let columnCount = rows.map { $0.spans.reduce(0, +) }.max() ?? 1
        var widths = [Int](repeating: 0, count: max(1, columnCount))
        widen(&widths, rows: rows, graph: graph)
        let gaps = horizontalSpacing * (widths.count - 1)
        if let limit = proposal.width {
            Self.shrink(&widths, toFit: max(widths.count, limit - gaps))
        }
        var total = widths.reduce(0, +) + gaps
        var heights: [Int] = []
        for line in lines {
            if line.isRow {
                heights.append(rowHeight(line, widths: widths, graph: graph))
            } else {
                let fitted = graph.measure(line.node, ProposedViewSize(width: proposal.width ?? total, height: nil))
                heights.append(fitted.height)
                if rows.isEmpty { total = max(total, fitted.width) }
            }
        }
        let height = heights.reduce(0, +) + verticalSpacing * max(0, heights.count - 1)
        return Metrics(widths: widths, heights: heights, size: TerminalSize(width: total, height: height))
    }

    /// Makes every column as wide as its widest cell. A spanning cell widens the last column it covers.
    private func widen(_ widths: inout [Int], rows: [Line], graph: ViewGraph) {
        for pass in 0..<2 {
            for line in rows {
                var column = 0
                for (offset, cell) in line.cells.enumerated() {
                    let span = line.spans[offset]
                    defer { column += span }
                    guard (span == 1) == (pass == 0) else { continue }
                    let ideal = graph.measure(cell, .unspecified).width
                    let last = min(widths.count - 1, column + span - 1)
                    let deficit = ideal - spanWidth(widths, from: column, span: span)
                    if deficit > 0 { widths[last] += deficit }
                }
            }
        }
    }

    private func rowHeight(_ line: Line, widths: [Int], graph: ViewGraph) -> Int {
        var column = 0
        var height = 0
        for (offset, cell) in line.cells.enumerated() {
            let width = spanWidth(widths, from: column, span: line.spans[offset])
            height = max(height, graph.measure(cell, ProposedViewSize(width: width, height: nil)).height)
            column += line.spans[offset]
        }
        return height
    }

    /// Narrows the widest columns one cell at a time until the columns fit `limit`.
    private static func shrink(_ widths: inout [Int], toFit limit: Int) {
        var excess = widths.reduce(0, +) - limit
        while excess > 0, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }), widths[widest] > 1 {
            widths[widest] -= 1
            excess -= 1
        }
    }
}

extension ViewGraph {
    /// Gives a container node a frame without running its own placement. The caller places its children.
    func placeManually(_ node: ViewNode, frame: TerminalRect) {
        node.layout.frame = frame
        node.layout.isPlaced = true
        node.layout.isInvalid = false
        node.layout.needsPlacement = false
        for child in layoutChildren(of: node) {
            child.layout.isPlaced = false
        }
    }
}
