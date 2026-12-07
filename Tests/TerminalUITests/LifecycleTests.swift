import TerminalUI
import Testing

private struct LifecycleHost: View {
    let recorder: Recorder
    @State private var isShown = false
    @State private var tick = 0

    var body: some View {
        let log = recorder
        return VStack(alignment: .leading) {
            Button("show") { isShown.toggle() }
            Button("tick \(tick)") { tick += 1 }
            if isShown {
                Text("shown")
                    .onAppear { log.record("appear") }
                    .onDisappear { log.record("disappear") }
            }
        }
    }
}

private struct Restarting: View {
    let recorder: Recorder
    @State private var query = 0
    @State private var other = 0

    var body: some View {
        let log = recorder
        let current = query
        return VStack(alignment: .leading) {
            Button("query \(query)") { query += 1 }
            Button("other \(other)") { other += 1 }
        }
        .task(id: current) {
            log.record("start \(current)")
            await suspendUntilCancelled()
            log.record("stop \(current)")
        }
    }
}

private struct Loader: View {
    @State private var status = "loading"

    var body: some View {
        Text(status)
            .task {
                await Task.yield()
                status = "loaded"
            }
    }
}

private struct Changes: View {
    let recorder: Recorder
    @State private var value = 1
    @State private var noise = 0

    var body: some View {
        let log = recorder
        return VStack(alignment: .leading) {
            Button("value") { value *= 2 }
            Button("noise \(noise)") { noise += 1 }
        }
        .onChange(of: value) { old, new in log.record("\(old)->\(new)") }
        .onChange(of: value, initial: true) { log.record("fired") }
    }
}

private struct AppearWriter: View {
    @State private var text = "before"

    var body: some View {
        Text(text).onAppear { text = "after" }
    }
}

private struct UnmountingChildField: View {
    @State private var text = ""
    @FocusState private var isFocused: Bool
    let onCommit: @Sendable () -> Void

    var body: some View {
        TextField("prompt", text: $text)
            .focused($isFocused)
            .onSubmit {
                isFocused = false
                onCommit()
            }
    }
}

private struct UnmountingHostState: Sendable {
    var showPrompt = true
    var status = "waiting"
}

private struct UnmountingFieldHost: View {
    @Bindable var store: ObservableStore<UnmountingHostState>

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.showPrompt {
                UnmountingChildField {
                    store.showPrompt = false
                    store.status = "sending"
                }
            }
            Text(store.status)
        }
    }
}

@Suite("Lifecycle")
struct LifecycleTests {
    @Test("Appear and disappear actions run once per mount")
    func appearAndDisappear() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(LifecycleHost(recorder: recorder), size: cells(20, 4))
        #expect(recorder.events.isEmpty)
        await renderer.click(x: 0, y: 0)
        #expect(recorder.events == ["appear"])
        await renderer.click(x: 0, y: 1)
        await renderer.click(x: 0, y: 1)
        #expect(recorder.events == ["appear"])
        await renderer.click(x: 0, y: 0)
        #expect(recorder.events == ["appear", "disappear"])
        #expect(await renderer.line(2).isEmpty)
        await renderer.shutdown()
    }

    @Test("A task with an id restarts when the id changes and only then")
    func taskIdentity() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Restarting(recorder: recorder), size: cells(20, 3))
        #expect(recorder.events == ["start 0"])
        await renderer.click(x: 0, y: 1)
        #expect(recorder.events == ["start 0"])
        await renderer.click(x: 0, y: 0)
        #expect(recorder.events.sorted() == ["start 0", "start 1", "stop 0"])
        await renderer.shutdown()
        #expect(recorder.events.sorted() == ["start 0", "start 1", "stop 0", "stop 1"])
    }

    @Test("A task writes state after the first frame and the scene follows")
    func taskWritesState() async {
        let renderer = await TestRenderer.start(Loader(), size: cells(20, 1))
        await renderer.waitForTasks()
        #expect(await renderer.line(0) == "loaded")
        await renderer.shutdown()
    }

    @Test("onChange reports the old and the new value, and the initial value when asked")
    func onChange() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Changes(recorder: recorder), size: cells(20, 3))
        #expect(recorder.events == ["fired"])
        await renderer.click(x: 0, y: 1)
        #expect(recorder.events == ["fired"])
        await renderer.click(x: 0, y: 0)
        await renderer.click(x: 0, y: 0)
        #expect(recorder.events.filter { $0 != "fired" } == ["1->2", "2->4"])
        #expect(recorder.count(of: "fired") == 3)
        await renderer.shutdown()
    }

    @Test("State written in onAppear is in the first frame that is shown")
    func appearWritesState() async {
        let renderer = await TestRenderer.start(AppearWriter(), size: cells(20, 1))
        #expect(await renderer.line(0) == "after")
        #expect(await renderer.writtenFrames.count == 1)
        await renderer.shutdown()
    }

    @Test("Shutdown runs disappear actions and cancels tasks, and later events do nothing")
    func shutdown() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(LifecycleHost(recorder: recorder), size: cells(20, 4))
        await renderer.click(x: 0, y: 0)
        await renderer.shutdown()
        #expect(recorder.events == ["appear", "disappear"])
        await renderer.click(x: 0, y: 0)
        await renderer.shutdown()
        #expect(recorder.events == ["appear", "disappear"])
    }

    @Test("Unmounting a dirty child resets the wake latch for subsequent store mutations")
    func unmountResetsWakeLatch() async {
        let store = ObservableStore(UnmountingHostState())
        let renderer = await TestRenderer.start(UnmountingFieldHost(store: store), size: cells(20, 4))
        await renderer.click(x: 0, y: 0)
        await renderer.type("ab")
        await renderer.press(.return)
        #expect(await renderer.line(0) == "sending")
        store.status = "done"
        var rendered = await renderer.line(0)
        for _ in 0..<200 where rendered != "done" {
            try? await Task.sleep(for: .milliseconds(5))
            rendered = await renderer.line(0)
        }
        await renderer.shutdown()
        #expect(rendered == "done")
    }
}
