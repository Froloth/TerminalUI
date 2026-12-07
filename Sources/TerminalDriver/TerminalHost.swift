#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
public import TerminalUI

/// Runs a `TerminalRuntimeSession` on a real terminal, for standalone apps and embedded CLI commands.
///
/// `run` enters the driver, builds the session for the current size, starts it, and forwards input
/// batches until end of input, Ctrl-C (with `stopOnCtrlC`), or task cancellation. On every exit path,
/// including a thrown error, the session is shut down and then the driver is restored.
public enum TerminalHost {
    /// The size used when the terminal does not report one.
    public static let fallbackSize = TerminalSize(width: 80, height: 24)

    private static let controlC = KeyPress(key: .character("c"), modifiers: .control)

    /// Runs a session on `driver` until it ends.
    ///
    /// - Throws: The error of `driver.enter()`, or `CancellationError` when the task is cancelled.
    public static func run(
        sessionFactory: @Sendable (TerminalSize, any TerminalOutputSink) -> any TerminalRuntimeSession,
        driver: LiveTerminalDriver,
        stopOnCtrlC: Bool = true
    ) async throws {
        defer { driver.restore() }
        try driver.enter()
        let events = driver.events()
        let size = (try? driver.size()).flatMap { $0.area > 0 ? $0 : nil } ?? fallbackSize
        let session = sessionFactory(size, driver)
        defer { await session.shutdown() }
        await session.start()
        for await batch in events {
            let forwarded = stopOnCtrlC ? Array(batch.prefix { $0 != .key(controlC) }) : batch
            if !forwarded.isEmpty { await session.send(forwarded) }
            if forwarded.count < batch.count { return }
        }
        try Task.checkCancellation()
    }

    /// Runs a session on standard input and standard output.
    public static func run(
        options: TerminalDriverOptions = .default,
        stopOnCtrlC: Bool = true,
        sessionFactory: @Sendable (TerminalSize, any TerminalOutputSink) -> any TerminalRuntimeSession
    ) async throws {
        let driver = try LiveTerminalDriver(inputFD: STDIN_FILENO, outputFD: STDOUT_FILENO, options: options)
        try await run(sessionFactory: sessionFactory, driver: driver, stopOnCtrlC: stopOnCtrlC)
    }
}
