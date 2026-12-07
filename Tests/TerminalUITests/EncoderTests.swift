@testable import TerminalUI
import Testing

private let palette: [Color] = [
    .default, .red, .brightBlue, .secondary, .accentColor, .palette(200), .rgb(red: 10, green: 20, blue: 30), .white
]
private let attributes: [FontModifiers] = [
    [], .bold, .dim, .italic, .underline, .inverse, .strikethrough, [.bold, .underline], [.italic, .inverse, .dim]
]
private let glyphs = ["a", "Z", " ", "한", "👍", "─", "é", "•"]

private func randomBuffer(size: TerminalSize, using generator: inout SeededGenerator) -> CellBuffer {
    var buffer = CellBuffer(size: size)
    for _ in 0..<Int.random(in: 0...(size.area * 2), using: &generator) {
        let grapheme = glyphs[Int.random(in: 0..<glyphs.count, using: &generator)]
        let width = GraphemeWidth.width(of: grapheme)
        let column = Int.random(in: 0..<size.width, using: &generator)
        let row = Int.random(in: 0..<size.height, using: &generator)
        guard column + width <= size.width else { continue }
        if width == 2, buffer[column + 1, row].width == 2 {
            // Like the painter: a wide grapheme never leaves half of the one it lands on.
            buffer.setCell(.blank, x: column + 1, y: row)
        }
        let cell = Cell(
            grapheme: grapheme,
            width: UInt8(width),
            foreground: palette[Int.random(in: 0..<palette.count, using: &generator)],
            background: palette[Int.random(in: 0..<palette.count, using: &generator)],
            modifiers: attributes[Int.random(in: 0..<attributes.count, using: &generator)]
        )
        buffer.setCell(cell, x: column, y: row)
    }
    return buffer
}

private func differingCells(_ lhs: CellBuffer, _ rhs: CellBuffer) -> Int {
    var count = 0
    for row in 0..<lhs.size.height {
        for column in 0..<lhs.size.width where lhs[column, row] != rhs[column, row] {
            count += 1
        }
    }
    return count
}

@Suite("ANSI diff encoder")
struct EncoderTests {
    @Test("A terminal that applies the encoded frames shows the buffers", arguments: 0..<40)
    func roundTrip(seed: Int) {
        var generator = SeededGenerator(seed: UInt64(seed))
        var size = cells(Int.random(in: 2...24, using: &generator), Int.random(in: 1...8, using: &generator))
        var model = ScreenModel(size: size)
        var previous: CellBuffer?
        for step in 0..<12 {
            if step == 6 {
                size = cells(size.width + 3, size.height + 1)
                model.resize(to: size)
            }
            let next = randomBuffer(size: size, using: &generator)
            let frame = ANSIDiffEncoder.encode(previous: previous, next: next)
            model.feed(frame.bytes)
            #expect(model.matches(next))
            if let previous, previous.size == next.size {
                #expect(frame.dirtyCells == differingCells(previous, next))
            }
            #expect(ANSIDiffEncoder.encode(previous: next, next: next).isEmpty)
            previous = next
        }
        #expect(model.unsynchronizedWrites == 0)
        #expect(!model.isSynchronized)
        #expect(model.clears == 2)
    }

    @Test("A frame is one synchronized update, and an unchanged frame is empty")
    func synchronizedUpdate() {
        var buffer = CellBuffer(size: cells(10, 2))
        buffer.writeASCII("hello", origin: .zero, foreground: .red, modifiers: .bold)
        let first = ANSIDiffEncoder.encode(previous: nil, next: buffer)
        #expect(first.text.hasPrefix(ANSIDiffEncoder.beginSynchronizedUpdate))
        #expect(first.text.hasSuffix(ANSIDiffEncoder.endSynchronizedUpdate))
        #expect(first.text.contains("\u{1B}[2J"))
        #expect(first.text.contains("\u{1B}[0;1;31mhello"))
        #expect(first.dirtyCells == 5)
        #expect(ANSIDiffEncoder.encode(previous: buffer, next: buffer) == .empty)
        #expect(ANSIFrame.empty.isEmpty)
    }

    @Test("Only changed cells are written, with one cursor move per run")
    func minimalDiff() {
        var old = CellBuffer(size: cells(40, 5))
        for row in 0..<5 {
            old.writeASCII(String(repeating: "x", count: 40), origin: TerminalPoint(x: 0, y: row))
        }
        var new = old
        new.writeASCII("ab", origin: TerminalPoint(x: 7, y: 3))
        let frame = ANSIDiffEncoder.encode(previous: old, next: new)
        let begin = ANSIDiffEncoder.beginSynchronizedUpdate
        let end = ANSIDiffEncoder.endSynchronizedUpdate
        #expect(frame.text == "\(begin)\u{1B}[4;8Hab\(end)")
        #expect(frame.dirtyCells == 2)
    }

    @Test("A continuation cell that lost its lead is written as a blank")
    func orphanContinuation() {
        let size = cells(5, 1)
        var old = CellBuffer(size: size)
        old.writeASCII("abcde", origin: .zero)
        var new = old
        new.setCell(Cell(grapheme: "한", width: 2), x: 2, y: 0)
        new.setCell(Cell(grapheme: "글", width: 2), x: 1, y: 0)
        #expect(new[3, 0] == .continuation)
        var model = ScreenModel(size: size)
        model.feed(ANSIDiffEncoder.encode(previous: nil, next: old).bytes)
        model.feed(ANSIDiffEncoder.encode(previous: old, next: new).bytes)
        #expect(model.line(0) == "a글 e")
        #expect(model.matches(new))
    }

    @Test("Painting a wide grapheme over half of another leaves no half grapheme behind")
    func paintedBuffersAreWellFormed() async {
        let view = ZStack(alignment: .leading) {
            Text("한글한글")
            Text("가").padding(.leading, 1)
            Text("나").padding(.leading, 5)
        }
        let renderer = await TestRenderer.start(view, size: cells(10, 1))
        let buffer = await renderer.buffer
        for column in 0..<10 {
            let cell = buffer[column, 0]
            if cell.width == 2 {
                #expect(buffer[column + 1, 0].width == 0)
            } else if cell.width == 0 {
                #expect(buffer[column - 1, 0].width == 2)
            }
        }
        #expect(await renderer.line(0) == " 가  나")
        #expect(await renderer.screen(size: cells(10, 1)).matches(buffer))
        await renderer.shutdown()
    }

    @Test("Styles are restored to the default at the end of a frame")
    func styleReset() {
        var buffer = CellBuffer(size: cells(4, 1))
        buffer.writeASCII("a", origin: .zero, background: .palette(9))
        let frame = ANSIDiffEncoder.encode(previous: CellBuffer(size: cells(4, 1)), next: buffer)
        let begin = ANSIDiffEncoder.beginSynchronizedUpdate
        let end = ANSIDiffEncoder.endSynchronizedUpdate
        #expect(frame.text == "\(begin)\u{1B}[1;1H\u{1B}[0;48;5;9ma\u{1B}[0m\(end)")
    }

    @Test("Every color and attribute has its SGR parameters", arguments: [
        (Color.red, "31", "41"), (Color.brightCyan, "96", "106"), (Color.secondary, "90", "100"),
        (Color.palette(42), "38;5;42", "48;5;42"), (Color.rgb(red: 1, green: 2, blue: 3), "38;2;1;2;3", "48;2;1;2;3"),
        (Color.default, "", ""), (Color.primary, "", "")
    ])
    func colors(color: Color, foreground: String, background: String) {
        #expect(color.sgrParameters(isBackground: false).map(String.init).joined(separator: ";") == foreground)
        #expect(color.sgrParameters(isBackground: true).map(String.init).joined(separator: ";") == background)
        let all: FontModifiers = [.bold, .dim, .italic, .underline, .inverse, .strikethrough, .monospacedDigit]
        #expect(ANSIDiffEncoder.sgr(CellStyle(modifiers: all)) == "\u{1B}[0;1;2;3;4;7;9m")
    }

    @Test("A whole interactive session replays to the last painted buffer")
    func sessionReplay() async {
        let store = ObservableStore(Array(0..<60))
        let view = VStack(alignment: .leading, spacing: 0) {
            Text("한글 header 👍").bold().foregroundStyle(.cyan)
            List(store.state, id: \.self) { item in
                Text("item \(item)").foregroundStyle(item.isMultiple(of: 2) ? .green : .default)
            }
            .border(.rounded, title: "list")
        }
        let renderer = await TestRenderer.start(view, size: cells(24, 9))
        await renderer.scroll(notches: 3, x: 2, y: 3)
        store.update { $0.removeFirst(4) }
        await renderer.settle()
        await renderer.press(.end)
        await renderer.press(.pageUp)
        let model = await renderer.screen(size: cells(24, 9))
        #expect(model.matches(await renderer.buffer))
        #expect(model.unsynchronizedWrites == 0)
        #expect(model.line(0).hasPrefix("한글 header 👍"))
        await renderer.shutdown()
    }
}
