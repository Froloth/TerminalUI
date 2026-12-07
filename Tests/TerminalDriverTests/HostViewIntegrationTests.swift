import Synchronization
import TerminalDriver
import TerminalUI
import Testing

private final class MousePointRecorder: Sendable {
    private let storage = Mutex<[TerminalPoint]>([])

    var points: [TerminalPoint] { storage.withLock { $0 } }

    func append(_ point: TerminalPoint) {
        storage.withLock { points in points.append(point) }
    }
}

/// Replays CSI cursor moves, screen clears, and UTF-8 glyphs from a raw PTY stream into a grid.
private struct PlainScreenReplay {
    var rows: [[Character]]
    var cursor = TerminalPoint.zero

    init(cols: Int = 80, rows: Int = 24) {
        self.rows = Array(repeating: Array(repeating: " ", count: cols), count: rows)
    }

    mutating func feed(_ bytes: [UInt8]) {
        let scalars = Array((String(validating: bytes, as: UTF8.self) ?? "").unicodeScalars)
        var index = 0
        while index < scalars.count {
            if scalars[index] == "\u{1B}", index + 1 < scalars.count {
                index = skipEscape(scalars, from: index)
                continue
            }
            if cursor.y < rows.count, cursor.x < rows[cursor.y].count {
                rows[cursor.y][cursor.x] = Character(scalars[index])
                cursor.x += 1
            }
            index += 1
        }
    }

    func line(_ row: Int) -> String {
        guard row >= 0, row < rows.count else { return "" }
        return String(rows[row]).replacing(/\s+$/, with: "")
    }

    private mutating func skipEscape(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        guard scalars[start + 1] == "[" else { return start + 2 }
        var end = start + 2
        while end < scalars.count, !(scalars[end].value >= 0x40 && scalars[end].value <= 0x7E) {
            end += 1
        }
        guard end < scalars.count else { return scalars.count }
        let params = String(String.UnicodeScalarView(scalars[(start + 2)..<end]))
        switch scalars[end] {
        case "H":
            let parts = params.split(separator: ";").compactMap { Int($0) }
            cursor = TerminalPoint(x: max(0, (parts.count > 1 ? parts[1] : 1) - 1), y: max(0, (parts.first ?? 1) - 1))
        case "J":
            rows = Array(repeating: Array(repeating: " ", count: rows[0].count), count: rows.count)
        default:
            break
        }
        return end + 1
    }
}

private struct HostedFormView: View {
    let mouseRecorder: MousePointRecorder
    @Environment(\.exitTerminal) private var exitTerminal
    @State private var secret = ""
    @State private var label = "ready"

    var body: some View {
        let exit = exitTerminal
        let recorder = mouseRecorder
        return VStack(alignment: .leading, spacing: 0) {
            Text("status: \(label)")
            SecureField("pass", text: $secret)
                .onMouseEvent { event, frame in
                    guard event.kind == .down else { return false }
                    recorder.append(
                        TerminalPoint(x: event.location.x - frame.minX, y: event.location.y - frame.minY)
                    )
                    label = "clicked"
                    return true
                }
            Button("quit") { exit() }
        }
    }
}

@Suite("TerminalHost View integration", .timeLimit(.minutes(1)))
struct HostViewIntegrationTests {
    @Test func hostsViewWithSecureFieldMouseCoordinatesAndExitTerminal() async throws {
        let pty = try PtyPair(cols: 80, rows: 24)
        let before = try TerminalModeSnapshot(pty.ttyFD)
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD)
        let mousePoints = MousePointRecorder()
        let task = Task {
            try await TerminalHost.run(rootView: HostedFormView(mouseRecorder: mousePoints), driver: driver)
        }

        var screen = PlainScreenReplay(cols: 80, rows: 24)
        let entered = try await pty.readPrimary(until: bytes("ready"))
        screen.feed(entered)
        #expect(screen.line(0) == "status: ready")

        // SGR mouse click at 1-based (4, 2) hits row 1 (`SecureField`) at relative offset (3, 0).
        try pty.writePrimary(bytes("\u{1B}[<0;4;2M\u{1B}[<0;4;2m"))
        let clicked = await eventually { mousePoints.points == [TerminalPoint(x: 3, y: 0)] }
        #expect(clicked)
        let afterClick = try await pty.readPrimary(until: bytes("clicked"))
        screen.feed(afterClick)
        #expect(screen.line(0) == "status: clicked")

        // Focus `SecureField`, type secret characters, verify bullets appear without plaintext leakage, then quit.
        try pty.writePrimary(bytes("\ts3cr3t"))
        let deadline = ContinuousClock.now + .seconds(5)
        var rawMasked: [UInt8] = []
        while screen.line(1) != "••••••", ContinuousClock.now < deadline {
            let chunk = try pty.readPrimaryNonBlocking()
            if chunk.isEmpty {
                try? await Task.sleep(for: .milliseconds(2))
            } else {
                rawMasked += chunk
                screen.feed(chunk)
            }
        }
        #expect(screen.line(1) == "••••••")
        let rawText = String(validating: rawMasked, as: UTF8.self) ?? ""
        #expect(!rawText.contains("s3cr3t"))

        // Tab to `Button("quit")` and press Space to trigger `@Environment(\.exitTerminal)`.
        try pty.writePrimary(bytes("\t "))
        try await task.value
        let exitSeq = TerminalDriverOptions.default.exitSequence
        let tail = try await pty.readPrimary(until: exitSeq)
        #expect(tail.suffix(exitSeq.count).elementsEqual(exitSeq))
        #expect(!driver.isRawMode)
        #expect(try TerminalModeSnapshot(pty.ttyFD) == before)
    }
}
