import TerminalUI
import Testing

@Suite("Box modifiers and styling")
struct BoxModifierTests {
    @Test("Padding insets the content on the chosen edges")
    func padding() async {
        let view = VStack(alignment: .leading, spacing: 0) {
            Text("a").padding(1)
            Text("b").padding(.leading, 3)
            Text("c").padding(EdgeInsets(top: 1, leading: 2, bottom: 0, trailing: 0))
            Text("d").padding(.horizontal)
        }
        let renderer = await TestRenderer.start(view, size: cells(10, 8))
        #expect(await renderer.text == "\n a\n\n   b\n\n  c\n d\n")
        await renderer.shutdown()
    }

    @Test("Each border style draws its own box", arguments: [
        (BorderStyle.rounded, "╭──╮\n│hi│\n╰──╯"),
        (BorderStyle.single, "┌──┐\n│hi│\n└──┘"),
        (BorderStyle.double, "╔══╗\n║hi║\n╚══╝"),
        (BorderStyle.heavy, "┏━━┓\n┃hi┃\n┗━━┛")
    ])
    func borderStyles(style: BorderStyle, expected: String) async {
        let renderer = await TestRenderer.start(Text("hi").border(style), size: cells(6, 3))
        #expect(await renderer.text == expected)
        await renderer.shutdown()
    }

    @Test("A border shows its title in the top edge and takes its color")
    func borderTitle() async {
        let view = Text("content!").border(.single, title: "T", color: .green)
        let renderer = await TestRenderer.start(view, size: cells(12, 3))
        #expect(await renderer.line(0) == "┌─ T ────┐")
        #expect(await renderer.line(1) == "│content!│")
        let buffer = await renderer.buffer
        #expect(buffer[0, 0].foreground == .green)
        #expect(buffer[1, 1].foreground == .default)
        await renderer.shutdown()
    }

    @Test("A background fills the content's frame and keeps the text on top")
    func background() async {
        let view = Text("hi").padding(.horizontal, 1).background(Color.blue)
        let renderer = await TestRenderer.start(view, size: cells(8, 2))
        let buffer = await renderer.buffer
        #expect(await renderer.line(0) == " hi")
        #expect((0..<4).allSatisfy { buffer[$0, 0].background == .blue })
        #expect(buffer[4, 0].background == .default)
        #expect(buffer[0, 1].background == .default)
        await renderer.shutdown()
    }

    @Test("An overlay is aligned inside the content's frame and does not change its size")
    func overlay() async {
        let base = Fill(".").frame(width: 5, height: 3)
        let view = VStack(alignment: .leading, spacing: 0) {
            base.overlay(Text("x"))
            base.overlay(alignment: .topTrailing) { Text("y") }
            base.background(alignment: .bottomLeading) { Text("hidden") }
        }
        let renderer = await TestRenderer.start(view, size: cells(8, 9))
        #expect(await renderer.text == ".....\n..x..\n.....\n....y\n.....\n.....\n.....\n.....\n.....")
        await renderer.shutdown()
    }

    @Test("Styles are inherited and combine with the styles of a text")
    func styling() async {
        let view = VStack(alignment: .leading, spacing: 0) {
            Text("a")
            Text("b").underline().foregroundStyle(.yellow)
            Text("c").italic(false)
            (Text("d").bold() + Text("e").strikethrough() + Text("f").dim()).monospacedDigit()
        }
        .foregroundStyle(.red)
        .backgroundStyle(.black)
        .bold()
        .italic()
        let renderer = await TestRenderer.start(view, size: cells(6, 4))
        let buffer = await renderer.buffer
        #expect(buffer[0, 0].foreground == .red)
        #expect(buffer[0, 0].background == .black)
        #expect(buffer[0, 0].modifiers == [.bold, .italic])
        #expect(buffer[0, 1].foreground == .yellow)
        #expect(buffer[0, 1].modifiers == [.bold, .italic, .underline])
        #expect(buffer[0, 2].modifiers == [.bold, .italic])
        #expect(buffer[1, 3].modifiers.contains(.strikethrough))
        #expect(buffer[2, 3].modifiers.contains(.dim))
        #expect(buffer[0, 3].modifiers.contains(.monospacedDigit))
        await renderer.shutdown()
    }

    @Test("A disabled subtree is dimmed and takes no focus")
    func disabled() async {
        let recorder = Recorder()
        let view = VStack(alignment: .leading, spacing: 0) {
            Button("off") { recorder.record("off") }.disabled(true)
            Button("on") { recorder.record("on") }
        }
        let renderer = await TestRenderer.start(view, size: cells(6, 2))
        let buffer = await renderer.buffer
        #expect(buffer[0, 0].modifiers.contains(.dim))
        #expect(!buffer[0, 1].modifiers.contains(.dim))
        await renderer.click(x: 0, y: 0)
        await renderer.press(.tab)
        await renderer.press(.return)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(recorder.events == ["on", "on"])
        await renderer.shutdown()
    }

    @Test("A color is a view that fills what it is offered")
    func colorView() async {
        let renderer = await TestRenderer.start(Color.cyan.frame(width: 3, height: 2), size: cells(5, 3))
        let buffer = await renderer.buffer
        #expect(buffer[2, 1].background == .cyan)
        #expect(buffer[3, 1].background == .default)
        #expect(buffer[0, 2].background == .default)
        await renderer.shutdown()
    }
}
