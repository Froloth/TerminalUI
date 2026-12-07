/// Records drawing commands for a `Canvas`. Coordinates are cells from the canvas's top-left corner.
public struct GraphicsContext {
    enum Command {
        case fill(TerminalRect, String, CellStyle)
        case text(String, TerminalPoint, CellStyle)
    }

    /// The size of the canvas.
    public let size: TerminalSize
    private(set) var commands: [Command] = []

    init(size: TerminalSize) {
        self.size = size
    }

    /// Fills a rectangle with a background color.
    public mutating func fill(_ rect: TerminalRect, with color: Color) {
        commands.append(.fill(rect, " ", CellStyle(background: color)))
    }

    /// Fills a rectangle with one narrow character.
    public mutating func fill(_ rect: TerminalRect, character: Character, foreground: Color = .default) {
        guard GraphemeWidth.width(of: character) == 1 else { return }
        commands.append(.fill(rect, String(character), CellStyle(foreground: foreground)))
    }

    /// Draws one line of text starting at `point`.
    public mutating func draw(
        _ text: some StringProtocol,
        at point: TerminalPoint,
        foreground: Color = .default,
        background: Color = .default,
        modifiers: FontModifiers = []
    ) {
        let style = CellStyle(foreground: foreground, background: background, modifiers: modifiers)
        commands.append(.text(String(text), point, style))
    }
}

/// A view that draws with a closure. It takes all the space it is offered.
public struct Canvas: View, PrimitiveView {
    public typealias Body = Never

    let renderer: @Sendable (inout GraphicsContext, TerminalSize) -> Void

    public init(renderer: @escaping @Sendable (inout GraphicsContext, TerminalSize) -> Void) {
        self.renderer = renderer
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = CanvasElement(renderer: renderer)
        return []
    }
}

struct CanvasElement: NodeElement {
    let renderer: @Sendable (inout GraphicsContext, TerminalSize) -> Void

    var clipsContent: Bool { true }

    func sizeThatFits(_ proposal: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        proposal.replacingUnspecifiedDimensions()
    }

    /// Runs the renderer. State it reads becomes a dependency of the canvas, so a change repaints it.
    func paint(node: ViewNode, graph: ViewGraph, in painter: inout Painter) {
        let size = node.layout.frame.size
        var context = GraphicsContext(size: size)
        _ = graph.context?.drainReads()
        GraphContext.$activeNodeID.withValue(node.ownerID) {
            renderer(&context, size)
        }
        if let reads = graph.context?.drainReads(), !reads.isEmpty {
            graph.store.addDependencies(node.id, reads)
            node.hasDependencies = true
        }
        for command in context.commands {
            switch command {
            case let .fill(rect, grapheme, style): painter.fill(rect, grapheme: grapheme, style: style)
            case let .text(text, point, style): painter.write(text, x: point.x, y: point.y, style: style)
            }
        }
    }
}

/// An image shown with the Kitty graphics protocol. The image data is sent to the terminal once and is
/// placed, moved, and deleted by reference after that. The view is exactly `cellSize` cells large.
public struct KittyImage: View, PrimitiveView {
    public typealias Body = Never

    /// Pixels assumed per cell when no cell size is given.
    static let cellPixels = TerminalSize(width: 8, height: 16)

    let image: KittyImageData
    let cellSize: TerminalSize
    let zIndex: Int

    public init(_ image: KittyImageData, cellSize: TerminalSize? = nil, zIndex: Int = 0) {
        self.image = image
        self.zIndex = zIndex
        self.cellSize = cellSize ?? TerminalSize(
            width: max(1, (image.pixelSize.width + Self.cellPixels.width - 1) / Self.cellPixels.width),
            height: max(1, (image.pixelSize.height + Self.cellPixels.height - 1) / Self.cellPixels.height)
        )
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = KittyImageElement(image: image, cellSize: cellSize, zIndex: zIndex)
        return []
    }
}

struct KittyImageElement: NodeElement {
    let image: KittyImageData
    let cellSize: TerminalSize
    let zIndex: Int

    /// An image has one size, whatever it is offered: the cells it was created for.
    func sizeThatFits(_: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        cellSize
    }

    /// Records the placement when the whole image is visible. A clipped image is not drawn.
    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        let rect = TerminalRect(origin: painter.origin, size: node.layout.frame.size)
        guard !rect.isEmpty, painter.clip.intersection(rect) == rect else { return }
        let id = UInt32(truncatingIfNeeded: node.id.rawValue)
        painter.record(KittyPlacement(id: id, image: image, cellRect: rect, zIndex: zIndex))
    }

    func debugSummary(node _: ViewNode) -> String? {
        "image \(image.contentHash)"
    }
}
