import TerminalDriver
import TerminalUI
import Testing

@Suite("LiveTerminalDriver on a real pty", .timeLimit(.minutes(1)))
struct LiveTerminalDriverTests {
    @Test func pollSleepsWithoutTimeoutUnlessBytesArePending() {
        let options = TerminalDriverOptions.default
        #expect(options.escapeTimeoutMs == 30)
        #expect(options.pollTimeout(hasPendingBytes: false) == -1)
        #expect(options.pollTimeout(hasPendingBytes: true) == 30)
    }

    @Test func standaloneEscapeArrivesAfterTimeoutAndArrowIsNeverSplit() async throws {
        let pty = try PtyPair()
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD, options: .rawOnly)
        try driver.enter()
        defer { driver.restore() }
        let collector = EventCollector(driver.events())

        let sent = ContinuousClock.now
        try pty.writePrimary([0x1B])
        #expect(await collector.waitForEvents(count: 1))
        let escape = try #require(collector.arrivals.first)
        #expect(escape.events == [key(.escape)])
        let latency = escape.instant - sent
        #expect(latency < .milliseconds(300), "Esc took \(latency)")
        // It came from the poll timeout, not from a later byte.
        #expect(latency >= .milliseconds(20), "Esc took \(latency)")

        try pty.writePrimary([0x1B, UInt8(ascii: "["), UInt8(ascii: "A")])
        #expect(await collector.waitForEvents(count: 2))
        try await Task.sleep(for: .milliseconds(100))
        #expect(collector.events == [key(.escape), key(.upArrow)])
    }

    @Test func rawModeIsEnteredOnceAndRestoredExactlyOnce() async throws {
        let pty = try PtyPair()
        let before = try TerminalModeSnapshot(pty.ttyFD)
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD)
        #expect(driver.isTerminal)
        #expect(!driver.isRawMode)
        try driver.enter()
        try driver.enter()
        #expect(driver.isRawMode)
        let options = TerminalDriverOptions.default
        #expect(try await pty.readPrimary(until: options.enterSequence) == options.enterSequence)

        let frame = bytes("\u{1B}[?2026h\u{1B}[1;1Hframe\u{1B}[?2026l")
        try await driver.writeFrame(frame)
        #expect(try await pty.readPrimary(until: frame) == frame)

        #expect(driver.restore())
        #expect(!driver.isRawMode)
        #expect(try TerminalModeSnapshot(pty.ttyFD) == before)
        #expect(try await pty.readPrimary(until: options.exitSequence) == options.exitSequence)
        #expect(options.exitSequence == bytes(
            "\u{1B}[?2026l\u{1B}[0m\u{1B}[?1004l\u{1B}[?2004l"
                + "\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[?25h\u{1B}[?1049l"
        ))

        // Restoring again changes nothing and writes nothing; a closed driver refuses work.
        #expect(driver.restore())
        try await Task.sleep(for: .milliseconds(50))
        #expect(try pty.readPrimaryNonBlocking().isEmpty)
        #expect(driver.isClosed)
        #expect(throws: TerminalError.self) { try driver.enter() }
        await #expect(throws: TerminalError.self) { try await driver.writeFrame(frame) }
        #expect(!driver.isRawMode)
    }

    @Test func sizeComesFromTheTerminalAndResizeIsReportedOnce() async throws {
        let pty = try PtyPair(cols: 132, rows: 43)
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD, options: .rawOnly)
        try driver.enter()
        defer { driver.restore() }
        #expect(try driver.size() == TerminalSize(width: 132, height: 43))
        let collector = EventCollector(driver.events())

        try pty.setWindowSize(cols: 100, rows: 30)
        #expect(await collector.waitForEvents(count: 1))
        // The same size again is no change: the next event is the key typed after it.
        try pty.setWindowSize(cols: 100, rows: 30)
        try await Task.sleep(for: .milliseconds(50))
        try pty.writePrimary(bytes("k"))
        #expect(await collector.waitForEvents(count: 2))
        #expect(collector.events == [.resize(TerminalSize(width: 100, height: 30)), key(.character("k"))])
        #expect(try driver.size() == TerminalSize(width: 100, height: 30))
    }

    @Test func restoreEndsTheEventStreamAndThereIsOneReader() async throws {
        let pty = try PtyPair()
        let driver = try LiveTerminalDriver(inputFD: pty.ttyFD, outputFD: pty.ttyFD, options: .rawOnly)
        try driver.enter()
        var events = driver.events().makeAsyncIterator()
        var second = driver.events().makeAsyncIterator()
        #expect(await second.next() == nil)
        driver.restore()
        #expect(await events.next() == nil)
    }

    @Test func nonTerminalInputCannotEnterRawMode() throws {
        let pipe = try TestPipe()
        let driver = try LiveTerminalDriver(inputFD: pipe.readEnd, outputFD: pipe.writeEnd)
        #expect(!driver.isTerminal)
        #expect(throws: TerminalError.self) { try driver.enter() }
        #expect(throws: TerminalError.self) { try driver.size() }
        #expect(driver.restore())
    }
}
