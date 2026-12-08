import Synchronization
import TerminalDriver
import TerminalUI
import Testing

/// Records what `TerminalHost` does to a session.
private final class SessionProbe: Sendable {
    struct Record {
        var size: TerminalSize?
        var started = false
        var events: [TerminalEvent] = []
        var shutdowns = 0
    }

    static let frame = bytes("\u{1B}[?2026h\u{1B}[1;1Hhello\u{1B}[?2026l")

    private let state = Mutex(Record())

    var record: Record { state.withLock { $0 } }

    func makeSession(size: TerminalSize, sink: any TerminalOutputSink) -> any TerminalRuntimeSession {
        state.withLock { $0.size = size }
        return ProbeSession(probe: self, sink: sink)
    }

    func update(_ change: (inout Record) -> Void) {
        state.withLock { change(&$0) }
    }

    func waitFor(_ condition: (Record) -> Bool) async -> Bool {
        await eventually { condition(record) }
    }
}

private struct ProbeSession: TerminalRuntimeSession {
    let probe: SessionProbe
    let sink: any TerminalOutputSink

    func start() async {
        try? await sink.writeFrame(SessionProbe.frame)
        probe.update { $0.started = true }
    }

    func send(_ events: [TerminalEvent]) {
        probe.update { $0.events += events }
    }

    func waitUntilIdle() {}

    func shutdown() {
        probe.update { $0.shutdowns += 1 }
    }

    func invalidate() {}
}

@Suite("TerminalHost on a real pty", .timeLimit(.minutes(1)))
struct TerminalHostTests {
    private struct Rig {
        let pty: PtyPair
        let before: TerminalModeSnapshot
        let driver: LiveTerminalDriver
        let probe = SessionProbe()

        init() throws {
            pty = try PtyPair(cols: 100, rows: 30)
            before = try TerminalModeSnapshot(pty.ttyFD)
            driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD)
        }

        func launch(stopOnCtrlC: Bool = true) -> Task<Void, any Error> {
            Task { [probe, driver] in
                try await TerminalHost.run(
                    sessionFactory: { probe.makeSession(size: $0, sink: $1) }, driver: driver, stopOnCtrlC: stopOnCtrlC
                )
            }
        }

        /// The terminal is back in its saved mode, the exit sequence was written, and the session shut down once.
        func expectTornDown(sourceLocation: SourceLocation = #_sourceLocation) async throws {
            #expect(probe.record.shutdowns == 1, sourceLocation: sourceLocation)
            #expect(!driver.isRawMode, sourceLocation: sourceLocation)
            #expect(try TerminalModeSnapshot(pty.ttyFD) == before, sourceLocation: sourceLocation)
            let exit = TerminalDriverOptions.default.exitSequence
            let tail = try await pty.readPrimary(until: exit)
            #expect(tail.suffix(exit.count).elementsEqual(exit), sourceLocation: sourceLocation)
        }
    }

    @Test func sessionRunsFromRawModeToCtrlCShutdown() async throws {
        let rig = try Rig()
        let host = rig.launch()
        #expect(await rig.probe.waitFor(\.started))
        #expect(rig.driver.isRawMode)
        #expect(rig.probe.record.size == TerminalSize(width: 100, height: 30))
        let output = try await rig.pty.readPrimary(until: SessionProbe.frame)
        #expect(output == TerminalDriverOptions.default.enterSequence + SessionProbe.frame)

        try rig.pty.setWindowSize(cols: 120, rows: 40)
        #expect(await rig.probe.waitFor { $0.events.contains(.resize(TerminalSize(width: 120, height: 40))) })

        try rig.pty.writePrimary(bytes("\u{1B}[200~hello\r\nworld\u{1B}x\u{1B}[201~"))
        #expect(await rig.probe.waitFor { $0.events.contains(.paste("hello\nworldx")) })

        try rig.pty.writePrimary(bytes("q") + [0x03] + bytes("z"))
        try await host.value
        #expect(rig.probe.record.events == [
            .resize(TerminalSize(width: 120, height: 40)), .paste("hello\nworldx"), key(.character("q"))
        ])
        try await rig.expectTornDown()
    }

    @Test func ctrlCIsForwardedWhenStopOnCtrlCIsOff() async throws {
        let rig = try Rig()
        let host = rig.launch(stopOnCtrlC: false)
        #expect(await rig.probe.waitFor(\.started))
        try rig.pty.writePrimary([0x03])
        #expect(await rig.probe.waitFor { $0.events == [key(.character("c"), .control)] })
        host.cancel()
        await #expect(throws: CancellationError.self) { try await host.value }
        try await rig.expectTornDown()
    }

    @Test func cancellationShutsDownAndRestores() async throws {
        let rig = try Rig()
        let host = rig.launch()
        #expect(await rig.probe.waitFor(\.started))
        #expect(rig.driver.isRawMode)
        host.cancel()
        await #expect(throws: CancellationError.self) { try await host.value }
        try await rig.expectTornDown()
        #expect(rig.driver.restore())
    }

    @Test func enterFailureRestoresTheSavedModeAndNeverStartsTheSession() async throws {
        let pty = try PtyPair()
        let before = try TerminalModeSnapshot(pty.ttyFD)
        let pipe = try TestPipe()
        // Raw mode succeeds on the tty, then writing the enter sequence to a read-only end fails.
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pipe.readEnd)
        let probe = SessionProbe()
        await #expect(throws: TerminalError.self) {
            try await TerminalHost.run(sessionFactory: { probe.makeSession(size: $0, sink: $1) }, driver: driver)
        }
        #expect(!probe.record.started)
        #expect(probe.record.shutdowns == 0)
        #expect(driver.isClosed)
        #expect(!driver.isRawMode)
        #expect(try TerminalModeSnapshot(pty.ttyFD) == before)
        #expect(driver.restore())
    }
}
