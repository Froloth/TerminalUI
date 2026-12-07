import TerminalUI
import Testing

private enum Field: Hashable, Sendable {
    case name
    case email
}

private struct Login: View {
    @State private var name = ""
    @State private var email = ""
    @FocusState private var field: Field?
    @FocusState private var isButtonFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("name", text: $name)
                .focused($field, equals: .name)
                .onSubmit { field = .email }
            TextField("email", text: $email)
                .focused($field, equals: .email)
            Button("to name") { field = .name }
                .focused($isButtonFocused)
            Button("blur") { isButtonFocused = false }
                .keyboardShortcut(.character("b"), modifiers: .control)
            Text("field \(label) button \(isButtonFocused ? "yes" : "no")")
        }
    }

    private var label: String {
        switch field {
        case .name: "name"
        case .email: "email"
        case nil: "none"
        }
    }
}

private struct Vanishing: View {
    @State private var isShown = true
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isShown {
                Button("hide") { isShown = false }
                    .focused($isFocused)
            }
            Text(isFocused ? "focused" : "not focused")
        }
    }
}

private struct Keys: View {
    let recorder: Recorder
    @State private var text = ""

    var body: some View {
        let log = recorder
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                TextField("field", text: $text)
                Button("inner") { log.record("inner") }
            }
            .onKeyPress(.escape) {
                log.record("near escape")
                return .handled
            }
            .onKeyPress { press in
                guard press.key == .function(1) else { return .ignored }
                log.record("near f1")
                return .handled
            }
            Button("save") { log.record("save") }
                .keyboardShortcut(.character("s"), modifiers: .control)
            Text("plain").focusable()
            Text("never").focusable(false)
        }
        .onKeyPress { press in
            log.record("far \(press.characters)")
            return press.key == .character("z") ? .handled : .ignored
        }
    }
}

private struct Named: View {
    @Namespace private var namespace
    @State private var tick = 0
    let ids: Shared<[Namespace.Identifier]>

    var body: some View {
        ids.value.append(namespace)
        return Button("tick \(tick)") { tick += 1 }
    }
}

@Suite("Focus and input")
struct FocusInputTests {
    @Test("Tab and Shift-Tab walk the focus targets in order and wrap")
    func tabOrder() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Keys(recorder: recorder), size: cells(20, 6))
        #expect(await renderer.focusedNode == nil)
        var seen: [NodeID?] = []
        for _ in 0..<5 {
            await renderer.press(.tab)
            seen.append(await renderer.focusedNode)
        }
        #expect(Set(seen).count == 4)
        #expect(seen[4] == seen[0])
        await renderer.press(.backtab)
        #expect(await renderer.focusedNode == seen[3])
        await renderer.press(.tab, modifiers: .shift)
        #expect(await renderer.focusedNode == seen[2])
        #expect(await renderer.buffer[0, 2].modifiers.contains(.inverse))
        #expect(!(await renderer.buffer[0, 1].modifiers.contains(.inverse)))
        await renderer.shutdown()
    }

    @Test("A key goes to the focused control, then outward, then to shortcuts")
    func keyRouting() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Keys(recorder: recorder), size: cells(20, 6))
        await renderer.press(.tab)
        #expect(recorder.events == ["far \t"])
        recorder.removeAll()
        await renderer.type("z")
        #expect(recorder.events.isEmpty)
        #expect(await renderer.line(0) == "z")

        await renderer.press(.escape)
        await renderer.press(.function(1))
        #expect(recorder.events == ["near escape", "near f1"])
        recorder.removeAll()

        await renderer.press(.function(2))
        #expect(recorder.events == ["far "])
        recorder.removeAll()

        await renderer.press(.character("s"), modifiers: .control)
        #expect(recorder.events == ["far s", "save"])
        recorder.removeAll()

        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.tab)
        recorder.removeAll()
        await renderer.press(.escape)
        await renderer.type("z")
        #expect(recorder.events == ["far ", "far z"])
        await renderer.shutdown()
    }

    @Test("A click focuses and activates the control under the pointer")
    func click() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Keys(recorder: recorder), size: cells(20, 6))
        await renderer.click(x: 2, y: 1)
        #expect(recorder.events == ["inner"])
        #expect(await renderer.buffer[0, 1].modifiers.contains(.inverse))
        await renderer.click(x: 15, y: 5)
        #expect(recorder.events == ["inner"])
        await renderer.press(.space)
        #expect(recorder.events == ["inner", "inner"])
        await renderer.shutdown()
    }

    @Test("Focus state follows focus, and setting it moves focus")
    func focusState() async {
        let renderer = await TestRenderer.start(Login(), size: cells(30, 5))
        #expect(await renderer.line(4) == "field none button no")
        await renderer.press(.tab)
        #expect(await renderer.line(4) == "field name button no")
        await renderer.type("a")
        await renderer.press(.return)
        #expect(await renderer.line(4) == "field email button no")
        await renderer.type("b")
        #expect(await renderer.line(1) == "b")
        await renderer.press(.tab)
        #expect(await renderer.line(4) == "field none button yes")
        await renderer.press(.return)
        #expect(await renderer.line(4) == "field name button no")
        await renderer.type("c")
        #expect(await renderer.line(0) == "ac")
        await renderer.click(x: 0, y: 2)
        #expect(await renderer.line(4) == "field name button no")
        await renderer.press(.backtab)
        await renderer.press(.backtab)
        #expect(await renderer.line(4) == "field none button yes")
        await renderer.press(.tab)
        await renderer.press(.backtab)
        #expect(await renderer.line(4) == "field none button yes")
        await renderer.press(.character("b"), modifiers: .control)
        #expect(await renderer.line(4) == "field none button no")
        #expect(await renderer.focusedNode == nil)
        await renderer.shutdown()
    }

    @Test("Focus state resets when the focused view leaves the graph")
    func focusedViewRemoved() async {
        let renderer = await TestRenderer.start(Vanishing(), size: cells(20, 2))
        await renderer.press(.tab)
        #expect(await renderer.line(1) == "focused")
        await renderer.press(.return)
        #expect(await renderer.line(0) == "not focused")
        #expect(await renderer.focusedNode == nil)
        await renderer.shutdown()
    }

    @Test("A namespace is stable for one place and differs between places")
    func namespace() async {
        let first = Shared<[Namespace.Identifier]>([])
        let second = Shared<[Namespace.Identifier]>([])
        let view = VStack {
            Named(ids: first)
            Named(ids: second)
        }
        let renderer = await TestRenderer.start(view, size: cells(20, 2))
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(first.value.count == 2)
        #expect(Set(first.value).count == 1)
        #expect(first.value.first != second.value.first)
        await renderer.shutdown()
    }
}
