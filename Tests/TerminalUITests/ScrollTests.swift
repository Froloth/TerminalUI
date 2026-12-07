@testable import TerminalUI
import Testing

private struct Rows: View {
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<count, id: \.self) { row in
                Text("row \(row)").id(row)
            }
        }
    }
}

private struct Jumper: View {
    let target: Int
    let anchor: UnitPoint?

    var body: some View {
        let row = target
        let place = anchor
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                Button("jump") { proxy.scrollTo(row, anchor: place) }
                ScrollView {
                    Rows(count: 40)
                }
            }
        }
    }
}

private struct Log: View {
    @State private var count = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("append \(count)") { count += 1 }
            ScrollView {
                Rows(count: count)
            }
            .defaultScrollAnchor(.bottom)
        }
    }
}

private struct Buttons: View {
    @State private var pressed = -1

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("pressed \(pressed)")
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<20, id: \.self) { index in
                        Button("button \(index)") { pressed = index }
                    }
                }
            }
        }
    }
}

struct Jump: Sendable {
    var target: Int
    var anchor: UnitPoint?
    var expected: String
}

@Suite("ScrollView")
struct ScrollTests {
    @Test("A vertical scroll view without a width proposal is as wide as its content")
    func widthIsNotCollapsed() async {
        let view = ScrollView {
            Text("content")
        }
        let renderer = await TestRenderer.start(
            view.fixedSize(horizontal: true, vertical: false), size: cells(20, 3)
        )
        #expect(await renderer.line(0) == "content")
        let tree = await renderer.debugTree
        #expect(tree.split(separator: "\n").contains { $0.contains("ScrollView") && $0.hasSuffix("(0, 0, 7x3)") })
        await renderer.shutdown()
    }

    @Test("The content gets the cross-axis proposal and no limit along the scroll axis")
    func crossAxisProposal() async {
        let vertical = ScrollView {
            Text("the quick brown fox jumps over the lazy dog")
        }
        let renderer = await TestRenderer.start(vertical, size: cells(10, 3))
        #expect(await renderer.text == "the quick\nbrown fox\njumps over")
        await renderer.press(.end)
        #expect(await renderer.text == "jumps over\nthe lazy\ndog")
        await renderer.shutdown()

        let horizontal = ScrollView(.horizontal) {
            Text("the quick brown fox jumps over the lazy dog")
        }
        let wide = await TestRenderer.start(horizontal, size: cells(10, 3))
        #expect(await wide.text == "the quick\n\n")
        await wide.shutdown()
    }

    @Test("Measuring never moves a scroll view; placement applies the pending motions")
    func motionIsAppliedOnlyInPlacement() throws {
        let store = GraphStore()
        let graph = ViewGraph(store: store)
        let size = cells(10, 4)
        let view = ScrollView {
            Rows(count: 30)
        }
        GraphContext.$evaluationContext.withValue(EvaluationContext(store: store)) {
            graph.mountRoot(view, environment: EnvironmentValues())
            graph.layout(size: size)
        }
        let node = try #require(graph.nodes.values.first { $0.element is ScrollElement })
        let state = try #require(node.storage as? ScrollState)
        state.controller.send(.lines(2))
        state.controller.send(.pages(1))
        for width in [3, 5, 8, nil] {
            for height in [1, 2, nil] {
                _ = graph.measure(node, ProposedViewSize(width: width, height: height))
            }
        }
        #expect(state.offset == .zero)
        GraphContext.$evaluationContext.withValue(EvaluationContext(store: store)) {
            graph.update(store.takePending())
            graph.layout(size: size)
        }
        #expect(state.offset == TerminalPoint(x: 0, y: 6))
        #expect(graph.paint(size: size).buffer.line(row: 0).hasPrefix("row 6"))
        graph.teardown()
    }

    @Test("Keys and the wheel scroll, and the offset stays inside the content")
    func keysAndWheel() async {
        let view = ScrollView {
            Rows(count: 30)
        }
        let renderer = await TestRenderer.start(view, size: cells(10, 5))
        #expect(await renderer.line(0) == "row 0")
        await renderer.press(.downArrow)
        #expect(await renderer.line(0) == "row 1")
        await renderer.press(.pageDown)
        #expect(await renderer.line(0) == "row 6")
        await renderer.scroll(notches: 1, x: 2, y: 2)
        #expect(await renderer.line(0) == "row 9")
        await renderer.press(.end)
        #expect(await renderer.line(4) == "row 29")
        await renderer.press(.pageDown)
        #expect(await renderer.line(0) == "row 25")
        await renderer.press(.pageUp)
        await renderer.press(.upArrow)
        #expect(await renderer.line(0) == "row 19")
        await renderer.press(.home)
        await renderer.scroll(notches: -2, x: 2, y: 2)
        #expect(await renderer.line(0) == "row 0")
        #expect(await renderer.profile.evaluatedBodies == 0)
        await renderer.shutdown()
    }

    @Test("A reader scrolls to an identified view", arguments: [
        Jump(target: 30, anchor: .top, expected: "row 30"),
        Jump(target: 30, anchor: .bottom, expected: "row 27"),
        Jump(target: 30, anchor: .center, expected: "row 29"),
        Jump(target: 2, anchor: nil, expected: "row 0"),
        Jump(target: 9, anchor: nil, expected: "row 6"),
        Jump(target: 39, anchor: .top, expected: "row 36")
    ])
    func scrollTo(jump: Jump) async {
        let view = Jumper(target: jump.target, anchor: jump.anchor)
        let renderer = await TestRenderer.start(view, size: cells(10, 5))
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == jump.expected)
        await renderer.shutdown()
    }

    @Test("A bottom-anchored scroll view follows appended content until it is scrolled up")
    func bottomAnchor() async {
        let renderer = await TestRenderer.start(Log(), size: cells(12, 5))
        #expect(await renderer.line(4) == "row 11")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(4) == "row 12")
        await renderer.scroll(notches: -1, x: 1, y: 2)
        #expect(await renderer.line(4) == "row 9")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(4) == "row 9")
        await renderer.scroll(notches: 3, x: 1, y: 2)
        #expect(await renderer.line(4) == "row 13")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(4) == "row 14")
        await renderer.shutdown()
    }

    @Test("Moving focus to a control outside the viewport scrolls it into view")
    func focusReveals() async {
        let renderer = await TestRenderer.start(Buttons(), size: cells(14, 5))
        for _ in 0..<7 {
            await renderer.press(.tab)
        }
        #expect(await renderer.line(4) == "button 6")
        await renderer.press(.return)
        #expect(await renderer.line(0) == "pressed 6")
        await renderer.press(.backtab)
        await renderer.press(.backtab)
        await renderer.press(.backtab)
        await renderer.press(.backtab)
        #expect(await renderer.line(1) == "button 2")
        await renderer.click(x: 0, y: 4)
        #expect(await renderer.line(0) == "pressed 5")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(0) == "pressed 5")
        await renderer.shutdown()
    }
}
