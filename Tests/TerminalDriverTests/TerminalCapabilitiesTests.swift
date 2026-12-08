import Synchronization
import TerminalDriver
import TerminalUI
import Testing

/// Records, when shutdown finishes, whether the driver was still in raw mode.
private final class ShutdownProbe: Sendable {
    private let state = Mutex<[Bool]>([])
    private let started = Mutex(false)
    let driver: LiveTerminalDriver

    init(driver: LiveTerminalDriver) {
        self.driver = driver
    }

    var rawModeAtShutdown: [Bool] { state.withLock { $0 } }
    var hasStarted: Bool { started.withLock { $0 } }

    func markStarted() {
        started.withLock { $0 = true }
    }

    func recordShutdown() {
        let raw = driver.isRawMode
        state.withLock { $0.append(raw) }
    }
}

/// A session whose shutdown suspends on work that task cancellation cannot cut short.
private struct SlowShutdownSession: TerminalRuntimeSession {
    let probe: ShutdownProbe

    func start() {
        probe.markStarted()
    }

    func send(_: [TerminalEvent]) {}

    func waitUntilIdle() {}

    func shutdown() async {
        await withCheckedContinuation { continuation in
            Task.detached {
                try? await Task.sleep(for: .milliseconds(30))
                continuation.resume()
            }
        }
        probe.recordShutdown()
    }

    func invalidate() {}
}

private final class GraphicsRecorder: Sendable {
    private let state = Mutex<TerminalGraphicsProtocol?>(nil)

    var value: TerminalGraphicsProtocol? { state.withLock { $0 } }

    func record(_ graphics: TerminalGraphicsProtocol) {
        state.withLock { $0 = graphics }
    }
}

private struct GraphicsProbeView: View {
    let recorder: GraphicsRecorder
    @Environment(\.terminalGraphics) private var graphics

    var body: some View {
        recorder.record(graphics)
        return Text("graphics")
    }
}

@Suite struct TerminalCapabilitiesTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let environment: [String: String]
        let expected: TerminalGraphicsProtocol

        var testDescription: String { "\(environment) -> \(expected)" }
    }

    static let cases: [Case] = [
        Case(environment: [:], expected: .halfBlock),
        Case(environment: ["TERM": "xterm-256color", "TERM_PROGRAM": "Apple_Terminal"], expected: .halfBlock),
        Case(environment: ["KITTY_WINDOW_ID": "1"], expected: .kitty),
        Case(environment: ["KITTY_WINDOW_ID": ""], expected: .halfBlock),
        Case(environment: ["GHOSTTY_RESOURCES_DIR": "/opt/ghostty"], expected: .kitty),
        Case(environment: ["TERM": "xterm-kitty"], expected: .kitty),
        Case(environment: ["TERM": "xterm-ghostty"], expected: .kitty),
        Case(environment: ["TERM_PROGRAM": "Kitty"], expected: .kitty),
        Case(environment: ["TERM_PROGRAM": "ghostty"], expected: .kitty),
        Case(environment: ["TMUX": "/tmp/tmux-501/default,1,0", "TERM": "xterm-kitty"], expected: .halfBlock),
        Case(environment: ["TMUX": "", "KITTY_WINDOW_ID": "3"], expected: .kitty)
    ]

    @Test(arguments: cases)
    func detectsGraphicsFromEnvironment(_ entry: Case) {
        #expect(TerminalCapabilities.detectGraphics(environment: entry.environment) == entry.expected)
    }

    @Test func optionsLeaveGraphicsToDetection() {
        #expect(TerminalDriverOptions.default.graphicsProtocol == nil)
        #expect(TerminalDriverOptions.rawOnly.graphicsProtocol == nil)
    }
}

@Suite("TerminalHost shutdown ordering and graphics", .timeLimit(.minutes(1)))
struct TerminalHostOrderingTests {
    enum Exit: CaseIterable, Sendable {
        case endOfInput
        case controlC
        case cancellation
    }

    @Test(arguments: Exit.allCases)
    func sessionShutdownFinishesBeforeTheDriverRestores(_ exit: Exit) async throws {
        let pty = try PtyPair(cols: 40, rows: 10)
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD)
        let probe = ShutdownProbe(driver: driver)
        let host = Task {
            try await TerminalHost.run(sessionFactory: { _, _ in SlowShutdownSession(probe: probe) }, driver: driver)
        }
        #expect(await eventually { probe.hasStarted })
        switch exit {
        case .endOfInput:
            driver.stopInput()
            try await host.value
        case .controlC:
            try pty.writePrimary([0x03])
            try await host.value
        case .cancellation:
            host.cancel()
            await #expect(throws: CancellationError.self) { try await host.value }
        }
        #expect(probe.rawModeAtShutdown == [true])
        #expect(!driver.isRawMode)
    }

    @Test(arguments: [TerminalGraphicsProtocol.kitty, .halfBlock])
    func hostedViewsSeeTheConfiguredGraphicsProtocol(_ graphics: TerminalGraphicsProtocol) async throws {
        var options = TerminalDriverOptions.default
        options.graphicsProtocol = graphics
        try await expectHostedGraphics(options: options, equals: graphics)
    }

    @Test func hostedViewsSeeTheDetectedGraphicsProtocolByDefault() async throws {
        try await expectHostedGraphics(options: .default, equals: TerminalCapabilities.detectGraphics())
    }

    private func expectHostedGraphics(
        options: TerminalDriverOptions,
        equals expected: TerminalGraphicsProtocol
    ) async throws {
        let pty = try PtyPair(cols: 40, rows: 10)
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD, options: options)
        let recorder = GraphicsRecorder()
        let host = Task {
            try await TerminalHost.run(rootView: GraphicsProbeView(recorder: recorder), driver: driver)
        }
        _ = try await pty.readPrimary(until: bytes("graphics"))
        #expect(recorder.value == expected)
        driver.stopInput()
        try await host.value
    }
}
