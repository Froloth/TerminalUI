import TerminalUI
import Testing

private struct Depth: EnvironmentKey {
    static let defaultValue = 0
}

private extension EnvironmentValues {
    var depth: Int {
        get { self[Depth.self] }
        set { self[Depth.self] = newValue }
    }
}

private struct DepthLabel: View, Equatable {
    @Environment(\.depth) private var depth
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.lineLimit) private var lineLimit
    @Environment(\.foregroundStyle) private var foreground
    let recorder: Recorder

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.recorder === rhs.recorder
    }

    var body: some View {
        recorder.record("label")
        let limit = lineLimit.map(String.init) ?? "nil"
        return Text("depth \(depth) \(isEnabled ? "on" : "off") \(limit) \(foreground == .red ? "red" : "plain")")
    }
}

private struct EnvironmentHost: View {
    let recorder: Recorder
    @State private var depth = 1
    @State private var noise = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("deeper") { depth += 1 }
            Button("noise \(noise)") { noise += 1 }
            DepthLabel(recorder: recorder).equatable()
            DepthLabel(recorder: recorder).equatable()
                .environment(\.depth, depth * 10)
                .disabled(true)
                .lineLimit(3)
                .foregroundStyle(.red)
        }
        .environment(\.depth, depth)
    }
}

private struct ClockReader: View {
    @Environment(\.terminalClock) private var clock

    var body: some View {
        Text(clock is TestClock ? "test clock" : "other clock")
    }
}

private struct TestClock: Clock {
    struct Instant: InstantProtocol {
        var offset: Duration

        func advanced(by duration: Duration) -> Self {
            Self(offset: offset + duration)
        }

        func duration(to other: Self) -> Duration {
            other.offset - offset
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    var now: Instant { Instant(offset: .zero) }
    var minimumResolution: Duration { .zero }

    func sleep(until _: Instant, tolerance _: Duration?) async throws {
        await Task.yield()
        try Task.checkCancellation()
    }
}

private struct Total: PreferenceKey {
    static let defaultValue = 0

    static func reduce(value: inout Int, nextValue: () -> Int) {
        value += nextValue()
    }
}

private struct Summing: View {
    @State private var total = -1
    @State private var extra = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("total \(total)")
            Button("more") { extra += 5 }
            Text("a").preference(key: Total.self, value: 3)
            Text("b").preference(key: Total.self, value: 4 + extra)
        }
        .onPreferenceChange(Total.self) { total = $0 }
    }
}

/// Reports a preference that depends on the state the preference itself writes, up to a limit.
private struct Chasing: View {
    static let limit = 9

    let passes: Shared<[Int]>
    @State private var seen = 0

    var body: some View {
        Text("seen \(seen)")
            .preference(key: Total.self, value: min(seen + 1, Self.limit))
            .onPreferenceChange(Total.self) { seen = $0 }
    }
}

@Suite("Environment and preferences")
struct EnvironmentPreferenceTests {
    @Test("Environment values flow down, can be overridden, and leave equatable views alone until they change")
    func environment() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(EnvironmentHost(recorder: recorder), size: cells(30, 4))
        #expect(await renderer.line(2) == "depth 1 on nil plain")
        #expect(await renderer.line(3) == "depth 10 off 3 red")
        recorder.removeAll()
        await renderer.click(x: 0, y: 1)
        #expect(recorder.events.isEmpty)
        await renderer.click(x: 0, y: 0)
        #expect(recorder.events.count == 2)
        #expect(await renderer.line(2) == "depth 2 on nil plain")
        #expect(await renderer.line(3) == "depth 20 off 3 red")
        await renderer.shutdown()
    }

    @Test("The session clock is in the environment")
    func clock() async {
        let renderer = await TestRenderer.start(ClockReader(), size: cells(20, 1), clock: TestClock())
        #expect(await renderer.line(0) == "test clock")
        #expect(await renderer.profile.renderDuration == .zero)
        await renderer.shutdown()
        let other = await TestRenderer.start(ClockReader(), size: cells(20, 1))
        #expect(await other.line(0) == "other clock")
        await other.shutdown()
    }

    @Test("Preferences are reduced in tree order and reach the observer in the same frame")
    func preferences() async {
        let renderer = await TestRenderer.start(Summing(), size: cells(20, 4))
        #expect(await renderer.line(0) == "total 7")
        #expect(await renderer.profile.passes == 2)
        #expect(await renderer.writtenFrames.count == 1)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(0) == "total 12")
        #expect(await renderer.profile.passes == 2)
        await renderer.shutdown()
    }

    @Test("A preference that feeds itself takes at most two passes per generation")
    func preferenceFeedbackIsBounded() async {
        let passes = Shared<[Int]>([])
        let renderer = TestRenderer(Chasing(passes: passes), size: cells(20, 1))
        await renderer.start()
        #expect(await renderer.line(0) == "seen \(Chasing.limit)")
        #expect(await renderer.profile.passes <= 2)
        let statistics = await renderer.statistics
        #expect(statistics.renderedFrames >= Chasing.limit / 2)
        await renderer.shutdown()
    }
}
