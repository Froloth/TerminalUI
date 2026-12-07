import TerminalUI
import Testing

private struct Loader: View {
    let recorder: Recorder
    let latch: Latch
    let isExclusive: Bool

    var body: some View {
        let log = recorder
        let gate = latch
        return Button("load", role: .destructive, exclusive: isExclusive) {
            log.record("start")
            await gate.wait()
            log.record("end")
        }
    }
}

private struct Settings: View {
    @State private var isOn = false
    @State private var size = 1
    @State private var progress = 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle("wrap", isOn: $isOn)
            Picker("Size", selection: $size) {
                Text("small").tag(0)
                Text("medium").tag(1)
                Text("large").tag(2)
            }
            ProgressView("Load", value: progress).frame(width: 15)
            ProgressView().frame(width: 4)
            Text("\(isOn ? "on" : "off") \(size)")
        }
    }
}

private struct Form: View {
    let recorder: Recorder
    @State private var name = ""
    @State private var secret = ""

    var body: some View {
        let log = recorder
        let entered = name
        return VStack(alignment: .leading, spacing: 0) {
            TextField("name", text: $name)
                .frame(width: 8)
                .onSubmit { log.record("submit \(entered)") }
            SecureField("password", text: $secret).frame(width: 10)
            Text("[\(name)] \(secret.count)")
        }
    }
}

@Suite("Controls")
struct ControlTests {
    private static func key(_ key: KeyEquivalent) -> [TerminalEvent] {
        [.key(KeyPress(key: key))]
    }

    @Test("An exclusive asynchronous action ignores activations while it runs")
    func exclusiveAction() async {
        let recorder = Recorder()
        let latch = Latch()
        let view = Loader(recorder: recorder, latch: latch, isExclusive: true)
        let renderer = await TestRenderer.start(view, size: cells(10, 1))
        #expect(await renderer.buffer[0, 0].foreground == .red)
        await renderer.sendWithoutSettling(Self.key(.tab) + Self.key(.return) + Self.key(.return) + Self.key(.space))
        await latch.waitForWaiters(1)
        #expect(recorder.events == ["start"])
        await latch.open()
        await renderer.settle()
        #expect(recorder.events == ["start", "end"])
        await renderer.press(.return)
        #expect(recorder.events == ["start", "end", "start", "end"])
        await renderer.shutdown()
    }

    @Test("A non-exclusive asynchronous action runs once per activation")
    func concurrentAction() async {
        let recorder = Recorder()
        let latch = Latch()
        let view = Loader(recorder: recorder, latch: latch, isExclusive: false)
        let renderer = await TestRenderer.start(view, size: cells(10, 1))
        await renderer.sendWithoutSettling(Self.key(.tab) + Self.key(.return) + Self.key(.return))
        await latch.waitForWaiters(2)
        #expect(recorder.events == ["start", "start"])
        await latch.open()
        await renderer.settle()
        #expect(recorder.count(of: "end") == 2)
        await renderer.shutdown()
    }

    @Test("Toggle, Picker, and ProgressView show and change their values")
    func valueControls() async {
        let renderer = await TestRenderer.start(Settings(), size: cells(24, 5))
        let first = await renderer.text
        #expect(first == "[ ] wrap\nSize: ◂ medium ▸\nLoad █████░░░░░\n▒▒▒▒\noff 1")
        await renderer.press(.tab)
        await renderer.press(.space)
        #expect(await renderer.line(0) == "[x] wrap")
        await renderer.press(.tab)
        await renderer.press(.rightArrow)
        #expect(await renderer.line(1) == "Size: ◂ large ▸")
        await renderer.press(.rightArrow)
        #expect(await renderer.line(1) == "Size: ◂ small ▸")
        await renderer.press(.leftArrow)
        #expect(await renderer.line(1) == "Size: ◂ large ▸")
        #expect(await renderer.line(4) == "on 2")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(4) == "off 2")
        #expect(await renderer.debugTree.contains("50%"))
        await renderer.shutdown()
    }

    @Test("A text field edits at its cursor, pastes, scrolls, and submits")
    func textField() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Form(recorder: recorder), size: cells(24, 3))
        #expect(await renderer.line(0) == "name")
        #expect(await renderer.buffer[0, 0].modifiers.contains(.dim))
        await renderer.press(.tab)
        await renderer.type("abd")
        await renderer.press(.leftArrow)
        await renderer.type("c")
        #expect(await renderer.line(2) == "[abcd] 0")
        #expect(await renderer.buffer[3, 0].modifiers.contains(.inverse))
        await renderer.press(.home)
        await renderer.press(.deleteForward)
        await renderer.press(.end)
        await renderer.press(.delete)
        #expect(await renderer.line(2) == "[bc] 0")
        await renderer.paste("한 x\ny\u{1B}")
        #expect(await renderer.line(2) == "[bc한 x y] 0")
        #expect(await renderer.line(0) == "c한 x y")
        await renderer.press(.rightArrow)
        await renderer.press(.character("q"), modifiers: .control)
        #expect(await renderer.line(2) == "[bc한 x y] 0")
        await renderer.press(.return)
        #expect(recorder.events == ["submit bc한 x y"])
        await renderer.shutdown()
    }

    @Test("A secure field never puts its text in the cells, the debug tree, or the output")
    func secureField() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Form(recorder: recorder), size: cells(24, 3))
        await renderer.press(.tab)
        await renderer.press(.tab)
        #expect(await renderer.line(1) == "password")
        await renderer.type("hunter2")
        await renderer.paste("한글")
        await renderer.press(.leftArrow)
        await renderer.press(.delete)
        #expect(await renderer.line(1) == "••••••••")
        #expect(await renderer.line(2) == "[] 8")
        let tree = await renderer.debugTree
        let written = await renderer.writtenText
        let painted = await renderer.buffer.dump()
        for leak in ["hunter", "unter2", "한", "글"] {
            #expect(!tree.contains(leak))
            #expect(!written.contains(leak))
            #expect(!painted.contains(leak))
        }
        #expect(tree.contains("secure, 8 characters"))
        #expect(written.contains("•"))
        await renderer.shutdown()
    }

    @Test("Label, Section, and ContentUnavailableView compose their parts")
    func informational() async {
        let view = VStack(alignment: .leading, spacing: 0) {
            Label("Inbox", icon: "✉")
            Section("Header") {
                Text("row")
            }
            Section {
                Text("body")
            } header: {
                Text("H")
            } footer: {
                Text("F")
            }
        }
        let renderer = await TestRenderer.start(view, size: cells(12, 6))
        #expect(await renderer.text == "✉ Inbox\nHeader\nrow\nH\nbody\nF")
        let buffer = await renderer.buffer
        #expect(buffer[0, 1].modifiers.contains(.bold))
        #expect(buffer[0, 5].modifiers.contains(.dim))
        await renderer.shutdown()

        let empty = await TestRenderer.start(ContentUnavailableView.search(text: "cat"), size: cells(44, 5))
        #expect(await empty.line(1) == "           No Results for “cat”")
        #expect(await empty.line(3) == "  Check the spelling or try a new search.")
        await empty.shutdown()
    }
}
