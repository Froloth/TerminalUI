@testable import TerminalUI
import Testing

private struct Counter: View {
    @State private var count = 9

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("count \(count)")
            Button("add") { count += 1 }
        }
    }
}

private struct Meter: View {
    @State private var level = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("up") { level += 1 }
            Canvas { context, size in
                context.fill(TerminalRect(x: 0, y: 0, width: level, height: 1), character: "#")
                context.draw("lv", at: TerminalPoint(x: size.width - 2, y: 0), foreground: .red)
                context.fill(TerminalRect(x: 0, y: 1, width: 99, height: 99), with: .blue)
            }
            .frame(width: 8, height: 2)
        }
    }
}

@Suite("Render pipeline")
struct PipelineTests {
    private static let size = cells(20, 3)

    private static func key(_ key: KeyEquivalent) -> [TerminalEvent] {
        [.key(KeyPress(key: key))]
    }

    @Test("Frames painted while a write is in flight replace each other, and the newest one is written")
    func latestWins() async {
        let sink = GatedSink()
        let renderer = TestRenderer(Counter(), size: Self.size, output: sink)
        await renderer.session.start()
        await sink.waitForWrite()
        let first = await renderer.buffer

        await renderer.sendWithoutSettling(Self.key(.tab))
        for _ in 0..<5 {
            await renderer.sendWithoutSettling(Self.key(.return))
        }
        let during = await renderer.statistics
        #expect(await sink.startedWrites == 1)
        #expect(during.renderedFrames == 7)
        #expect(during.writtenFrames == 0)
        #expect(during.coalescedFrames == 5)
        #expect(await renderer.line(0) == "count 14")

        await sink.open()
        await renderer.settle()
        let after = await renderer.statistics
        let frames = await sink.frames
        #expect(after.writtenFrames == 2)
        #expect(after.coalescedFrames == 5)
        #expect(frames.count == 2)
        #expect(after.writtenBytes == frames.reduce(0) { $0 + $1.count })

        var model = ScreenModel(size: Self.size)
        model.feed(frames[0])
        #expect(model.matches(first))
        model.feed(frames[1])
        let last = await renderer.buffer
        #expect(model.matches(last))
        #expect(model.line(0).hasPrefix("count 14"))
        let profile = await renderer.profile
        #expect(profile.dirtyCells == 5)
        #expect(profile.encodedBytes == frames[1].count)
        #expect(profile.generation == 7)
        await renderer.shutdown()
    }

    @Test("A scene at rest renders nothing and writes nothing")
    func idle() async throws {
        let renderer = await TestRenderer.start(Counter(), size: Self.size)
        let before = await renderer.statistics
        await renderer.session.waitUntilIdle()
        await renderer.sendWithoutSettling([.focusGained, .focusLost, .resize(Self.size)])
        await renderer.press(.function(5))
        await renderer.paste("ignored")
        await renderer.click(x: 19, y: 2)
        try await Task.sleep(for: .milliseconds(30))
        await renderer.settle()
        #expect(await renderer.statistics == before)
        #expect(before.renderedFrames == 1)
        #expect(before.writtenFrames == 1)
        #expect(before.coalescedFrames == 0)
        await renderer.shutdown()
    }

    @Test("The profile describes the last frame")
    func profile() async {
        let renderer = await TestRenderer.start(Counter(), size: Self.size)
        let first = await renderer.profile
        #expect(first.generation == 1)
        #expect(first.evaluatedBodies == 1)
        #expect(first.shapedTexts == 2)
        #expect(first.dirtyCells == 9)
        #expect(first.passes == 1)
        #expect(first.activeNodes == 8)
        #expect(first.resolvedNodes == 8)
        #expect(first.layoutVisits > 0)
        let alive = await renderer.activeNodeCount
        #expect(first.activeNodes == alive)

        await renderer.press(.tab)
        let focus = await renderer.profile
        #expect(focus.generation == 2)
        #expect(focus.evaluatedBodies == 0)
        #expect(focus.resolvedNodes == 0)
        #expect(focus.layoutVisits == 0)
        #expect(focus.dirtyCells == 3)

        await renderer.press(.return)
        let update = await renderer.profile
        #expect(update.generation == 3)
        #expect(update.evaluatedBodies == 1)
        #expect(update.shapedTexts == 1)
        #expect(update.dirtyCells == 2)
        #expect(update.encodedBytes == (await renderer.writtenFrames.last?.count ?? 0))
        #expect(update.renderDuration >= .zero)
        await renderer.shutdown()
    }

    @Test("After a failed write the next frame repaints the whole screen")
    func failedWrite() async {
        let sink = FailingSink(failures: 1)
        let renderer = await TestRenderer.start(Counter(), size: Self.size, output: sink)
        #expect(await renderer.statistics.failedWrites == 1)
        #expect(await renderer.statistics.writtenFrames == 0)
        await renderer.press(.tab)
        let frames = await sink.frames
        #expect(frames.count == 1)
        var model = ScreenModel(size: Self.size)
        model.feed(frames[0])
        #expect(model.clears == 1)
        #expect(model.matches(await renderer.buffer))
        await renderer.shutdown()
    }

    @Test("A resize clears the screen and lays the scene out again")
    func resize() async {
        let view = Text("the quick brown fox").frame(maxWidth: .infinity, alignment: .trailing)
        let renderer = await TestRenderer.start(view, size: cells(24, 2))
        #expect(await renderer.line(0) == "     the quick brown fox")
        let written = await renderer.writtenFrames.count
        await renderer.resize(to: cells(10, 3))
        #expect(await renderer.text == " the quick\n brown fox\n")
        let frames = await renderer.writtenFrames
        var model = ScreenModel(size: cells(24, 2))
        for frame in frames.prefix(written) {
            model.feed(frame)
        }
        model.resize(to: cells(10, 3))
        for frame in frames.dropFirst(written) {
            model.feed(frame)
        }
        #expect(model.clears == 2)
        #expect(model.matches(await renderer.buffer))
        await renderer.shutdown()
    }

    @Test("A canvas repaints when state its closure reads changes, without evaluating a body")
    func canvas() async {
        let renderer = await TestRenderer.start(Meter(), size: cells(12, 4))
        #expect(await renderer.line(1) == "##    lv")
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.line(1) == "###   lv")
        #expect(await renderer.profile.evaluatedBodies == 0)
        let buffer = await renderer.buffer
        #expect(buffer[6, 1].foreground == .red)
        #expect(buffer[7, 2].background == .blue)
        #expect(buffer[8, 2].background == .default)
        #expect(buffer[0, 3].background == .default)
        await renderer.shutdown()
    }

    @Test("Events sent from many tasks are all applied")
    func concurrentEvents() async {
        let renderer = await TestRenderer.start(Counter(), size: Self.size)
        await renderer.press(.tab)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<25 {
                        await renderer.sendWithoutSettling(Self.key(.return))
                    }
                }
            }
        }
        await renderer.settle()
        #expect(await renderer.line(0) == "count 209")
        let statistics = await renderer.statistics
        #expect(statistics.writtenFrames + statistics.coalescedFrames <= statistics.renderedFrames)
        #expect(await renderer.screen(size: Self.size).matches(await renderer.buffer))
        await renderer.shutdown()
    }
}
