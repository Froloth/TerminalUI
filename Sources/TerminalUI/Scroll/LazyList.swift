import Observation

/// Scroll position and realized rows of a lazy list. Written only while the list resolves or places.
final class LazyListState {
    let controller: ScrollController
    var source: any RowSource
    var keys: [AnyHashable] = []
    /// Realized rows by index. A row outside this map has no node, no state, and no task.
    var realized: [Int: ViewNode] = [:]
    /// The row whose top is at viewport row `anchorRow`.
    var anchorIndex = 0
    var anchorRow = 0
    /// The rows of the last layout that were on screen, top to bottom.
    var visible: [CarriedRow] = []
    /// Whether the list follows its end. `nil` until the first placement.
    var isPinned: Bool?
    var viewportHeight = 0
    /// Reports `anchorIndex`, the index of the first visible row, as the scroll offset.
    var report = ScrollOffsetReport()

    init(controller: ScrollController, source: any RowSource) {
        self.controller = controller
        self.source = source
    }

    /// Keeps the topmost visible row that held its place in the order on the same viewport row.
    func reanchor(_ diff: ListDiff) {
        let carried = visible.compactMap { row in
            diff.newIndex(ofOld: row.index).map { CarriedRow(index: $0, row: row.row) }
        }
        if let anchor = ListAnchor.choose(carried) {
            anchorIndex = anchor.index
            anchorRow = anchor.row
        } else {
            anchorIndex = min(anchorIndex, max(0, diff.newCount - 1))
            anchorRow = min(anchorRow, 0)
        }
        visible = carried
    }

    /// The indices whose rows may stay realized around the anchor.
    func keepRange(count: Int) -> Range<Int> {
        let reach = LazyListMetrics.rows(LazyListMetrics.lazyKeep, of: max(1, viewportHeight))
        let lower = max(0, anchorIndex - reach)
        let upper = min(count, anchorIndex + max(1, viewportHeight) + reach + 1)
        return lower..<max(lower, upper)
    }
}

/// One row of a lazy list: as wide as the list, as tall as its content.
struct ListRow: View, PrimitiveView {
    typealias Body = Never

    let content: AnyView

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = ListRowElement()
        return [ChildSpec(view: content)]
    }
}

struct ListRowElement: UnaryElement {
    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let content = group(node, graph).sizeThatFits(proposal)
        return TerminalSize(width: proposal.width ?? content.width, height: content.height)
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        group(node, graph).place(at: .zero, proposal: proposal)
    }
}

enum LazyListSupport {
    static func spec(_ state: LazyListState, at index: Int) -> ChildSpec {
        let row = ListRow(content: AnyView(erasing: state.source.rowView(at: index)))
        return ChildSpec(view: row, explicitID: state.keys[index])
    }

    /// Resolves a lazy list: diffs the keys, re-anchors the viewport, updates the rows that stay realized
    /// and releases the others. Rows that are newly needed are realized when the list is placed.
    static func resolve(_ node: ViewNode, in graph: ViewGraph, source: any RowSource) -> [ChildSpec] {
        let existing = node.storage as? LazyListState
        let controller = graph.scrollController(for: node, existing: existing?.controller)
        let state = existing ?? LazyListState(controller: controller, source: source)
        node.storage = state
        state.report.action = node.claimScrollOffsetAction()
        let keys = source.rowKeys()
        let diff = ListDiff(old: state.keys, new: keys)
        if !diff.isIdentity {
            state.reanchor(diff)
        }
        state.keys = keys
        state.source = source
        let keep = state.keepRange(count: keys.count)
        var next: [Int: ViewNode] = [:]
        for (oldIndex, row) in state.realized.sorted(by: { $0.key < $1.key }) {
            if let index = diff.newIndex(ofOld: oldIndex), keep.contains(index), next[index] == nil {
                graph.refresh(row, view: spec(state, at: index).view, under: node)
                next[index] = row
            } else {
                graph.removeChild(row, from: node)
            }
        }
        state.realized = next
        node.children = next.keys.sorted().compactMap { next[$0] }
        node.element = LazyListElement(
            state: state, followsEnd: node.environment.builtins.defaultScrollAnchor?.y == 1
        )
        node.reusesChildren = true
        return []
    }
}

struct LazyListElement: NodeElement {
    let state: LazyListState
    let followsEnd: Bool

    var clipsContent: Bool { true }

    /// Takes the proposed size. Reads no scroll state and realizes no row.
    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph: ViewGraph) -> TerminalSize {
        let widest = state.realized.values.reduce(0) { max($0, graph.measure($1, .unspecified).width) }
        return TerminalSize(
            width: proposal.width ?? widest, height: proposal.height ?? LayoutMath.clamp(state.keys.count)
        )
    }

    func placeChildren(in size: TerminalSize, proposal _: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        var placer = LazyListPlacer(state: state, node: node, graph: graph, size: size, followsEnd: followsEnd)
        placer.run()
    }
}

/// Where the first visible row of a list is.
struct ListPosition: Equatable {
    /// Index of the first row that is at least partly in the viewport.
    var index: Int
    /// Viewport row of its top. Zero or negative.
    var row: Int
}

/// One placement of a lazy list: applies scroll motions, finds the visible rows from the anchor, places
/// them, and moves the realized window.
struct LazyListPlacer {
    let state: LazyListState
    let node: ViewNode
    let graph: ViewGraph
    let size: TerminalSize
    let followsEnd: Bool

    private var count: Int { state.keys.count }
    private var isEmpty: Bool { state.keys.isEmpty }
    private var rowProposal: ProposedViewSize { ProposedViewSize(width: size.width, height: nil) }

    mutating func run() {
        state.viewportHeight = size.height
        var isPinned = state.isPinned ?? followsEnd
        let motions = state.controller.drain()
        if isPinned, !motions.isEmpty, !isEmpty {
            // A relative motion starts from where the pinned list is: its end.
            let end = endPosition()
            state.anchorIndex = end.index
            state.anchorRow = end.row
        }
        for motion in motions {
            isPinned = apply(motion)
        }
        guard !isEmpty, size.height > 0 else {
            state.visible = []
            state.isPinned = followsEnd
            state.report.settle(0, node: node, graph: graph)
            trim(first: 0, last: -1)
            return
        }
        let start = isPinned ? endPosition() : normalized(index: state.anchorIndex, row: state.anchorRow)
        let position = settledAtEnd(start)
        let bottom = placeRows(from: position)
        state.anchorIndex = position.index
        state.anchorRow = position.row
        state.report.settle(position.index, node: node, graph: graph)
        let last = state.visible.last?.index ?? position.index
        state.isPinned = followsEnd && last == count - 1 && bottom <= size.height
        trim(first: position.index, last: last)
    }

    // MARK: - Rows

    private func row(_ index: Int) -> ViewNode {
        if let existing = state.realized[index] { return existing }
        let child = graph.resolvingLazily(in: node) {
            graph.trackedLazily(node) { graph.ensureChild(LazyListSupport.spec(state, at: index), under: node) }
        }
        state.realized[index] = child
        return child
    }

    private func height(_ index: Int) -> Int {
        graph.measure(row(index), rowProposal).height
    }

    // MARK: - Position

    /// Moves the anchor to the first visible row: back over rows above an anchor that is below the top,
    /// forward over rows that are entirely above the viewport.
    private func normalized(index: Int, row: Int) -> ListPosition {
        var position = ListPosition(index: min(max(0, index), count - 1), row: row)
        while position.row > 0, position.index > 0 {
            position.index -= 1
            position.row -= height(position.index)
        }
        position.row = min(position.row, 0)
        while position.index < count - 1, position.row + height(position.index) <= 0 {
            position.row += height(position.index)
            position.index += 1
        }
        return position
    }

    /// The position that puts the end of the last row on the last viewport row.
    private func endPosition() -> ListPosition {
        var position = ListPosition(index: count, row: size.height)
        while position.index > 0, position.row > 0 {
            position.index -= 1
            position.row -= height(position.index)
        }
        position.row = min(position.row, 0)
        return ListPosition(index: min(position.index, count - 1), row: position.row)
    }

    /// When the rows from `position` end above the viewport bottom, moves back so that they fill it.
    private func settledAtEnd(_ position: ListPosition) -> ListPosition {
        var bottom = position.row
        var index = position.index
        while index < count, bottom < size.height {
            bottom += height(index)
            index += 1
        }
        guard bottom < size.height else { return position }
        return normalized(index: position.index, row: position.row + size.height - bottom)
    }

    /// Places the rows that intersect the viewport and returns the viewport row just below the last one.
    private func placeRows(from position: ListPosition) -> Int {
        var visible: [CarriedRow] = []
        var top = position.row
        var index = position.index
        while index < count, top < size.height {
            let child = row(index)
            graph.place(child, at: TerminalPoint(x: 0, y: top), proposal: rowProposal)
            visible.append(CarriedRow(index: index, row: top))
            top += child.layout.frame.height
            index += 1
        }
        state.visible = visible
        return top
    }

    /// Realizes the rows within `lazyMargin` viewports of the visible ones and releases those beyond
    /// `lazyKeep` viewports, with their state and tasks.
    private func trim(first: Int, last: Int) {
        let margin = LazyListMetrics.rows(LazyListMetrics.lazyMargin, of: size.height)
        let keep = LazyListMetrics.rows(LazyListMetrics.lazyKeep, of: size.height)
        if last >= first {
            for index in max(0, first - margin)...min(count - 1, last + margin) {
                _ = row(index)
            }
        }
        let kept = (first - keep)...(max(first, last) + keep)
        for (index, child) in state.realized where !kept.contains(index) || index >= count {
            state.realized[index] = nil
            graph.resolvingLazily(in: node) { graph.removeChild(child, from: node) }
        }
        node.children = state.realized.keys.sorted().compactMap { state.realized[$0] }
        node.layout.flattened = nil
    }

    // MARK: - Motions

    /// Applies one motion to the anchor and returns whether the list is pinned to its end afterwards.
    private func apply(_ motion: ScrollMotion) -> Bool {
        switch motion {
        case .lines(let lines): state.anchorRow -= lines
        case .pages(let pages): state.anchorRow -= pages * max(1, size.height)
        case .toStart: (state.anchorIndex, state.anchorRow) = (0, 0)
        case .toEnd: return true
        case .reveal(let rect): reveal(top: rect.minY, bottom: rect.maxY)
        case let .toID(id, anchor): scroll(to: id.hashable, anchor: anchor)
        case .columns: break
        }
        return false
    }

    private func reveal(top: Int, bottom: Int) {
        if top < 0 {
            state.anchorRow -= top
        } else if bottom > size.height {
            state.anchorRow -= min(top, bottom - size.height)
        }
    }

    private func scroll(to id: AnyHashable, anchor: UnitPoint?) {
        guard let index = state.keys.firstIndex(of: id) else { return }
        let spare = max(0, size.height - height(index))
        if let anchor {
            state.anchorIndex = index
            state.anchorRow = Int(Double(spare) * anchor.y)
            return
        }
        if let shown = state.visible.first(where: { $0.index == index }) {
            reveal(top: shown.row, bottom: shown.row + height(index))
            return
        }
        let isAbove = index < (state.visible.first?.index ?? 0)
        state.anchorIndex = index
        state.anchorRow = isAbove ? 0 : spare
    }
}

extension ViewGraph {
    /// Runs `body` as an evaluation of `node` made outside its resolve. What it reads is added to the
    /// node's dependencies.
    func trackedLazily<Result>(_ node: ViewNode, _ body: () -> Result) -> Result {
        let graphStore = store
        let id = node.id
        let onChange: @Sendable () -> Void = { graphStore.markDirty(id) }
        _ = context?.drainReads()
        let result = withObservationTracking(body, onChange: onChange)
        if let reads = context?.drainReads(), !reads.isEmpty {
            graphStore.addDependencies(id, reads)
            node.hasDependencies = true
        }
        return result
    }
}
