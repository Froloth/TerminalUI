@testable import TerminalUI
import Testing

private let repaintPrefix = ANSIDiffEncoder.beginSynchronizedUpdate + ANSIDiffEncoder.clearScreen

private func picture(_ hash: UInt64) -> KittyImageData {
    let data = (0..<6).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(hash)) }
    return KittyImageData(contentHash: hash, bytes: data, format: .png, pixelSize: cells(16, 32))
}

private func text(_ frame: [UInt8]) -> String {
    String(validating: frame, as: UTF8.self) ?? ""
}

private func nonBlankCells(_ buffer: CellBuffer) -> Int {
    buffer.cells.count { $0.width > 0 && $0.grapheme != " " }
}

private struct Panel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("hello")
            Text("world").foregroundStyle(.red)
            Text("─────")
        }
    }
}

private struct Photo: View {
    let image: KittyImageData

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("photo")
            KittyImage(image)
        }
    }
}

/// A button that asks for a repaint through the environment, and hands the action out to the test.
private struct RedrawButton: View {
    let presses: Shared<Int>
    let captured: Shared<RedrawTerminalAction?>
    @Environment(\.redrawTerminal) private var redraw

    var body: some View {
        let action = redraw
        let counter = presses
        captured.value = action
        return VStack(alignment: .leading, spacing: 0) {
            Button("redraw") {
                counter.value += 1
                action()
            }
            Text("status line")
        }
    }
}

@Suite("Full-screen invalidate and redraw", .timeLimit(.minutes(1)))
struct InvalidateRedrawTests {
    @Test("invalidate() repaints an unchanged screen in full")
    func unchangedRepaint() async {
        let renderer = await TestRenderer.start(Panel(), size: cells(20, 4))
        let before = await renderer.writtenFrames.count
        #expect(before == 1)

        await renderer.session.invalidate()
        let frames = await renderer.writtenFrames
        #expect(frames.count == before + 1)
        let repaint = text(frames[before])
        #expect(repaint.hasPrefix(repaintPrefix))
        #expect(repaint.hasSuffix(ANSIDiffEncoder.endSynchronizedUpdate))
        #expect(!repaint.contains(KittyPlaneEncoder.deleteAllPlacements))
        let buffer = await renderer.buffer
        #expect(await renderer.profile.dirtyCells >= nonBlankCells(buffer))
        #expect(nonBlankCells(buffer) == 15)
        #expect(await renderer.statistics.writtenFrames == 2)

        let screen = await renderer.screen(size: cells(20, 4))
        #expect(screen.matches(buffer))
        #expect(screen.clears == 2)
        #expect(screen.unsynchronizedWrites == 0)

        // A second request repaints again; nothing else is written in between.
        await renderer.session.invalidate()
        await renderer.settle()
        let again = await renderer.writtenFrames
        #expect(again.count == before + 2)
        #expect(text(again[before + 1]) == repaint)
        await renderer.shutdown()
    }

    @Test("invalidate() deletes Kitty placements, then transmits and places them again")
    func kittyRepaint() async {
        let renderer = await TestRenderer.start(Photo(image: picture(21)), size: cells(20, 5))
        let placements = await renderer.buffer.kittyPlacements
        #expect(placements.count == 1)
        let initial = await renderer.screen(size: cells(20, 5)).graphics
        #expect(initial.count == 2)

        await renderer.session.invalidate()
        let frames = await renderer.writtenFrames
        #expect(frames.count == 2)
        let repaint = text(frames[1])
        #expect(repaint.hasPrefix(repaintPrefix + KittyPlaneEncoder.deleteAllPlacements))

        var model = ScreenModel(size: cells(20, 5))
        model.feed(frames[1])
        #expect(model.graphics.first == "a=d,d=a,q=2")
        #expect(model.graphics.dropFirst() == initial[...])
        #expect(model.graphics.count { $0.hasPrefix("a=p") } == placements.count)
        #expect(model.unsynchronizedWrites == 0)
        let buffer = await renderer.buffer
        #expect(model.matches(buffer))
        #expect(await renderer.profile.dirtyCells >= nonBlankCells(buffer))
        await renderer.shutdown()
    }

    @Test("invalidate() before start() and after shutdown() writes nothing")
    func nonRunningStates() async {
        let presses = Shared(0)
        let captured = Shared<RedrawTerminalAction?>(nil)
        let renderer = TestRenderer(RedrawButton(presses: presses, captured: captured), size: cells(20, 3))
        await renderer.session.invalidate()
        #expect(await renderer.writtenFrames.isEmpty)
        #expect(await renderer.statistics.writtenFrames == 0)

        await renderer.start()
        #expect(await renderer.writtenFrames.count == 1)
        await renderer.shutdown()
        await renderer.session.invalidate()
        captured.value?()
        await renderer.session.invalidate()
        await renderer.session.waitUntilIdle()
        #expect(await renderer.writtenFrames.count == 1)
        #expect(captured.value != nil)
        #expect(presses.value == 0)

        // A repaint racing a shutdown neither hangs nor writes after the session stopped.
        let racing = await TestRenderer.start(Panel(), size: cells(20, 4))
        async let repaint: Void = racing.session.invalidate()
        async let stop: Void = racing.shutdown()
        _ = await (repaint, stop)
        await racing.session.invalidate()
        #expect(await racing.writtenFrames.count <= 2)
    }

    @Test("@Environment(\\.redrawTerminal) called from a view repaints the whole screen")
    func viewInvokedRedraw() async {
        let presses = Shared(0)
        let captured = Shared<RedrawTerminalAction?>(nil)
        let size = cells(20, 3)
        let renderer = await TestRenderer.start(RedrawButton(presses: presses, captured: captured), size: size)
        let before = await renderer.writtenFrames.count

        await renderer.click(x: 1, y: 0)
        #expect(presses.value == 1)
        let frames = await renderer.writtenFrames
        #expect(frames.count > before)
        #expect(frames.dropFirst(before).contains { text($0).hasPrefix(repaintPrefix) })
        let screen = await renderer.screen(size: size)
        let buffer = await renderer.buffer
        #expect(screen.matches(buffer))
        #expect(screen.clears == 2)

        // The captured action also works from outside a view update.
        let count = frames.count
        captured.value?()
        await renderer.settle()
        let after = await renderer.writtenFrames
        #expect(after.count == count + 1)
        #expect(after.last.map(text)?.hasPrefix(repaintPrefix) == true)
        await renderer.shutdown()
    }

    @Test("A session made by TerminalSession.make provides a live redraw action")
    func sessionFactoryWiring() async {
        let sink = RecordingOutputSink()
        let captured = Shared<RedrawTerminalAction?>(nil)
        let session = TerminalSession.make(
            rootView: RedrawButton(presses: Shared(0), captured: captured), initialSize: cells(20, 3), output: sink
        )
        await session.start()
        await session.waitUntilIdle()
        #expect(await sink.frames.count == 1)

        captured.value?()
        await session.waitUntilIdle()
        let frames = await sink.frames
        #expect(frames.count == 2)
        #expect(frames.last.map(text)?.hasPrefix(repaintPrefix) == true)
        await session.shutdown()
        // Outside a session the action does nothing.
        EnvironmentValues().redrawTerminal()
    }
}
