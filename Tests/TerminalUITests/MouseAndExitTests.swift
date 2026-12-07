import Synchronization
import TerminalUI
import Testing

private final class MouseRecorder: Sendable {
    struct Hit: Equatable, Sendable {
        var label: String
        var x: Int
        var y: Int
        var frame: TerminalRect
    }

    private let hitsBox = Mutex<[Hit]>([])
    private let exitBox = Mutex(0)

    var hits: [Hit] { hitsBox.withLock { $0 } }
    var exits: Int { exitBox.withLock { $0 } }

    func recordHit(_ label: String, event: MouseEvent, frame: TerminalRect) {
        hitsBox.withLock { $0.append(Hit(label: label, x: event.location.x, y: event.location.y, frame: frame)) }
    }

    func recordExit() {
        exitBox.withLock { $0 += 1 }
    }
}

private struct MouseAndExitView: View {
    let recorder: MouseRecorder
    @Environment(\.exitTerminal) private var exitTerminal
    @State private var count = 0

    var body: some View {
        let rec = recorder
        let exit = exitTerminal
        return VStack(alignment: .leading, spacing: 0) {
            Text("outer \(count)")
                .frame(width: 12, height: 2, alignment: .topLeading)
                .onMouseEvent { event, frame in
                    guard event.kind == .down else { return false }
                    rec.recordHit("outer", event: event, frame: frame)
                    return false
                }
            Button("inner") {
                rec.recordExit()
                exit()
            }
            .onMouseEvent { event, frame in
                guard event.kind == .down else { return false }
                rec.recordHit("inner", event: event, frame: frame)
                return event.location.x == frame.minX
            }
        }
        .onMouseEvent { event, frame in
            guard event.kind == .down, event.location.y == 0 else { return false }
            rec.recordHit("root", event: event, frame: frame)
            count += 1
            return true
        }
    }
}

@Suite("Mouse hit-testing and exit environment")
struct MouseAndExitTests {
    @Test("Inner .onMouseEvent runs first with exact frame and stops fallback clicks when handled")
    func mouseHitTesting() async {
        let recorder = MouseRecorder()
        let renderer = await TestRenderer.start(
            MouseAndExitView(recorder: recorder),
            size: TerminalSize(width: 30, height: 6)
        )
        await renderer.click(x: 0, y: 0)
        #expect(recorder.hits.map(\.label) == ["outer", "root"])
        #expect(await renderer.line(0) == "outer 1")

        await renderer.click(x: 0, y: 2)
        #expect(recorder.hits.map(\.label) == ["outer", "root", "inner"])
        #expect(recorder.exits == 0)

        await renderer.click(x: 2, y: 2)
        #expect(recorder.hits.map(\.label) == ["outer", "root", "inner", "inner"])
        #expect(recorder.exits == 1)
        await renderer.shutdown()
    }
}
