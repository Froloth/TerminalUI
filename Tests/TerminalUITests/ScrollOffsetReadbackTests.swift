import Synchronization
import TerminalUI
import Testing

/// The offsets a scroll view reported, in order.
private final class Offsets: Sendable {
    private let storage = Mutex<[Int]>([])

    var values: [Int] {
        storage.withLock { $0 }
    }

    func append(_ offset: Int) {
        storage.withLock { $0.append(offset) }
    }

    func removeAll() {
        storage.withLock { $0.removeAll() }
    }
}

enum ScrollContainer: String, CaseIterable, Sendable {
    case scrollView
    case lazyScrollView
    case dataList
    case fixedList
}

/// Thirty one-line rows inside the container under test.
private struct Subject: View {
    let container: ScrollContainer
    let offsets: Offsets

    var body: some View {
        let log = offsets
        return content.onScrollOffsetChange { offset in log.append(offset) }
    }

    @ViewBuilder private var content: some View {
        switch container {
        case .scrollView:
            ScrollView { VStack(alignment: .leading, spacing: 0) { rows } }
        case .lazyScrollView:
            ScrollView { LazyVStack(alignment: .leading) { rows } }
        case .dataList:
            List(0..<30, id: \.self) { row in Text("row \(row)") }
        case .fixedList:
            List { VStack(alignment: .leading, spacing: 0) { rows } }
        }
    }

    private var rows: some View {
        ForEach(0..<30, id: \.self) { row in Text("row \(row)") }
    }
}

/// A list whose rows are three lines tall, with a button that scrolls row `target` to the top.
private struct TallList: View {
    let target: Int
    let offsets: Offsets

    var body: some View {
        let log = offsets
        let row = target
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                Button("jump") { proxy.scrollTo(row, anchor: .top) }
                List(0..<20, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 0) {
                        Text("item \(index)")
                        Text("  a")
                        Text("  b")
                    }
                }
                .onScrollOffsetChange { offset in log.append(offset) }
            }
        }
    }
}

/// A list of one-line rows with a button that scrolls row `target` to the top.
private struct Jumper: View {
    let target: Int
    let offsets: Offsets

    var body: some View {
        let log = offsets
        let row = target
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                Button("jump") { proxy.scrollTo(row, anchor: .top) }
                List(0..<1000, id: \.self) { index in Text("item \(index)") }
                    .onScrollOffsetChange { offset in log.append(offset) }
            }
        }
    }
}

/// Shows the reported offset through state written by the action itself.
private struct Tracker: View {
    @State private var top = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("top \(top)")
            List(0..<30, id: \.self) { row in Text("row \(row)") }
                .onScrollOffsetChange { offset in top = offset }
        }
    }
}

/// An outer scroll view with the action and an inner one without it.
private struct Nested: View {
    let offsets: Offsets

    var body: some View {
        let log = offsets
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(0..<10, id: \.self) { row in Text("inner \(row)") }
                    }
                }
                .frame(height: 3)
                ForEach(0..<10, id: \.self) { row in Text("outer \(row)") }
            }
        }
        .onScrollOffsetChange { offset in log.append(offset) }
    }
}

@Suite("Scroll offset readback")
struct ScrollOffsetReadbackTests {
    @Test("The wheel and keys report the exact top row", arguments: ScrollContainer.allCases)
    func wheelAndKeys(container: ScrollContainer) async {
        let offsets = Offsets()
        let renderer = await TestRenderer.start(Subject(container: container, offsets: offsets), size: cells(10, 5))
        #expect(offsets.values.isEmpty)
        await renderer.scroll(notches: 1, x: 1, y: 1)
        #expect(offsets.values == [3])
        await renderer.press(.downArrow)
        await renderer.press(.downArrow)
        #expect(offsets.values == [3, 4, 5])
        #expect(await renderer.line(0) == "row 5")
        await renderer.scroll(notches: -1, x: 1, y: 1)
        #expect(offsets.values == [3, 4, 5, 2])
        #expect(await renderer.line(0) == "row 2")
        await renderer.shutdown()
    }

    @Test("Scrolling past either end reports the clamped end once", arguments: ScrollContainer.allCases)
    func clampsAndDeduplicates(container: ScrollContainer) async {
        let offsets = Offsets()
        let renderer = await TestRenderer.start(Subject(container: container, offsets: offsets), size: cells(10, 5))
        await renderer.scroll(notches: -3, x: 1, y: 1)
        await renderer.press(.upArrow)
        await renderer.press(.home)
        #expect(offsets.values.isEmpty)
        await renderer.scroll(notches: 20, x: 1, y: 1)
        #expect(offsets.values.last == 25)
        #expect(offsets.values.allSatisfy { (0...25).contains($0) })
        #expect(await renderer.line(4) == "row 29")
        offsets.removeAll()
        await renderer.scroll(notches: 4, x: 1, y: 1)
        await renderer.press(.downArrow)
        await renderer.press(.pageDown)
        await renderer.press(.end)
        await renderer.settle()
        #expect(offsets.values.isEmpty)
        await renderer.scroll(notches: -20, x: 1, y: 1)
        #expect(offsets.values.last == 0)
        #expect(offsets.values.allSatisfy { (0...25).contains($0) })
        offsets.removeAll()
        await renderer.press(.home)
        await renderer.resize(to: cells(12, 5))
        #expect(offsets.values.isEmpty)
        await renderer.shutdown()
    }

    @Test("A programmatic scroll to a row reports its index once")
    func programmaticScroll() async {
        let offsets = Offsets()
        let renderer = await TestRenderer.start(Jumper(target: 500, offsets: offsets), size: cells(12, 5))
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(offsets.values == [500])
        #expect(await renderer.line(1) == "item 500")
        await renderer.press(.return)
        #expect(offsets.values == [500])
        await renderer.shutdown()

        let end = Offsets()
        let clamped = await TestRenderer.start(Jumper(target: 999, offsets: end), size: cells(12, 5))
        await clamped.press(.tab)
        await clamped.press(.return)
        // Four rows fit below the button, so the last row can be no higher than the top of row 996.
        #expect(end.values == [996])
        #expect(await clamped.line(4) == "item 999")
        await clamped.shutdown()
    }

    @Test("A list of tall rows reports item indices, not content rows")
    func tallRowsReportIndices() async {
        let offsets = Offsets()
        let renderer = await TestRenderer.start(TallList(target: 7, offsets: offsets), size: cells(12, 7))
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(offsets.values == [7])
        #expect(await renderer.line(1) == "item 7")
        await renderer.scroll(notches: 1, x: 1, y: 3)
        #expect(offsets.values == [7, 8])
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(offsets.values == [7, 8, 7])
        await renderer.shutdown()
    }

    @Test("The action may write state; the next render reports nothing again")
    func actionWritesState() async {
        let renderer = await TestRenderer.start(Tracker(), size: cells(10, 6))
        #expect(await renderer.line(0) == "top 0")
        await renderer.scroll(notches: 1, x: 1, y: 2)
        #expect(await renderer.line(0) == "top 3")
        #expect(await renderer.line(1) == "row 3")
        await renderer.press(.end)
        #expect(await renderer.line(0) == "top 25")
        #expect(await renderer.line(5) == "row 29")
        await renderer.shutdown()
    }

    @Test("A scroll view nested inside the reporting one does not report")
    func nestedScrollViewIsSilent() async {
        let offsets = Offsets()
        let renderer = await TestRenderer.start(Nested(offsets: offsets), size: cells(10, 6))
        await renderer.scroll(notches: 1, x: 1, y: 0)
        #expect(await renderer.line(0) == "inner 3")
        #expect(offsets.values.isEmpty)
        await renderer.scroll(notches: 1, x: 1, y: 4)
        #expect(offsets.values == [3])
        await renderer.shutdown()
    }
}
