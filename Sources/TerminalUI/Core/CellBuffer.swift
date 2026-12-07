/// One visual cell in the terminal grid. Wide graphemes place `.continuation` in the trailing cell.
public struct Cell: Sendable, Equatable {
    public static let blank = Self(
        grapheme: " ", width: 1, foreground: .default, background: .default, modifiers: [])
    public static let continuation = Self(
        grapheme: "", width: 0, foreground: .default, background: .default, modifiers: [])

    public var grapheme: String
    public var width: UInt8
    public var foreground: Color
    public var background: Color
    public var modifiers: FontModifiers

    public init(
        grapheme: String = " ",
        width: UInt8 = 1,
        foreground: Color = .default,
        background: Color = .default,
        modifiers: FontModifiers = []
    ) {
        self.grapheme = grapheme
        self.width = width
        self.foreground = foreground
        self.background = background
        self.modifiers = modifiers
    }
}

/// Kitty graphics protocol image encoding format.
public enum KittyFormat: String, Sendable, Hashable, Codable {
    case png
    case rgba32
}

/// Immutable payload for a single Kitty image asset.
public struct KittyImageData: Sendable, Equatable {
    public var contentHash: UInt64
    public var bytes: [UInt8]
    public var format: KittyFormat
    public var pixelSize: TerminalSize

    public init(contentHash: UInt64, bytes: [UInt8], format: KittyFormat, pixelSize: TerminalSize) {
        self.contentHash = contentHash
        self.bytes = bytes
        self.format = format
        self.pixelSize = pixelSize
    }
}

/// Active image placement diffed alongside `CellBuffer` in a synchronized frame commit.
public struct KittyPlacement: Sendable, Equatable {
    public var id: UInt32
    public var image: KittyImageData
    public var cellRect: TerminalRect
    public var zIndex: Int

    public init(id: UInt32, image: KittyImageData, cellRect: TerminalRect, zIndex: Int = 0) {
        self.id = id
        self.image = image
        self.cellRect = cellRect
        self.zIndex = zIndex
    }
}

/// Rectangular buffer of terminal cells and optional Kitty graphics placements.
public struct CellBuffer: Sendable, Equatable {
    public private(set) var size: TerminalSize
    public private(set) var cells: [Cell]
    public var kittyPlacements: [KittyPlacement]

    public init(size: TerminalSize, fill cell: Cell = .blank, kittyPlacements: [KittyPlacement] = []) {
        self.size = size
        self.cells = Array(repeating: cell, count: size.width * size.height)
        self.kittyPlacements = kittyPlacements
    }

    public subscript(x: Int, y: Int) -> Cell {
        get {
            guard x >= 0, x < size.width, y >= 0, y < size.height else { return .blank }
            return cells[y * size.width + x]
        }
        set {
            setCell(newValue, x: x, y: y)
        }
    }

    public mutating func setCell(_ cell: Cell, x: Int, y: Int) {
        guard x >= 0, x < size.width, y >= 0, y < size.height else { return }
        let index = y * size.width + x
        if cells[index].width == 0, x > 0 {
            cells[index - 1] = .blank
        } else if cells[index].width == 2, x + 1 < size.width {
            cells[index + 1] = .blank
        }
        cells[index] = cell
        if cell.width == 2, x + 1 < size.width {
            cells[index + 1] = .continuation
        }
    }

    public mutating func fill(rect: TerminalRect, with cell: Cell = .blank) {
        let bounded = rect.intersection(TerminalRect(origin: .zero, size: size))
        guard !bounded.isEmpty else { return }
        for row in bounded.minY..<bounded.maxY {
            for col in bounded.minX..<bounded.maxX {
                setCell(cell, x: col, y: row)
            }
        }
    }

    public mutating func writeASCII(
        _ text: String,
        origin: TerminalPoint,
        foreground: Color = .default,
        background: Color = .default,
        modifiers: FontModifiers = []
    ) {
        var col = origin.x
        for ch in text {
            guard col < size.width else { break }
            let cell = Cell(
                grapheme: String(ch), width: 1,
                foreground: foreground, background: background, modifiers: modifiers
            )
            setCell(cell, x: col, y: origin.y)
            col += 1
        }
    }

    public func line(row: Int) -> String {
        guard row >= 0, row < size.height else { return "" }
        var output = ""
        for col in 0..<size.width {
            let cell = cells[row * size.width + col]
            if cell.width > 0 {
                output += cell.grapheme
            }
        }
        return output
    }

    public func dump() -> String {
        (0..<size.height).map { line(row: $0) }.joined(separator: "\n")
    }
}
