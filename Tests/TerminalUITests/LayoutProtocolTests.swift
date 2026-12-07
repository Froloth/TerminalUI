@testable import TerminalUI
import Testing

/// A leaf that reports every proposal it is measured with and is at most six cells wide.
private struct ProbeLayout: Layout {
    let recorder: Recorder

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout Void) -> TerminalSize {
        recorder.record(proposal.width.map(String.init) ?? "nil")
        return TerminalSize(width: min(proposal.width ?? 6, 6), height: 1)
    }

    func placeSubviews(
        in _: TerminalRect, proposal _: ProposedViewSize, subviews _: Subviews, cache _: inout Void
    ) {}
}

/// Places each subview one row lower and to the right of the one before it.
private struct Diagonal: Layout {
    struct Cache {
        var sizes: [TerminalSize]
    }

    let recorder: Recorder

    func makeCache(subviews: Subviews) -> Cache {
        recorder.record("makeCache")
        return Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func sizeThatFits(proposal _: ProposedViewSize, subviews _: Subviews, cache: inout Cache) -> TerminalSize {
        TerminalSize(width: cache.sizes.reduce(0) { $0 + $1.width }, height: cache.sizes.count)
    }

    func placeSubviews(
        in bounds: TerminalRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) {
        var column = bounds.minX
        for (row, subview) in subviews.enumerated() {
            subview.place(at: TerminalPoint(x: column, y: bounds.minY + row), proposal: .unspecified)
            column += cache.sizes[row].width
        }
    }
}

private struct Column: LayoutValueKey {
    static let defaultValue = 0
}

/// Places each subview at the column its `Column` layout value names and records its priority.
private struct ColumnLayout: Layout {
    let recorder: Recorder

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout Void) -> TerminalSize {
        proposal.replacingUnspecifiedDimensions(by: TerminalSize(width: 12, height: 1))
    }

    func placeSubviews(
        in bounds: TerminalRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void
    ) {
        for subview in subviews {
            recorder.record("priority \(subview.priority) width \(subview.dimensions(in: .unspecified).width)")
            let position = TerminalPoint(x: bounds.minX + subview[Column.self], y: bounds.minY)
            subview.place(at: position, anchor: .topLeading, proposal: .unspecified)
        }
    }
}

/// Places its one subview with its bottom-right corner at the container's bottom-right corner.
private struct CornerLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout Void) -> TerminalSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(
        in bounds: TerminalRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout Void
    ) {
        let corner = TerminalPoint(x: bounds.maxX, y: bounds.maxY)
        subviews.first?.place(at: corner, anchor: .bottomTrailing, proposal: .unspecified)
    }
}

private struct Ticker: View {
    @State private var count = 9

    var body: some View {
        Button("tick \(count)") { count += 1 }
    }
}

private struct Board: View {
    static let rows = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Ticker().frame(width: 12, height: 1, alignment: .leading)
            ForEach(0..<Self.rows, id: \.self) { row in
                Text("row \(row)")
            }
        }
    }
}

@Suite("Layout protocol")
struct LayoutProtocolTests {
    @Test("A stack probes a subview's minimum and maximum, then offers its share")
    func stackProbes() async {
        let recorder = Recorder()
        let view = HStack(spacing: 0) {
            ProbeLayout(recorder: recorder) { EmptyView() }
            Text("xy")
        }
        let renderer = await TestRenderer.start(view, size: cells(20, 1))
        #expect(recorder.events.prefix(3) == ["0", "\(LayoutLimits.infinityDimension)", "18"])
        #expect(await renderer.line(0) == "      xy")
        await renderer.shutdown()
    }

    @Test("With no proposal a stack asks its subviews for their ideal size")
    func idealProbe() async {
        let recorder = Recorder()
        let view = HStack(spacing: 0) {
            ProbeLayout(recorder: recorder) { EmptyView() }
            Text("xy")
        }
        let renderer = await TestRenderer.start(view.fixedSize(), size: cells(20, 1))
        #expect(recorder.events.first == "nil")
        #expect(await renderer.line(0) == "      xy")
        await renderer.shutdown()
    }

    @Test("A custom layout places its subviews and builds its cache once")
    func customLayout() async {
        let recorder = Recorder()
        let view = Diagonal(recorder: recorder) {
            Text("ab")
            Text("cd")
            Text("ef")
        }
        let renderer = await TestRenderer.start(view, size: cells(10, 4))
        #expect(await renderer.text == "ab\n  cd\n    ef\n")
        #expect(recorder.count(of: "makeCache") == 1)
        await renderer.resize(to: cells(12, 4))
        #expect(recorder.count(of: "makeCache") == 1)
        await renderer.shutdown()
    }

    @Test("Layout values and priorities pass through padding, background, overlay, border, and styling")
    func traitsPassThroughModifiers() async {
        let recorder = Recorder()
        let view = ColumnLayout(recorder: recorder) {
            Text("a")
                .layoutValue(key: Column.self, value: 5)
                .layoutPriority(2)
                .padding(.trailing, 1)
                .background(Color.blue)
                .overlay(EmptyView())
                .bold()
            Text("b").layoutPriority(-1).border(.single)
        }
        let renderer = await TestRenderer.start(view, size: cells(12, 3))
        #expect(await renderer.line(0) == "┌─┐  a")
        #expect(recorder.events.suffix(2) == ["priority 2.0 width 2", "priority -1.0 width 3"])
        await renderer.shutdown()
    }

    @Test("A subview is placed by the anchor it is given")
    func placementAnchor() async {
        let renderer = await TestRenderer.start(CornerLayout { Text("end") }, size: cells(8, 3))
        #expect(await renderer.text == "\n\n     end")
        await renderer.shutdown()
    }

    @Test("Infinite lengths saturate instead of overflowing")
    func infinity() async {
        #expect(LayoutMath.add(.infinity, .infinity) == .infinity)
        #expect(LayoutMath.add(.max, 5) == .infinity)
        #expect(LayoutMath.subtract(.infinity, 7) == .infinity)
        #expect(LayoutMath.subtract(3, 7) == 0)
        #expect(Int.infinity == LayoutLimits.infinityDimension)
        #expect(ProposedViewSize.infinity.inset(by: EdgeInsets(.all, 3)).width == .infinity)

        let view = Fill("x")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(1)
            .border(.single)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        let renderer = await TestRenderer.start(view, size: cells(8, 5))
        #expect(await renderer.text == "┌──────┐\n│      │\n│ xxxx │\n│      │\n└──────┘")
        await renderer.shutdown()
    }

    @Test("Nested spacers push content to the far corner")
    func nestedSpacers() async {
        let view = VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 0) {
                Spacer()
                Text("z")
            }
        }
        let renderer = await TestRenderer.start(view, size: cells(6, 3))
        #expect(await renderer.text == "\n\n     z")
        await renderer.shutdown()
    }

    @Test("The proposal cache of a node keeps the sixteen most recently used sizes")
    func sizeCache() {
        var cache = SizeCache()
        for width in 0..<SizeCache.capacity {
            cache.insert(ProposedViewSize(width: width, height: 1), TerminalSize(width: width, height: 1))
        }
        #expect(cache.count == 16)
        #expect(cache.value(for: ProposedViewSize(width: 0, height: 1)) == TerminalSize(width: 0, height: 1))
        cache.insert(ProposedViewSize(width: 99, height: 1), TerminalSize(width: 99, height: 1))
        #expect(cache.count == 16)
        #expect(cache.value(for: ProposedViewSize(width: 1, height: 1)) == nil)
        #expect(cache.value(for: ProposedViewSize(width: 0, height: 1)) != nil)
        #expect(cache.value(for: ProposedViewSize(width: 99, height: 1)) != nil)
        cache.removeAll()
        #expect(cache.value(for: ProposedViewSize(width: 99, height: 1)) == nil)
    }

    @Test("A change inside a fixed frame lays out only the path to it")
    func relayoutBoundary() async {
        let renderer = await TestRenderer.start(Board(), size: cells(20, 45))
        let first = await renderer.profile
        #expect(first.layoutVisits > Board.rows * 2)
        #expect(first.activeNodes > Board.rows)
        await renderer.press(.tab)
        #expect(await renderer.profile.layoutVisits == 0)
        await renderer.press(.return)
        let update = await renderer.profile
        #expect(await renderer.line(0) == "tick 10")
        #expect(update.evaluatedBodies == 1)
        #expect(update.layoutVisits < 16)
        #expect(update.shapedTexts == 1)
        #expect(update.passes == 1)
        #expect(update.activeNodes == first.activeNodes)
        await renderer.shutdown()
    }
}
