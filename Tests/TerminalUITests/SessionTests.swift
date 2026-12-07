import TerminalUI
import Testing

private struct Greeting: View {
    let recorder: Recorder
    @State private var count = 0

    var body: some View {
        let log = recorder
        return Text("hello \(count)")
            .onAppear { log.record("appear") }
            .onDisappear { log.record("disappear") }
            .onKeyPress { press in
                guard press.key == .character("+") else { return .ignored }
                count += 1
                return .handled
            }
    }
}

private struct Sidebar: Scene {
    let recorder: Recorder

    var body: some Scene {
        WindowGroup("Sidebar") {
            Greeting(recorder: recorder)
        }
    }
}

private struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            Text("from app")
        }
        WindowGroup("second") {
            Text("not shown")
        }
    }
}

@Suite("Session")
struct SessionTests {
    private static let size = cells(16, 2)
    private static let plus = TerminalEvent.key(KeyPress(key: .character("+")))

    /// The rows of the terminal screen after everything `sink` recorded, trailing blanks removed.
    private static func rows(of sink: RecordingOutputSink) async -> [String] {
        var model = ScreenModel(size: size)
        for frame in await sink.frames {
            model.feed(frame)
        }
        return (0..<size.height).map { row in
            var line = model.line(row)
            while line.hasSuffix(" ") {
                line.removeLast()
            }
            return line
        }
    }

    @Test("A session renders a root view, reacts to events, and stops")
    func rootView() async {
        let recorder = Recorder()
        let sink = RecordingOutputSink()
        let session = TerminalSession.make(
            rootView: Greeting(recorder: recorder), initialSize: Self.size, output: sink
        )
        await session.send([Self.plus])
        await session.waitUntilIdle()
        #expect(await sink.frames.isEmpty)
        #expect(recorder.events.isEmpty)

        await session.start()
        await session.start()
        await session.waitUntilIdle()
        #expect(recorder.events == ["appear"])
        #expect(await sink.frames.count == 1)
        #expect(await Self.rows(of: sink) == ["hello 0", ""])

        await session.send([Self.plus, Self.plus, .key(KeyPress(key: .character("x")))])
        await session.waitUntilIdle()
        #expect(await Self.rows(of: sink) == ["hello 2", ""])

        await session.shutdown()
        await session.shutdown()
        #expect(recorder.events == ["appear", "disappear"])
        let written = await sink.frames.count
        await session.send([Self.plus])
        await session.start()
        await session.waitUntilIdle()
        #expect(await sink.frames.count == written)
        await sink.removeAll()
        #expect(await sink.text.isEmpty)
    }

    @Test("A session shows the first window of a scene or an app")
    func scenesAndApps() async {
        let recorder = Recorder()
        let sceneSink = RecordingOutputSink()
        let scene = TerminalSession.make(scene: Sidebar(recorder: recorder), initialSize: Self.size, output: sceneSink)
        await scene.start()
        await scene.waitUntilIdle()
        #expect(await Self.rows(of: sceneSink) == ["hello 0", ""])
        await scene.shutdown()

        let appSink = RecordingOutputSink()
        let app = TerminalSession.make(app: DemoApp(), initialSize: Self.size, output: appSink)
        await app.start()
        await app.waitUntilIdle()
        #expect(await Self.rows(of: appSink) == ["from app", ""])
        #expect(await !appSink.text.contains("shown"))
        await app.shutdown()
    }

    @Test("The test driver is the renderer under its architecture name")
    func driverAlias() async {
        let driver: TerminalTestDriver = await TerminalTestDriver.start(Text("driver"), size: Self.size)
        #expect(await driver.contains("driver"))
        #expect(TestRenderer.defaultSize == TerminalSize(width: 80, height: 24))
        await driver.shutdown()
    }
}
