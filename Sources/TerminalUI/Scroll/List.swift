/// A vertical stack whose content can be realized lazily by a scroll view.
protocol LazyStackContent {
    /// The rows, when the content is a single `ForEach`.
    var rowSource: (any RowSource)? { get }
}

/// A column of views. As the only content of a vertical `ScrollView`, with a single `ForEach` inside, its
/// rows are realized only near the viewport; they then fill the width and have no spacing. Anywhere else
/// it lays out like `VStack`.
public struct LazyVStack<Content: View>: View, PrimitiveView, LazyStackContent {
    public typealias Body = Never

    private let layout: VStackLayout
    private let content: Content

    public init(alignment: HorizontalAlignment = .center, spacing: Int? = nil, @ViewBuilder content: () -> Content) {
        self.layout = VStackLayout(alignment: alignment, spacing: spacing)
        self.content = content()
    }

    var rowSource: (any RowSource)? {
        content as? any RowSource
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        LayoutView(layout: layout, content: content, axis: .vertical).resolve(node, in: graph)
    }
}

/// A scrolling column of rows.
///
/// A list of data realizes rows only within `LazyListMetrics.lazyMargin` viewports of the viewport and
/// releases them, with their state and tasks, beyond `LazyListMetrics.lazyKeep` viewports. When the data
/// changes, the topmost visible row that kept its place in the order stays on the same screen row. With
/// `defaultScrollAnchor(.bottom)` the list starts at its end and follows appended rows until it is scrolled
/// up; scrolling back to the end makes it follow again.
public struct List<Content: View>: View, PrimitiveView {
    public typealias Body = Never

    private let content: Content

    /// Creates a list of fixed rows. Every row is realized.
    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public init<Data: RandomAccessCollection & Sendable, ID: Hashable & Sendable, Row: View>(
        _ data: Data,
        id: any KeyPath<Data.Element, ID> & Sendable,
        @ViewBuilder rowContent: @escaping @Sendable (Data.Element) -> Row
    ) where Content == ForEach<Data, ID, Row> {
        self.content = ForEach(data, id: id, content: rowContent)
    }

    public init<Data: RandomAccessCollection & Sendable, Row: View>(
        _ data: Data, @ViewBuilder rowContent: @escaping @Sendable (Data.Element) -> Row
    ) where Data.Element: Identifiable, Data.Element.ID: Sendable, Content == ForEach<Data, Data.Element.ID, Row> {
        self.content = ForEach(data, content: rowContent)
    }

    func resolve(_ node: ViewNode, in graph: ViewGraph) -> [ChildSpec] {
        if let source = content as? any RowSource {
            return LazyListSupport.resolve(node, in: graph, source: source)
        }
        let scroll = ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) { content }
        }
        return [ChildSpec(view: scroll)]
    }
}
