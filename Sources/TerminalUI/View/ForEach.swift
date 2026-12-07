/// A source of rows a lazy container can realize one at a time.
protocol RowSource {
    var rowCount: Int { get }

    func rowKeys() -> [AnyHashable]
    func rowView(at offset: Int) -> any View
}

/// Creates one view per element of a collection. Each view is identified by its element's identifier, so
/// state follows the element when the collection is reordered.
public struct ForEach<Data: RandomAccessCollection & Sendable, ID: Hashable & Sendable, Content: View>: View,
    PrimitiveView, RowSource {
    public typealias Body = Never

    public let data: Data
    let identifier: any KeyPath<Data.Element, ID> & Sendable
    let content: @Sendable (Data.Element) -> Content

    public init(
        _ data: Data,
        id: any KeyPath<Data.Element, ID> & Sendable,
        @ViewBuilder content: @escaping @Sendable (Data.Element) -> Content
    ) {
        self.data = data
        self.identifier = id
        self.content = content
    }

    public init(
        _ data: Data, @ViewBuilder content: @escaping @Sendable (Data.Element) -> Content
    ) where Data.Element: Identifiable, ID == Data.Element.ID {
        self.data = data
        self.identifier = \.id
        self.content = content
    }

    public init(
        _ data: Range<Int>, @ViewBuilder content: @escaping @Sendable (Int) -> Content
    ) where Data == Range<Int>, ID == Int {
        self.data = data
        self.identifier = \.self
        self.content = content
    }

    var rowCount: Int { data.count }

    func rowKeys() -> [AnyHashable] {
        data.map { AnyHashable($0[keyPath: identifier]) }
    }

    func rowView(at offset: Int) -> any View {
        content(data[data.index(data.startIndex, offsetBy: offset)])
    }

    func resolve(_: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        data.map { element in
            ChildSpec(view: content(element), explicitID: AnyHashable(element[keyPath: identifier]))
        }
    }
}
