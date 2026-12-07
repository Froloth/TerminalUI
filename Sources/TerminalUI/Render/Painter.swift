/// Colors and attributes applied to painted cells.
struct CellStyle: Equatable, Sendable {
    var foreground = Color.default
    var background = Color.default
    var modifiers: FontModifiers = []

    init(foreground: Color = .default, background: Color = .default, modifiers: FontModifiers = []) {
        self.foreground = foreground
        self.background = background
        self.modifiers = modifiers
    }

    /// The style a node inherits. A disabled subtree is dimmed.
    init(_ environment: EnvironmentValues) {
        let builtins = environment.builtins
        self.foreground = builtins.foregroundStyle
        self.background = builtins.backgroundStyle
        self.modifiers = builtins.isEnabled ? builtins.fontModifiers : builtins.fontModifiers.union(.dim)
    }

    func adding(_ extra: FontModifiers) -> Self {
        var copy = self
        copy.modifiers.formUnion(extra)
        return copy
    }
}

/// Draws into a cell buffer in the coordinate space of the node being painted, inside a clip rectangle.
struct Painter {
    private(set) var buffer: CellBuffer
    /// Absolute position of the current node's top-left corner.
    var origin = TerminalPoint.zero
    /// Absolute cells that may be drawn.
    var clip: TerminalRect
    let focused: NodeID?
    var placements: [KittyPlacement] = []
    var interaction = InteractionCollector()

    init(size: TerminalSize, focused: NodeID?) {
        self.buffer = CellBuffer(size: size)
        self.clip = TerminalRect(origin: .zero, size: size)
        self.focused = focused
    }

    /// The finished buffer with the image placements recorded while painting.
    var result: CellBuffer {
        var finished = buffer
        finished.kittyPlacements = placements
        return finished
    }

    /// Draws one grapheme. A cell with the default background keeps the background already there, so text
    /// drawn over a filled area does not punch a hole in it.
    mutating func put(_ grapheme: String, width: Int, x: Int, y: Int, style: CellStyle) {
        let column = origin.x + x
        let row = origin.y + y
        guard row >= clip.minY, row < clip.maxY, column >= clip.minX, column < clip.maxX else { return }
        let fits = column + width <= clip.maxX
        if fits, width == 2, buffer[column + 1, row].width == 2 {
            // The second half lands on the lead of another wide grapheme. Blanking that lead first also
            // blanks its continuation cell, which would otherwise be left without a lead.
            buffer.setCell(.blank, x: column + 1, y: row)
        }
        var background = style.background
        if background == .default {
            background = buffer[column, row].background
        }
        let cell = Cell(
            grapheme: fits ? grapheme : " ",
            width: fits ? UInt8(clamping: width) : 1,
            foreground: style.foreground,
            background: background,
            modifiers: style.modifiers
        )
        buffer.setCell(cell, x: column, y: row)
    }

    /// Draws text on one row and returns the columns it used. Zero-width graphemes are skipped.
    @discardableResult
    mutating func write(_ text: String, x: Int, y: Int, style: CellStyle, maxCols: Int = .max) -> Int {
        var used = 0
        for character in text {
            let width = GraphemeWidth.width(of: character)
            if width == 0 { continue }
            if used + width > maxCols { break }
            put(String(character), width: width, x: x + used, y: y, style: style)
            used += width
        }
        return used
    }

    mutating func fill(_ rect: TerminalRect, grapheme: String = " ", style: CellStyle) {
        let visible = rect.offset(by: origin).intersection(clip)
        guard !visible.isEmpty else { return }
        for row in visible.minY..<visible.maxY {
            for column in visible.minX..<visible.maxX {
                put(grapheme, width: 1, x: column - origin.x, y: row - origin.y, style: style)
            }
        }
    }

    /// Adds attributes to the cells already drawn in `rect`, for focus and selection highlights.
    mutating func addModifiers(_ modifiers: FontModifiers, in rect: TerminalRect) {
        let visible = rect.offset(by: origin).intersection(clip)
        guard !visible.isEmpty else { return }
        for row in visible.minY..<visible.maxY {
            for column in visible.minX..<visible.maxX {
                var cell = buffer[column, row]
                guard cell.width > 0 else { continue }
                cell.modifiers.formUnion(modifiers)
                buffer.setCell(cell, x: column, y: row)
            }
        }
    }

    mutating func record(_ placement: KittyPlacement) {
        placements.append(placement)
    }
}
