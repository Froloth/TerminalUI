@testable import TerminalUI

/// A minimal terminal. It applies the bytes the encoder writes, so a test can compare what a real terminal
/// would show with the buffer the frame was encoded from.
struct ScreenModel {
    struct Slot: Equatable {
        var grapheme = " "
        /// The SGR sequence that was active when the cell was written.
        var style = "\u{1B}[0m"
    }

    static let defaultStyle = "\u{1B}[0m"

    private(set) var size: TerminalSize
    private(set) var slots: [Slot]
    private(set) var cursor = TerminalPoint.zero
    private(set) var style = Self.defaultStyle
    /// Control data of every Kitty graphics command, in order.
    private(set) var graphics: [String] = []
    private(set) var isSynchronized = false
    /// Cells or graphics written outside a synchronized update.
    private(set) var unsynchronizedWrites = 0
    private(set) var clears = 0
    /// Directional isolate controls received, in order.
    private(set) var isolates: [Unicode.Scalar] = []

    init(size: TerminalSize) {
        self.size = size
        self.slots = Array(repeating: Slot(), count: size.width * size.height)
    }

    mutating func resize(to next: TerminalSize) {
        size = next
        slots = Array(repeating: Slot(), count: next.width * next.height)
    }

    mutating func feed(_ bytes: [UInt8]) {
        let scalars = Array((String(validating: bytes, as: UTF8.self) ?? "").unicodeScalars)
        var index = 0
        var text = String.UnicodeScalarView()
        while index < scalars.count {
            guard scalars[index] == "\u{1B}", index + 1 < scalars.count else {
                text.append(scalars[index])
                index += 1
                continue
            }
            write(String(text))
            text = String.UnicodeScalarView()
            index = scalars[index + 1] == "_" ? graphicsCommand(scalars, from: index) : control(scalars, from: index)
        }
        write(String(text))
    }

    func line(_ row: Int) -> String {
        (0..<size.width).map { slots[row * size.width + $0].grapheme }.joined()
    }

    /// True when the model shows exactly the cells of `buffer`, text and style.
    func matches(_ buffer: CellBuffer) -> Bool {
        guard buffer.size == size else { return false }
        for row in 0..<size.height {
            for column in 0..<size.width {
                var cell = buffer[column, row]
                let slot = slots[row * size.width + column]
                if cell.width == 0, column == 0 || buffer[column - 1, row].width != 2 {
                    // A continuation cell without its lead is shown as a blank.
                    cell.grapheme = " "
                    cell.width = 1
                }
                guard slot.grapheme == cell.grapheme else { return false }
                guard cell.width > 0 else { continue }
                let expected = CellStyle(
                    foreground: cell.foreground, background: cell.background, modifiers: cell.modifiers
                )
                guard slot.style == ANSIDiffEncoder.sgr(expected) else { return false }
            }
        }
        return true
    }

    private mutating func write(_ text: String) {
        for character in text {
            // Directional isolates (U+2066...U+2069) advance the cursor by zero columns, as in Terminal.app.
            if let scalar = character.unicodeScalars.first, (0x2066...0x2069).contains(scalar.value) {
                isolates.append(scalar)
                continue
            }
            let width = GraphemeWidth.width(of: character)
            guard width > 0, cursor.y < size.height, cursor.x + width <= size.width else { continue }
            if !isSynchronized { unsynchronizedWrites += 1 }
            let position = cursor.y * size.width + cursor.x
            slots[position] = Slot(grapheme: String(character), style: style)
            if width == 2 {
                slots[position + 1] = Slot(grapheme: "", style: style)
            }
            cursor.x += width
        }
    }

    /// Applies one CSI sequence and returns the index after it.
    private mutating func control(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var end = start + 2
        while end < scalars.count, !(scalars[end].value >= 0x40 && scalars[end].value <= 0x7E) {
            end += 1
        }
        guard end < scalars.count else { return scalars.count }
        var parameters = String.UnicodeScalarView()
        parameters.append(contentsOf: scalars[(start + 2)..<end])
        apply(final: scalars[end], parameters: String(parameters), raw: scalars[start...end])
        return end + 1
    }

    private mutating func apply(final: Unicode.Scalar, parameters: String, raw: ArraySlice<Unicode.Scalar>) {
        switch final {
        case "H":
            let parts = parameters.split(separator: ";").compactMap { Int($0) }
            cursor = TerminalPoint(x: (parts.count > 1 ? parts[1] : 1) - 1, y: (parts.first ?? 1) - 1)
        case "m":
            var sequence = String.UnicodeScalarView()
            sequence.append(contentsOf: raw)
            style = String(sequence)
        case "J":
            slots = Array(repeating: Slot(), count: slots.count)
            clears += 1
        case "h" where parameters == "?2026":
            isSynchronized = true
        case "l" where parameters == "?2026":
            isSynchronized = false
        default:
            break
        }
    }

    /// Records one APC graphics command and returns the index after its terminator.
    private mutating func graphicsCommand(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var end = start + 2
        while end + 1 < scalars.count, !(scalars[end] == "\u{1B}" && scalars[end + 1] == "\\") {
            end += 1
        }
        var body = String.UnicodeScalarView()
        body.append(contentsOf: scalars[(start + 3)..<min(end, scalars.count)])
        if !isSynchronized { unsynchronizedWrites += 1 }
        graphics.append(String(String(body).prefix { $0 != ";" }))
        return min(end + 2, scalars.count)
    }
}

extension TestRenderer {
    /// A terminal that received every frame written so far.
    func screen(size: TerminalSize) async -> ScreenModel {
        var model = ScreenModel(size: size)
        for frame in await writtenFrames {
            model.feed(frame)
        }
        return model
    }
}
