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
        // `defer` cannot await before Swift 6.3, so every exit path shuts the session down explicitly. The
        // shutdown finishes before the `defer` above restores the driver.
        do {
            try await pump(events, into: session, stopOnCtrlC: stopOnCtrlC)
        } catch {
            await session.shutdown()
            throw error
        }
        await session.shutdown()
    }

    /// Starts `session` and forwards input until end of input or Ctrl-C (with `stopOnCtrlC`).
    ///
    /// - Throws: `CancellationError` when the task is cancelled.
    private static func pump(
        _ events: AsyncStream<[TerminalEvent]>,
        into session: any TerminalRuntimeSession,
        stopOnCtrlC: Bool
    ) async throws {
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

    /// Runs a declarative `View` on `driver`, wiring `@Environment(\.exitTerminal)` to end input cleanly.
    public static func run<Content: View>(
        rootView: Content,
        driver: LiveTerminalDriver,
        clock: any Clock<Duration> = ContinuousClock(),
        stopOnCtrlC: Bool = true
    ) async throws {
        let graphics = driver.options.graphicsProtocol ?? TerminalCapabilities.detectGraphics()
        let hosted = rootView
            .environment(\.exitTerminal, ExitTerminalAction {
                driver.stopInput()
            })
            .environment(\.terminalGraphics, graphics)
        try await run(
            sessionFactory: { size, sink in
                TerminalSession.make(rootView: hosted, initialSize: size, output: sink, clock: clock)
            },
            driver: driver,
            stopOnCtrlC: stopOnCtrlC
        )
    }

    /// Runs a declarative `View` on standard input and standard output.
    public static func run<Content: View>(
        rootView: Content,
        options: TerminalDriverOptions = .default,
        stopOnCtrlC: Bool = true
    ) async throws {
        let driver = try LiveTerminalDriver(inputFD: STDIN_FILENO, outputFD: STDOUT_FILENO, options: options)
        try await run(rootView: rootView, driver: driver, stopOnCtrlC: stopOnCtrlC)
    }
}

extension App {
    /// Runs the application's body scene on the standard terminal using `TerminalHost`.
    public static func main() async throws {
        let app = Self()
        let driver = try LiveTerminalDriver(inputFD: STDIN_FILENO, outputFD: STDOUT_FILENO, options: .default)
        try await TerminalHost.run(
            sessionFactory: { size, sink in
                TerminalSession.make(app: app, initialSize: size, output: sink)
            },
            driver: driver,
            stopOnCtrlC: true
        )
    }
}
