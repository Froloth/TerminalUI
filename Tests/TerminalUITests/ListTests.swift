import TerminalUI
import Testing

private struct Row: View {
    let index: Int
    let recorder: Recorder
    @State private var taps = 0

    var body: some View {
        let row = index
        let log = recorder
        return Button("row \(row) taps \(taps)") { taps += 1 }
            .task {
                log.record("start \(row)")
                await suspendUntilCancelled()
                log.record("cancel \(row)")
            }
    }
}

private struct Catalog: View {
    static let count = 1000

    let recorder: Recorder

    var body: some View {
        let log = recorder
        return List(0..<Self.count, id: \.self) { index in
            Row(index: index, recorder: log)
        }
    }
}

private struct Feed: View {
    let store: ObservableStore<[Int]>
    var isPinnedToEnd = false

    var body: some View {
        List(store.state, id: \.self) { item in
            Text("item \(item)")
        }
        .defaultScrollAnchor(isPinnedToEnd ? .bottom : nil)
    }
}

private struct Reader: View {
    let anchor: UnitPoint?

    var body: some View {
        let place = anchor
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                Button("jump") { proxy.scrollTo(500, anchor: place) }
                List(0..<1000, id: \.self) { index in
                    Text("item \(index)")
                }
            }
        }
    }
}

private struct Stacks: View {
    var body: some View {
        HStack(alignment: .top, spacing: 2) {
            ScrollView {
                LazyVStack {
                    ForEach(0..<500, id: \.self) { index in
                        Text("lazy \(index)")
                    }
                }
            }
            LazyVStack(alignment: .leading, spacing: 1) {
                Text("plain a")
                Text("plain b")
            }
            List {
                Text("static a")
                Text("static b")
            }
        }
    }
}

@Suite("List")
struct ListTests {
    @Test("A list realizes only the rows near its viewport")
    func lazyRealization() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Catalog(recorder: recorder), size: cells(24, 10))
        #expect(await renderer.line(0) == "row 0 taps 0")
        #expect(await renderer.line(9) == "row 9 taps 0")
        let margin = Int((10 * LazyListMetrics.lazyMargin).rounded(.up))
        #expect(recorder.events.count == 10 + margin)
        #expect(await renderer.profile.evaluatedBodies == 10 + margin + 1)
        #expect(await renderer.activeNodeCount < 200)
        await renderer.press(.end)
        #expect(await renderer.line(9) == "row 999 taps 0")
        await renderer.press(.home)
        #expect(await renderer.line(0) == "row 0 taps 0")
        await renderer.shutdown()
    }

    @Test("Rows keep their state inside lazyKeep and lose it, with their task, beyond it")
    func eviction() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Catalog(recorder: recorder), size: cells(24, 10))
        await renderer.click(x: 0, y: 0)
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(0) == "row 0 taps 2")

        await renderer.press(.pageDown)
        await renderer.press(.pageDown)
        #expect(await renderer.line(0) == "row 20 taps 0")
        #expect(recorder.count(of: "cancel 0") == 0)
        await renderer.press(.home)
        #expect(await renderer.line(0) == "row 0 taps 2")

        let keep = Int((10 * LazyListMetrics.lazyKeep).rounded(.up))
        for _ in 0..<6 {
            await renderer.press(.pageDown)
        }
        #expect(await renderer.line(0) == "row 60 taps 0")
        #expect(recorder.count(of: "cancel 0") == 1)
        #expect(recorder.count(of: "cancel \(60 - keep)") == 0)
        #expect(recorder.count(of: "cancel \(60 - keep - 1)") == 1)
        let alive = recorder.events.count { $0.hasPrefix("start") } - recorder.events.count { $0.hasPrefix("cancel") }
        #expect(alive <= 10 + 2 * keep)
        #expect(await renderer.activeNodeCount <= (10 + 2 * keep) * 6 + 8)

        await renderer.press(.home)
        #expect(await renderer.line(0) == "row 0 taps 0")
        #expect(recorder.count(of: "start 0") == 2)
        await renderer.shutdown()
    }

    @Test("A bottom-anchored list follows appended rows until it is scrolled up, and again at the end")
    func bottomPinned() async {
        let store = ObservableStore(Array(0..<50))
        let renderer = await TestRenderer.start(Feed(store: store, isPinnedToEnd: true), size: cells(12, 5))
        #expect(await renderer.line(4) == "item 49")
        store.update { $0.append(50) }
        await renderer.settle()
        #expect(await renderer.line(4) == "item 50")

        await renderer.scroll(notches: -2, x: 0, y: 0)
        #expect(await renderer.line(4) == "item 44")
        store.update { $0.append(contentsOf: [51, 52, 53]) }
        await renderer.settle()
        #expect(await renderer.line(4) == "item 44")

        await renderer.press(.end)
        #expect(await renderer.line(4) == "item 53")
        store.update { $0.append(54) }
        await renderer.settle()
        #expect(await renderer.line(4) == "item 54")

        await renderer.scroll(notches: -1, x: 0, y: 0)
        await renderer.scroll(notches: 1, x: 0, y: 0)
        store.update { $0.append(55) }
        await renderer.settle()
        #expect(await renderer.line(4) == "item 55")
        await renderer.shutdown()
    }

    @Test("A list that is not anchored to the bottom stays where it is when rows are appended")
    func topAnchored() async {
        let store = ObservableStore(Array(0..<3))
        let renderer = await TestRenderer.start(Feed(store: store), size: cells(12, 5))
        #expect(await renderer.text == "item 0\nitem 1\nitem 2\n\n")
        store.update { $0.append(contentsOf: 3..<40) }
        await renderer.settle()
        #expect(await renderer.line(0) == "item 0")
        store.state = []
        await renderer.settle()
        #expect(await renderer.text == "\n\n\n\n")
        await renderer.shutdown()
    }

    @Test("A reader scrolls a list to a row", arguments: [
        Jump(target: 500, anchor: .top, expected: "item 500"),
        Jump(target: 500, anchor: .bottom, expected: "item 497"),
        Jump(target: 500, anchor: .center, expected: "item 499"),
        Jump(target: 500, anchor: nil, expected: "item 497")
    ])
    func scrollToRow(jump: Jump) async {
        let renderer = await TestRenderer.start(Reader(anchor: jump.anchor), size: cells(12, 5))
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == jump.expected)
        await renderer.shutdown()
    }

    @Test("LazyVStack is lazy inside a scroll view, a plain column elsewhere, and a static list scrolls")
    func lazyStackAndStaticList() async {
        let renderer = await TestRenderer.start(Stacks(), size: cells(40, 4))
        // The plain column takes its seven cells; the two scroll views share the other 29 as 14 and 15.
        let gap = String(repeating: " ", count: 10)
        #expect(await renderer.line(0) == "lazy 0\(gap)plain a  static a")
        #expect(await renderer.line(1) == "lazy 1\(gap)         static b")
        #expect(await renderer.line(2) == "lazy 2\(gap)plain b")
        #expect(await renderer.activeNodeCount < 100)
        await renderer.scroll(notches: 2, x: 1, y: 1)
        #expect(await renderer.line(0) == "lazy 6\(gap)plain a  static a")
        await renderer.shutdown()
    }
}
