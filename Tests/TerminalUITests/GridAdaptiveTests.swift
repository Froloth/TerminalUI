import TerminalUI
import Testing

private struct Sized: View {
    var body: some View {
        GeometryReader { proxy in
            Text("\(proxy.size.width)x\(proxy.size.height)")
        }
    }
}

@Suite("Grid, ViewThatFits, GeometryReader")
struct GridAdaptiveTests {
    @Test("Grid columns are as wide as their widest cell")
    func columns() async {
        let view = Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 0) {
            GridRow {
                Text("a")
                Text("bbb")
            }
            GridRow {
                Text("cccc")
                Text("d")
            }
        }
        let renderer = await TestRenderer.start(view, size: cells(12, 3))
        #expect(await renderer.text == "a    bbb\ncccc d\n")
        await renderer.shutdown()
    }

    @Test("A cell can span columns, align its column, and a loose view spans the grid")
    func spanningAndAlignment() async {
        let view = Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 0) {
            GridRow {
                Text("name")
                Text("n").gridColumnAlignment(.trailing)
                Text("x")
            }
            GridRow {
                Text("ab")
                Text("1234")
                Text("y")
            }
            GridRow {
                Text("spanned").gridCellColumns(2)
                Text("z")
            }
            Divider()
        }
        let renderer = await TestRenderer.start(view, size: cells(16, 5))
        #expect(await renderer.text == "name    n x\nab   1234 y\nspanned   z\n───────────\n")
        await renderer.shutdown()
    }

    @Test("Grid spacing separates rows and columns")
    func spacing() async {
        let view = Grid(alignment: .topLeading, horizontalSpacing: 3, verticalSpacing: 1) {
            GridRow {
                Text("a")
                Text("b")
            }
            GridRow {
                Text("c")
                Text("d")
            }
        }
        let renderer = await TestRenderer.start(view, size: cells(8, 3))
        #expect(await renderer.text == "a   b\n\nc   d")
        await renderer.shutdown()
    }

    @Test("ViewThatFits shows the first child that fits", arguments: [
        (20, "a long label"), (8, "short"), (3, "s"), (0, "")
    ])
    func viewThatFits(width: Int, expected: String) async {
        let view = ViewThatFits(in: .horizontal) {
            Text("a long label")
            Text("short")
            Text("s")
        }
        let renderer = await TestRenderer.start(view.frame(width: width, alignment: .leading), size: cells(24, 1))
        #expect(await renderer.line(0) == expected)
        await renderer.shutdown()
    }

    @Test("ViewThatFits can choose by height")
    func viewThatFitsVertically() async {
        let view = ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                Text("1")
                Text("2")
                Text("3")
            }
            Text("flat")
        }
        let tall = await TestRenderer.start(view, size: cells(6, 3))
        #expect(await tall.text == "1\n2\n3")
        await tall.shutdown()
        let low = await TestRenderer.start(view, size: cells(6, 2))
        #expect(await low.text == "flat\n")
        await low.shutdown()
    }

    @Test("GeometryReader takes the offered space and follows a resize")
    func geometryReader() async {
        let renderer = await TestRenderer.start(Sized(), size: cells(12, 3))
        #expect(await renderer.line(0) == "12x3")
        await renderer.resize(to: cells(20, 5))
        #expect(await renderer.line(0) == "20x5")
        #expect(await renderer.profile.passes <= 2)
        let framed = await TestRenderer.start(Sized().frame(width: 7, height: 2).padding(1), size: cells(12, 4))
        #expect(await framed.line(1) == " 7x2")
        await framed.shutdown()
        await renderer.shutdown()
    }
}
