/// Keeps right-to-left text from reordering the cells around it.
///
/// A terminal that runs the Unicode bidirectional algorithm on a whole line moves an RTL run, and every
/// neutral cell next to it, across pane borders. The encoder therefore writes a row that holds strong RTL
/// text as segments split at vertical border cells. Each text segment that holds RTL text, or follows one
/// on the same row, is wrapped in `LRI` (LEFT-TO-RIGHT ISOLATE, U+2066) and `PDI` (POP DIRECTIONAL
/// ISOLATE, U+2069), and every segment is anchored with an explicit cursor position.
///
/// Only the isolate controls are used. They advance the cursor by zero columns, while `LRM`, `RLM`, `LRO`
/// and `LRE` take a cell of their own in some terminals and would shift the row.
enum BiDiIsolation {
    static let isolateStart = "\u{2066}"
    static let isolateEnd = "\u{2069}"

    /// Cells that separate panes: light, double, and heavy vertical box-drawing lines.
    private static let verticalBorders: Set<String> = ["│", "║", "┃"]

    /// A run of columns that is written as one unit.
    struct Segment: Equatable {
        var columns: Range<Int>
        var isBorder: Bool
    }

    /// True when a scalar of `grapheme` is a Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, or Mandaic
    /// letter, or an Arabic or Hebrew presentation form.
    static func containsStrongRTL(_ grapheme: String) -> Bool {
        grapheme.unicodeScalars.contains { isStrongRTL($0.value) }
    }

    static func isVerticalBorder(_ grapheme: String) -> Bool {
        verticalBorders.contains(grapheme)
    }

    /// True when a cell of `row` holds strong RTL text.
    static func rowContainsStrongRTL(_ buffer: CellBuffer, row: Int) -> Bool {
        (0..<buffer.size.width).contains { containsStrongRTL(buffer[$0, row].grapheme) }
    }

    /// The columns of `row`, split into text segments and one-cell border segments.
    static func segments(ofRow row: Int, in buffer: CellBuffer) -> [Segment] {
        var result: [Segment] = []
        var start = 0
        for column in 0..<buffer.size.width where isVerticalBorder(buffer[column, row].grapheme) {
            if start < column {
                result.append(Segment(columns: start..<column, isBorder: false))
            }
            result.append(Segment(columns: column..<(column + 1), isBorder: true))
            start = column + 1
        }
        if start < buffer.size.width {
            result.append(Segment(columns: start..<buffer.size.width, isBorder: false))
        }
        return result
    }

    /// True when a cell in `columns` of `row` holds strong RTL text.
    static func containsStrongRTL(_ buffer: CellBuffer, row: Int, columns: Range<Int>) -> Bool {
        columns.contains { containsStrongRTL(buffer[$0, row].grapheme) }
    }

    private static func isStrongRTL(_ value: UInt32) -> Bool {
        (0x0590...0x08FF).contains(value) || (0xFB1D...0xFDFF).contains(value) || (0xFE70...0xFEFF).contains(value)
    }
}
