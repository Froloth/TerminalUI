/// The bytes that turn the previous frame into the next one.
public struct ANSIFrame: Sendable, Equatable {
    public static let empty = Self(bytes: [], dirtyCells: 0)

    public var bytes: [UInt8]
    /// Cells that differ from the previous frame.
    public var dirtyCells: Int

    public var isEmpty: Bool { bytes.isEmpty }
    public var text: String { String(validating: bytes, as: UTF8.self) ?? "" }
}

/// Encodes the difference between two cell buffers as cursor moves, SGR changes, text, and Kitty graphics
/// commands.
///
/// A frame is wrapped in `DECSET 2026` (synchronized update), so a terminal that supports it shows the
/// frame at once. Only cells that changed are written. The cursor is moved only when the next changed cell
/// is not where the cursor already is, and an SGR sequence is sent only when the style changes. Every frame
/// starts and ends with default attributes.
public enum ANSIDiffEncoder {
    public static let beginSynchronizedUpdate = "\u{1B}[?2026h"
    public static let endSynchronizedUpdate = "\u{1B}[?2026l"
    static let clearScreen = "\u{1B}[0m\u{1B}[2J"

    /// Encodes a frame without a session. Images the previous buffer placed count as already transmitted.
    public static func encode(previous: CellBuffer?, next: CellBuffer) -> ANSIFrame {
        var kitty = KittyPlaneEncoder(transmitted: previous?.kittyPlacements ?? [])
        return encode(previous: previous, next: next, kitty: &kitty)
    }

    /// - Parameters:
    ///   - previous: The buffer the terminal shows now. `nil`, or a buffer of another size, clears the screen
    ///     first.
    ///   - clearsPlacements: The terminal may show image placements that `previous` does not list. They are
    ///     deleted when the screen is cleared.
    static func encode(
        previous: CellBuffer?, next: CellBuffer, kitty: inout KittyPlaneEncoder, clearsPlacements: Bool = false
    ) -> ANSIFrame {
        var writer = Writer()
        var base = previous ?? CellBuffer(size: next.size)
        var shown = previous?.kittyPlacements ?? []
        if previous?.size != next.size {
            writer.output += clearScreen
            if !shown.isEmpty || clearsPlacements { writer.output += KittyPlaneEncoder.deleteAllPlacements }
            base = CellBuffer(size: next.size)
            shown = []
        }
        var dirty = 0
        for row in 0..<next.size.height {
            let isolates = BiDiIsolation.rowContainsStrongRTL(next, row: row)
                || BiDiIsolation.rowContainsStrongRTL(base, row: row)
            dirty += isolates
                ? writer.writeIsolatedRow(row, from: base, to: next)
                : writer.writeRow(row, from: base, to: next)
        }
        writer.setStyle(CellStyle())
        writer.output += kitty.encode(previous: shown, next: next.kittyPlacements)
        guard !writer.output.isEmpty else { return .empty }
        let text = beginSynchronizedUpdate + writer.output + endSynchronizedUpdate
        return ANSIFrame(bytes: Array(text.utf8), dirtyCells: dirty)
    }

    /// The SGR sequence that selects `style` starting from any state.
    static func sgr(_ style: CellStyle) -> String {
        var parameters = [0]
        parameters += sgrAttributes.filter { style.modifiers.contains($0.modifier) }.map(\.parameter)
        parameters += style.foreground.sgrParameters(isBackground: false)
        parameters += style.background.sgrParameters(isBackground: true)
        return "\u{1B}[" + parameters.map(String.init).joined(separator: ";") + "m"
    }

    private struct Attribute {
        var modifier: FontModifiers
        var parameter: Int
    }

    private static let sgrAttributes = [
        Attribute(modifier: .bold, parameter: 1),
        Attribute(modifier: .dim, parameter: 2),
        Attribute(modifier: .italic, parameter: 3),
        Attribute(modifier: .underline, parameter: 4),
        Attribute(modifier: .inverse, parameter: 7),
        Attribute(modifier: .strikethrough, parameter: 9)
    ]

    private struct Writer {
        var output = ""
        /// Where the terminal cursor is, when that is known.
        var cursor: TerminalPoint?
        var style = CellStyle()

        /// Writes the changed cells of one row and returns how many cells differ.
        mutating func writeRow(_ row: Int, from base: CellBuffer, to next: CellBuffer) -> Int {
            var dirty = 0
            var column = 0
            let width = next.size.width
            while column < width {
                let cell = Self.shown(next, column, row)
                if cell == Self.shown(base, column, row) {
                    column += 1
                    continue
                }
                dirty += 1
                if cell.width == 0 {
                    // Its lead cell changed too and was written with it.
                    column += 1
                    continue
                }
                move(to: TerminalPoint(x: column, y: row))
                setStyle(CellStyle(foreground: cell.foreground, background: cell.background, modifiers: cell.modifiers))
                output.append(cell.grapheme)
                let span = max(1, Int(cell.width))
                let isSecondHalfDirty = span == 2 && column + 1 < width
                    && Self.shown(next, column + 1, row) != Self.shown(base, column + 1, row)
                if isSecondHalfDirty {
                    dirty += 1
                }
                column += span
                // After the last column the cursor position depends on the terminal's wrap mode.
                cursor = column < width ? TerminalPoint(x: column, y: row) : nil
            }
            return dirty
        }

        /// Writes a row that holds RTL text, now or in `base`, and returns how many cells differ.
        ///
        /// A terminal may reorder the whole line, so when any cell changed every segment of the row is written
        /// again from an explicit cursor position. A text segment that holds RTL text, or follows one, is
        /// wrapped in an isolate.
        mutating func writeIsolatedRow(_ row: Int, from base: CellBuffer, to next: CellBuffer) -> Int {
            let dirty = (0..<next.size.width).count { Self.shown(next, $0, row) != Self.shown(base, $0, row) }
            guard dirty > 0 else { return 0 }
            var followsRTL = false
            for segment in BiDiIsolation.segments(ofRow: row, in: next) {
                let isRTL = !segment.isBorder
                    && BiDiIsolation.containsStrongRTL(next, row: row, columns: segment.columns)
                writeSegment(segment.columns, row: row, of: next, isolated: isRTL || (followsRTL && !segment.isBorder))
                followsRTL = followsRTL || isRTL
            }
            return dirty
        }

        /// Writes every cell of a segment. The cursor is left unknown, so the next write anchors itself.
        private mutating func writeSegment(_ columns: Range<Int>, row: Int, of next: CellBuffer, isolated: Bool) {
            cursor = nil
            move(to: TerminalPoint(x: columns.lowerBound, y: row))
            if isolated { output += BiDiIsolation.isolateStart }
            for column in columns {
                let cell = Self.shown(next, column, row)
                // A continuation cell was written with its lead.
                guard cell.width > 0 else { continue }
                setStyle(CellStyle(foreground: cell.foreground, background: cell.background, modifiers: cell.modifiers))
                output.append(cell.grapheme)
            }
            if isolated { output += BiDiIsolation.isolateEnd }
            cursor = nil
        }

        /// The cell a terminal shows at a position. A continuation cell whose lead was overwritten shows as
        /// a blank, and it is compared and written as one, so the terminal never keeps half a grapheme.
        private static func shown(_ buffer: CellBuffer, _ column: Int, _ row: Int) -> Cell {
            var cell = buffer[column, row]
            if cell.width == 0, column == 0 || buffer[column - 1, row].width != 2 {
                cell.grapheme = " "
                cell.width = 1
            }
            return cell
        }

        mutating func move(to point: TerminalPoint) {
            guard cursor != point else { return }
            output += "\u{1B}[\(point.y + 1);\(point.x + 1)H"
            cursor = point
        }

        mutating func setStyle(_ next: CellStyle) {
            guard style != next else { return }
            output += ANSIDiffEncoder.sgr(next)
            style = next
        }
    }
}

extension Color {
    private static let paletteOffsets: [Color: Int] = [
        .black: 0, .red: 1, .green: 2, .yellow: 3, .blue: 4, .magenta: 5, .cyan: 6, .white: 7,
        .brightBlack: 60, .brightRed: 61, .brightGreen: 62, .brightYellow: 63,
        .brightBlue: 64, .brightMagenta: 65, .brightCyan: 66, .brightWhite: 67,
        .secondary: 60, .tertiary: 60, .accentColor: 6
    ]

    /// SGR parameters that select this color. The default and primary colors need none after a reset.
    func sgrParameters(isBackground: Bool) -> [Int] {
        let base = isBackground ? 40 : 30
        if let offset = Self.paletteOffsets[self] { return [base + offset] }
        switch self {
        case .palette(let index): return [base + 8, 5, Int(index)]
        case let .rgb(red, green, blue): return [base + 8, 2, Int(red), Int(green), Int(blue)]
        default: return []
        }
    }
}
