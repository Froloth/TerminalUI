@testable import TerminalUI
import Testing

private let letters: [Character] = ["a", "b", "c", "d", "e", "f"]

@Suite("Stacks and frames")
struct StackLayoutTests {
    @Test("An HStack hands the remainder of an uneven division to the later subviews")
    func remainderIsKept() async {
        let view = HStack(spacing: 0) {
            Fill("a")
            Fill("b")
            Fill("c")
        }
        let renderer = await TestRenderer.start(view, size: cells(10, 1))
        #expect(await renderer.line(0) == "aaabbbcccc")
        await renderer.shutdown()
    }

    @Test("No cell is dropped for any width and subview count", arguments: 1...6)
    func noCellIsDropped(count: Int) async {
        let view = HStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                Fill(letters[index])
            }
        }
        let renderer = await TestRenderer.start(view, size: cells(1, 1))
        for width in 1...41 {
            await renderer.resize(to: cells(width, 1))
            let line = await renderer.line(0)
            #expect(line.count == width)
            #expect(!line.contains(" "))
            let lengths = letters.prefix(count).map { letter in line.count { $0 == letter } }
            #expect((lengths.max() ?? 0) - (lengths.min() ?? 0) <= 1)
        }
        await renderer.shutdown()
    }

    @Test("A padded spacer stays flexible")
    func paddedSpacer() async {
        let view = HStack {
            Text("a")
            Spacer().padding(1)
            Text("b")
        }
        let renderer = await TestRenderer.start(view, size: cells(12, 2))
        #expect(await renderer.line(0) == "a          b")
        await renderer.shutdown()

        let column = VStack {
            Text("a")
            Spacer().padding(1)
            Text("b")
        }
        let vertical = await TestRenderer.start(column, size: cells(3, 6))
        #expect(await vertical.text == "a\n\n\n\n\nb")
        await vertical.shutdown()
    }

    @Test("The least flexible subview is served first")
    func leastFlexibleFirst() async {
        let view = HStack(spacing: 0) {
            Fill("a")
            Text("xyz")
        }
        let renderer = await TestRenderer.start(view, size: cells(10, 1))
        #expect(await renderer.line(0) == "aaaaaaaxyz")
        await renderer.shutdown()
    }

    @Test("A higher layout priority is served before its siblings, also through modifiers")
    func layoutPriority() async {
        let plain = HStack(spacing: 0) {
            Text("abcdefghij").lineLimit(1)
            Text("0123456789").lineLimit(1).layoutPriority(1)
        }
        let renderer = await TestRenderer.start(plain, size: cells(14, 1))
        #expect(await renderer.line(0) == "abc…0123456789")
        await renderer.shutdown()

        let wrapped = HStack(spacing: 0) {
            Text("abcdefghij").lineLimit(1)
            Text("0123456789").lineLimit(1)
                .layoutPriority(1)
                .padding(.horizontal, 1)
                .background(Color.blue)
                .bold()
        }
        let second = await TestRenderer.start(wrapped, size: cells(14, 1))
        #expect(await second.line(0) == "a… 0123456789")
        await second.shutdown()
    }

    @Test("Stacks align and space their subviews")
    func alignmentAndSpacing() async {
        let column = VStack(alignment: .trailing, spacing: 1) {
            Text("a")
            Text("bcd")
        }
        let renderer = await TestRenderer.start(column, size: cells(8, 4))
        #expect(await renderer.text == "  a\n\nbcd\n")
        await renderer.shutdown()

        let layers = ZStack(alignment: .bottomTrailing) {
            Fill(".").frame(width: 4, height: 2)
            Text("z")
        }
        let stacked = await TestRenderer.start(layers, size: cells(8, 3))
        #expect(await stacked.text == "....\n...z\n")
        await stacked.shutdown()

        let row = HStack(alignment: .bottom, spacing: 2) {
            Fill("|").frame(width: 1, height: 3)
            Text("low")
        }
        let aligned = await TestRenderer.start(row, size: cells(8, 3))
        #expect(await aligned.text == "|\n|\n|  low")
        await aligned.shutdown()
    }

    @Test("A divider follows the axis of its stack")
    func divider() async {
        let column = VStack(spacing: 0) {
            Text("ab")
            Divider()
            Text("cd")
        }
        let renderer = await TestRenderer.start(column.frame(width: 4), size: cells(6, 3))
        #expect(await renderer.text == " ab\n────\n cd")
        await renderer.shutdown()

        let row = HStack(spacing: 0) {
            Text("a")
            Divider()
            Text("b")
        }
        let second = await TestRenderer.start(row, size: cells(6, 2))
        #expect(await second.line(0) == "a│b")
        await second.shutdown()
    }

    @Test("A fixed frame sizes itself and aligns its content")
    func fixedFrame() async {
        let view = Text("x").frame(width: 6, height: 3, alignment: .bottomTrailing)
        let renderer = await TestRenderer.start(view, size: cells(10, 4))
        #expect(await renderer.text == "\n\n     x\n")
        await renderer.shutdown()

        let trailing = Text("abc").frame(maxWidth: .infinity, alignment: .trailing)
        let second = await TestRenderer.start(trailing, size: cells(8, 1))
        #expect(await second.line(0) == "     abc")
        await second.shutdown()
    }

    @Test("A flexible frame uses its ideal size without a proposal and its limits with one")
    func flexibleFrame() async {
        let limited = Fill("#").frame(minWidth: 2, idealWidth: 4, maxWidth: 6, minHeight: 1, maxHeight: 1)
        let view = VStack(alignment: .leading, spacing: 0) {
            limited
            limited.fixedSize()
            limited.frame(width: 1, alignment: .leading)
        }
        let renderer = await TestRenderer.start(view, size: cells(20, 3))
        #expect(await renderer.text == "######\n####\n##")
        await renderer.shutdown()
    }

    @Test("Frame limits are normalized so that minimum <= ideal <= maximum")
    func frameLimits() {
        let limits = FrameLimits(minimum: 8, ideal: 2, maximum: 4)
        #expect(limits.minimum == 8)
        #expect(limits.maximum == 8)
        #expect(limits.ideal == 8)
        let open = FrameLimits(minimum: nil, ideal: 50, maximum: 10)
        #expect(open.ideal == 10)
        #expect(open.proposal(nil) == 10)
        #expect(open.proposal(3) == 3)
        #expect(open.length(child: 4, proposed: 30) == 10)
        #expect(FrameLimits(minimum: -5, ideal: nil, maximum: nil).minimum == 0)
    }

    @Test("fixedSize keeps the ideal size, and clipped cuts what leaves the frame")
    func fixedSizeAndClip() async {
        let view = VStack(alignment: .leading, spacing: 0) {
            Text("hello world").lineLimit(1).frame(width: 5, alignment: .leading)
            Text("hello world").fixedSize().frame(width: 5, alignment: .leading)
            Text("hello world").fixedSize().frame(width: 5, alignment: .leading).clipped()
        }
        let renderer = await TestRenderer.start(view, size: cells(20, 3))
        #expect(await renderer.text == "hell…\nhello world\nhello")
        await renderer.shutdown()
    }
}
