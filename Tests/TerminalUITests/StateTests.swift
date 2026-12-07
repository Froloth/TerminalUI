import TerminalUI
import Testing

private struct Counter: View {
    @State private var count = 0

    var body: some View {
        VStack {
            Text("count \(count)")
            Button("add two") {
                count += 1
                count += 1
            }
        }
    }
}

private struct Badge: View {
    @State private var count = 0

    var body: some View {
        Button("badge \(count)") { count += 1 }
    }
}

private struct BadgePair: View {
    var body: some View {
        let badge = Badge()
        HStack {
            badge
            badge
        }
    }
}

/// Reads, writes, and projects its state before it is mounted.
private struct Editor: View {
    @State private var text: String
    private let captured: Binding<String>
    private let seenInInit: String

    init() {
        _text = State(wrappedValue: "first")
        _text.wrappedValue = "seeded"
        seenInInit = _text.wrappedValue
        captured = _text.projectedValue
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text("value \(text) init \(seenInInit) binding \(captured.wrappedValue)")
            Button("change") { captured.wrappedValue = "changed" }
        }
    }
}

private struct EditorHost: View {
    @State private var tick = 0

    var body: some View {
        VStack(alignment: .leading) {
            Button("tick \(tick)") { tick += 1 }
            Editor()
        }
    }
}

private struct EqualWrites: View {
    let recorder: Recorder
    @State private var count = 7

    var body: some View {
        recorder.record("body")
        let current = count
        return Button("same \(current)") { count = current }
    }
}

private struct Leaf: View {
    let escaped: Shared<Binding<Int>?>
    @State private var count = 3

    var body: some View {
        escaped.value = $count
        return Text("leaf \(count)")
    }
}

private struct LeafHost: View {
    let escaped: Shared<Binding<Int>?>
    @State private var isShown = true

    var body: some View {
        VStack {
            Button("toggle") { isShown.toggle() }
            if isShown {
                Leaf(escaped: escaped)
            }
        }
    }
}

private struct Profile: Sendable, Equatable {
    var name = "ada"
    var age = 36
}

private struct ProfileView: View {
    @State private var profile = Profile()

    var body: some View {
        let age = $profile.age
        VStack {
            Text("\(profile.name) \(profile.age)")
            Button("older") { age.wrappedValue += 1 }
        }
    }
}

@Suite("State")
struct StateTests {
    @Test("Two increments in one action are both kept and cost one body evaluation")
    func doubleIncrement() async {
        let renderer = await TestRenderer.start(Counter(), size: cells(20, 4))
        #expect(await renderer.line(0) == "count 0")
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "count 2")
        #expect(await renderer.profile.evaluatedBodies == 1)
        await renderer.press(.space)
        #expect(await renderer.line(0) == "count 4")
        await renderer.shutdown()
    }

    @Test("One view value mounted twice keeps separate state per place")
    func reusedViewValue() async {
        let renderer = await TestRenderer.start(BadgePair(), size: cells(30, 2))
        #expect(await renderer.line(0) == "badge 0 badge 0")
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "badge 1 badge 0")
        await renderer.press(.tab)
        await renderer.press(.return)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "badge 1 badge 2")
        await renderer.shutdown()
    }

    @Test("State works before mount, and a binding projected in init stays valid")
    func bindingCapturedInInit() async {
        let renderer = await TestRenderer.start(Editor(), size: cells(60, 3))
        #expect(await renderer.line(0) == "value seeded init seeded binding seeded")
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "value changed init seeded binding changed")
        await renderer.shutdown()
    }

    @Test("Re-rendering a parent keeps the child's stored state, not the new seed")
    func seedDoesNotOverwrite() async {
        let renderer = await TestRenderer.start(EditorHost(), size: cells(60, 4))
        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "value changed init seeded binding changed")
        await renderer.press(.backtab)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "tick 1")
        #expect(await renderer.line(1) == "value changed init seeded binding changed")
        await renderer.shutdown()
    }

    @Test("A write of an equal value is dropped and evaluates nothing")
    func equalWriteIsDropped() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(EqualWrites(recorder: recorder), size: cells(20, 2))
        #expect(recorder.count(of: "body") == 1)
        let before = await renderer.statistics.renderedFrames
        await renderer.press(.tab)
        let afterFocus = await renderer.statistics.renderedFrames
        await renderer.press(.return)
        await renderer.press(.return)
        #expect(recorder.count(of: "body") == 1)
        #expect(afterFocus == before + 1)
        #expect(await renderer.statistics.renderedFrames == afterFocus)
        await renderer.shutdown()
    }

    @Test("A binding that outlives its view reads the seed and ignores writes")
    func staleBinding() async throws {
        let escaped = Shared<Binding<Int>?>(nil)
        let renderer = await TestRenderer.start(LeafHost(escaped: escaped), size: cells(20, 3))
        let binding = try #require(escaped.value)
        binding.wrappedValue = 9
        await renderer.settle()
        #expect(await renderer.line(1) == "leaf 9")
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(1).isEmpty)
        binding.wrappedValue = 42
        #expect(binding.wrappedValue == 3)
        await renderer.settle()
        #expect(await renderer.line(1).isEmpty)
        await renderer.shutdown()
    }

    @Test("A binding to a member writes through to the whole value")
    func memberBinding() async {
        let renderer = await TestRenderer.start(ProfileView(), size: cells(20, 3))
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "ada 37")
        let constant = Binding.constant(5)
        constant.wrappedValue = 6
        #expect(constant.wrappedValue == 5)
        await renderer.shutdown()
    }
}
