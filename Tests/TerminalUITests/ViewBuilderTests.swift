import TerminalUI
import Testing

private enum Mode: Sendable {
    case list
    case detail(Int)
    case empty
}

private struct Item: Identifiable, Sendable {
    let id: Int
    var title: String
}

private struct Builder: View {
    @State private var mode = Mode.list
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("next") { advance() }
            switch mode {
            case .list:
                ForEach([Item(id: 1, title: "one"), Item(id: 2, title: "two")]) { item in
                    Text("\(item.id) \(item.title)")
                }
            case .detail(let number):
                Text("detail \(number)")
            case .empty:
                EmptyView()
            }
            if let note {
                Text("note \(note)")
            } else if case .empty = mode {
                Text("nothing")
            }
            for index in 0..<2 {
                Text("loop \(index)")
            }
            if #available(macOS 15, *) {
                Text("available")
            }
            Group {
                Text("grouped a")
                Text("grouped b")
            }
        }
    }

    private func advance() {
        switch mode {
        case .list:
            mode = .detail(7)
            note = "kept"
        case .detail:
            mode = .empty
            note = nil
        case .empty:
            mode = .list
        }
    }
}

private struct Dozen: View {
    var body: some View {
        HStack(spacing: 0) {
            Text("a")
            Text("b")
            Text("c")
            Text("d")
            Text("e")
            Text("f")
            Text("g")
            Text("h")
            Text("i")
            Text("j")
            Text("k")
            Text("l")
        }
    }
}

/// A modifier with state of its own: every place it is applied counts separately.
private struct Counting: ViewModifier {
    let prefix: String
    @State private var count = 0

    func body(content: Content) -> some View {
        HStack(spacing: 1) {
            content
            Button("\(prefix)\(count)") { count += 1 }
        }
    }
}

private struct Tagged: View, Equatable {
    let name: String
    let recorder: Recorder

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name
    }

    var body: some View {
        recorder.record("tagged \(name)")
        return Text("tagged \(name)")
    }
}

private struct Parent: View {
    let recorder: Recorder
    @State private var tick = 0
    @State private var name = "x"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("tick \(tick)") { tick += 1 }
            Button("rename") { name += "y" }
            Tagged(name: name, recorder: recorder).equatable()
            EquatableView(content: Tagged(name: "fixed", recorder: recorder))
        }
    }
}

@Suite("View builder and modifiers")
struct ViewBuilderTests {
    @Test("Conditions, switches, loops, availability checks, and groups build the expected children")
    func controlFlow() async {
        let renderer = await TestRenderer.start(Builder(), size: cells(20, 9))
        let tail = "loop 0\nloop 1\navailable\ngrouped a\ngrouped b"
        #expect(await renderer.text == "next\n1 one\n2 two\n\(tail)\n")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.text == "next\ndetail 7\nnote kept\n\(tail)\n")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.text == "next\nnothing\n\(tail)\n\n")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.text == "next\n1 one\n2 two\n\(tail)\n")
        await renderer.shutdown()
    }

    @Test("A block can hold any number of views")
    func variadicBlock() async {
        let renderer = await TestRenderer.start(Dozen(), size: cells(20, 1))
        #expect(await renderer.line(0) == "abcdefghijkl")
        await renderer.shutdown()
    }

    @Test("A modifier keeps its own state at every place it is applied")
    func modifierState() async {
        let view = VStack(alignment: .leading, spacing: 0) {
            Text("first").modifier(Counting(prefix: "+"))
            ModifiedContent(content: Text("second"), modifier: Counting(prefix: "#"))
        }
        let renderer = await TestRenderer.start(view, size: cells(20, 2))
        #expect(await renderer.text == "first +0\nsecond #0")
        await renderer.click(x: 6, y: 0)
        await renderer.click(x: 7, y: 1)
        await renderer.click(x: 7, y: 1)
        #expect(await renderer.text == "first +1\nsecond #2")
        await renderer.shutdown()
    }

    @Test("An equatable view is evaluated again only when it compares unequal")
    func equatableView() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Parent(recorder: recorder), size: cells(20, 4))
        #expect(recorder.events == ["tagged x", "tagged fixed"])
        recorder.removeAll()
        await renderer.click(x: 0, y: 0)
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(0) == "tick 2")
        #expect(recorder.events.isEmpty)
        await renderer.click(x: 0, y: 1)
        #expect(recorder.events == ["tagged xy"])
        #expect(await renderer.line(2) == "tagged xy")
        #expect(await renderer.line(3) == "tagged fixed")
        await renderer.shutdown()
    }

    @Test("AnyView can be built from a concrete or an existential view")
    func typeErasure() async {
        let views: [any View] = [Text("one"), Fill("-").frame(width: 3, height: 1)]
        let view = VStack(alignment: .leading, spacing: 0) {
            AnyView(Text("zero"))
            ForEach(views.indices, id: \.self) { index in
                AnyView(erasing: views[index])
            }
        }
        let renderer = await TestRenderer.start(view, size: cells(8, 3))
        #expect(await renderer.text == "zero\none\n---")
        await renderer.shutdown()
    }
}
