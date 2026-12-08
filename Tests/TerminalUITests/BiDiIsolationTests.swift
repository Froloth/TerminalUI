@testable import TerminalUI
import Testing

private let isolateStart: Character = "\u{2066}"
private let isolateEnd: Character = "\u{2069}"
/// Directional marks and overrides that take a cell in some terminals and must never be written.
private let forbiddenMarks: [Character] = ["\u{200E}", "\u{200F}", "\u{202D}", "\u{202A}"]
private let arabicGreeting = "مرحبا بالعالم"

/// Writes `text` from `x`, one cell per grapheme, wide graphemes taking two.
private func put(_ text: String, x: Int, y: Int, into buffer: inout CellBuffer) {
    var column = x
    for character in text {
        let width = GraphemeWidth.width(of: character)
        buffer.setCell(Cell(grapheme: String(character), width: UInt8(width)), x: column, y: y)
        column += width
    }
}

/// The top edge of a 30-column box with a title.
private func boxTop(_ title: String) -> String {
    "┌─ " + title + " " + String(repeating: "─", count: 25 - title.count) + "┐"
}

private func cup(row: Int, column: Int) -> String {
    "\u{1B}[\(row + 1);\(column + 1)H"
}

private func grapheme(_ model: ScreenModel, x: Int, y: Int) -> String {
    model.slots[y * model.size.width + x].grapheme
}

/// The text a model shows in `columns` of a row.
private func shown(_ model: ScreenModel, row: Int, columns: Range<Int>) -> String {
    columns.map { grapheme(model, x: $0, y: row) }.joined()
}

/// A split screen: vertical borders on every row, Arabic in the left pane of `rtlRow`, English beside it.
private struct SplitLayout {
    let size: TerminalSize
    let borders: [Int]
    let rtlRow = 2
    let ltrRow = 3

    var leftStart: Int { borders[0] + 1 }
    var rightStart: Int { borders[2] + 1 }

    func buffer() -> CellBuffer {
        var buffer = CellBuffer(size: size)
        for row in 0..<size.height {
            for column in borders {
                buffer.setCell(Cell(grapheme: "│", width: 1), x: column, y: row)
            }
        }
        put(arabicGreeting, x: leftStart + 1, y: rtlRow, into: &buffer)
        put("Status: ready", x: rightStart + 1, y: rtlRow, into: &buffer)
        put("Hello, world", x: leftStart + 1, y: ltrRow, into: &buffer)
        put("Console", x: rightStart + 1, y: ltrRow, into: &buffer)
        return buffer
    }

    /// Borders and right-pane text sit in their exact columns on the RTL row.
    func expectPlacement(_ model: ScreenModel, sourceLocation: SourceLocation = #_sourceLocation) {
        for row in 0..<size.height {
            for column in borders {
                #expect(grapheme(model, x: column, y: row) == "│", sourceLocation: sourceLocation)
            }
        }
        let status = "Status: ready"
        let range = (rightStart + 1)..<(rightStart + 1 + status.count)
        #expect(shown(model, row: rtlRow, columns: range) == status, sourceLocation: sourceLocation)
        let arabic = (leftStart + 1)..<(leftStart + 1 + arabicGreeting.count)
        #expect(shown(model, row: rtlRow, columns: arabic) == arabicGreeting, sourceLocation: sourceLocation)
        #expect(shown(model, row: ltrRow, columns: range.lowerBound..<(range.lowerBound + 7)) == "Console")
    }
}

@Suite("BiDi segment isolation")
struct BiDiIsolationTests {
    @Test("Strong RTL scalars and vertical borders are recognized")
    func classification() {
        #expect(BiDiIsolation.containsStrongRTL("ع"))
        #expect(BiDiIsolation.containsStrongRTL("ש"))
        #expect(BiDiIsolation.containsStrongRTL("\u{FB1D}"))
        #expect(BiDiIsolation.containsStrongRTL("\u{FE70}"))
        #expect(!BiDiIsolation.containsStrongRTL("a"))
        #expect(!BiDiIsolation.containsStrongRTL("한"))
        #expect(!BiDiIsolation.containsStrongRTL("│"))
        #expect(["│", "║", "┃"].allSatisfy(BiDiIsolation.isVerticalBorder))
        #expect(!BiDiIsolation.isVerticalBorder("─"))
        #expect(!BiDiIsolation.isVerticalBorder("|"))
    }

    @Test("A split row with Arabic beside English is isolated per pane", arguments: [
        (cells(80, 24), [0, 47, 48, 79]),
        (cells(132, 38), [0, 87, 88, 131])
    ])
    func mixedSplitRow(size: TerminalSize, borders: [Int]) {
        let layout = SplitLayout(size: size, borders: borders)
        let buffer = layout.buffer()
        let frame = ANSIDiffEncoder.encode(previous: nil, next: buffer)
        let text = frame.text
        // The Arabic pane and the pane to its right are isolated; the LTR row is not.
        #expect(text.count { $0 == isolateStart } == 2)
        #expect(text.count { $0 == isolateEnd } == 2)
        #expect(!text.contains { forbiddenMarks.contains($0) })
        for column in borders {
            #expect(text.contains(cup(row: layout.rtlRow, column: column) + "│"))
        }
        #expect(text.contains(cup(row: layout.rtlRow, column: layout.leftStart) + "\u{2066}"))
        #expect(text.contains(cup(row: layout.rtlRow, column: layout.rightStart) + "\u{2066}"))

        var model = ScreenModel(size: size)
        model.feed(frame.bytes)
        #expect(model.matches(buffer))
        #expect(model.isolates == ["\u{2066}", "\u{2069}", "\u{2066}", "\u{2069}"])
        layout.expectPlacement(model)
    }

    @Test("A multi-line Arabic paragraph beside stacked boxes keeps every border in place")
    func paragraphBesideStackedBoxes() {
        let size = cells(60, 12)
        var buffer = CellBuffer(size: size)
        let paragraph = ["هذه فقرة عربية", "تمتد على عدة", "أسطر بجانب", "صناديق مكدسة"]
        for (index, title) in ["Action log", "Console"].enumerated() {
            let top = index * 6
            put(boxTop(title), x: 30, y: top, into: &buffer)
            for row in (top + 1)..<(top + 5) {
                put("│", x: 30, y: row, into: &buffer)
                put("│", x: 59, y: row, into: &buffer)
                put(paragraph[row - top - 1], x: 1, y: row, into: &buffer)
                put("• entry \(row)", x: 32, y: row, into: &buffer)
            }
            put("└" + String(repeating: "─", count: 28) + "┘", x: 30, y: top + 5, into: &buffer)
        }
        let frame = ANSIDiffEncoder.encode(previous: nil, next: buffer)
        let text = frame.text
        #expect(text.count { $0 == isolateStart } == 16)
        #expect(text.count { $0 == isolateEnd } == 16)
        #expect(!text.contains { forbiddenMarks.contains($0) })

        var model = ScreenModel(size: size)
        model.feed(frame.bytes)
        #expect(model.matches(buffer))
        for row in [1, 2, 3, 4, 7, 8, 9, 10] {
            #expect(text.contains(cup(row: row, column: 0) + "\u{2066}"))
            #expect(text.contains(cup(row: row, column: 30) + "│"))
            #expect(text.contains(cup(row: row, column: 31) + "\u{2066}"))
            #expect(text.contains(cup(row: row, column: 59) + "│"))
            #expect(grapheme(model, x: 30, y: row) == "│")
            #expect(grapheme(model, x: 59, y: row) == "│")
            let entry = "• entry \(row)"
            #expect(shown(model, row: row, columns: 32..<(32 + entry.count)) == entry)
        }
        #expect(shown(model, row: 0, columns: 30..<60) == boxTop("Action log"))
        #expect(shown(model, row: 6, columns: 30..<60) == boxTop("Console"))
        #expect(model.line(11).hasSuffix("└" + String(repeating: "─", count: 28) + "┘"))
    }

    @Test("A partial change on an RTL row rewrites the row with balanced isolates; LTR rows stay minimal")
    func partialUpdate() {
        let layout = SplitLayout(size: cells(80, 24), borders: [0, 47, 48, 79])
        let first = layout.buffer()
        var model = ScreenModel(size: layout.size)
        model.feed(ANSIDiffEncoder.encode(previous: nil, next: first).bytes)

        // One Arabic letter in the left pane changes.
        var second = first
        put("س", x: layout.leftStart + 1, y: layout.rtlRow, into: &second)
        let rewrite = ANSIDiffEncoder.encode(previous: first, next: second)
        expectRewrittenRow(rewrite, layout: layout)
        #expect(rewrite.dirtyCells == 1)
        model.feed(rewrite.bytes)
        #expect(model.matches(second))

        // A wide grapheme replaces two cells of the right pane on the same row.
        var third = second
        put("한", x: layout.rightStart + 1, y: layout.rtlRow, into: &third)
        let wide = ANSIDiffEncoder.encode(previous: second, next: third)
        expectRewrittenRow(wide, layout: layout)
        #expect(wide.dirtyCells == 2)
        model.feed(wide.bytes)
        #expect(model.matches(third))
        for column in layout.borders {
            #expect(grapheme(model, x: column, y: layout.rtlRow) == "│")
        }

        // A change on a pure LTR row takes the plain diff path.
        var fourth = third
        put("ab", x: layout.rightStart + 1, y: layout.ltrRow, into: &fourth)
        let plain = ANSIDiffEncoder.encode(previous: third, next: fourth)
        let begin = ANSIDiffEncoder.beginSynchronizedUpdate
        let end = ANSIDiffEncoder.endSynchronizedUpdate
        #expect(plain.text == "\(begin)\(cup(row: layout.ltrRow, column: layout.rightStart + 1))ab\(end)")
        #expect(!plain.text.contains(isolateStart))
        #expect(!plain.text.contains(isolateEnd))
        #expect(plain.dirtyCells == 2)
        model.feed(plain.bytes)
        #expect(model.matches(fourth))

        // A row with no change emits nothing, RTL or not.
        #expect(ANSIDiffEncoder.encode(previous: fourth, next: fourth) == .empty)
    }

    private func expectRewrittenRow(
        _ frame: ANSIFrame, layout: SplitLayout, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let text = frame.text
        #expect(text.count { $0 == isolateStart } == 2, sourceLocation: sourceLocation)
        #expect(text.count { $0 == isolateEnd } == 2, sourceLocation: sourceLocation)
        #expect(!text.contains { forbiddenMarks.contains($0) }, sourceLocation: sourceLocation)
        for column in layout.borders {
            #expect(text.contains(cup(row: layout.rtlRow, column: column) + "│"), sourceLocation: sourceLocation)
        }
        let rightPane = cup(row: layout.rtlRow, column: layout.rightStart) + "\u{2066}"
        #expect(text.contains(rightPane), sourceLocation: sourceLocation)
        // Only the RTL row is written.
        #expect(!text.contains(cup(row: layout.ltrRow, column: 0)), sourceLocation: sourceLocation)
    }
}
