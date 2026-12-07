#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Dispatch
import Foundation
import Synchronization
public import TerminalUI

/// A real terminal: raw mode, mode sequences, size, decoded input events, and frame output.
///
/// Nothing happens implicitly. `enter()` saves the current `termios`, switches to raw mode, and writes
/// `options.enterSequence`. `restore()` writes `options.exitSequence`, puts the saved `termios` back,
/// and stops the reader; it is idempotent and safe to call from every exit path. After `restore()`
/// the driver is closed: frames are refused and it cannot be entered again.
///
/// The driver does not own `inputFD` or `outputFD` and never closes them.
public final class LiveTerminalDriver: TerminalOutputSink, Sendable {
    private struct State {
        var savedAttributes: termios?
        var wroteEnterSequence = false
        var isClosed = false
        var isReading = false
    }

    public let inputFD: CInt
    public let outputFD: CInt
    public let options: TerminalDriverOptions

    /// A byte here stops the reader thread.
    private let stopPipe: Descriptor.Pipe
    private let state = Mutex(State())
    /// Serializes frame writes and the exit sequence in call order.
    private let writeQueue = DispatchQueue(label: "TerminalDriver.output")

    public init(inputFD: CInt, outputFD: CInt, options: TerminalDriverOptions = .default) throws(TerminalError) {
        self.inputFD = inputFD
        self.outputFD = outputFD
        self.options = options
        stopPipe = try Descriptor.makePipe(nonBlocking: true)
    }

    /// A driver on standard input and standard output.
    public convenience init(options: TerminalDriverOptions = .default) throws(TerminalError) {
        try self.init(inputFD: STDIN_FILENO, outputFD: STDOUT_FILENO, options: options)
    }

    deinit {
        // The reader thread holds the driver, so it has ended and nobody uses the pipe.
        Descriptor.closeQuietly(stopPipe.readEnd)
        Descriptor.closeQuietly(stopPipe.writeEnd)
    }

    /// True when the input descriptor is a terminal.
    public var isTerminal: Bool { isatty(inputFD) == 1 }

    /// True when the input terminal neither echoes nor waits for whole lines.
    public var isRawMode: Bool {
        var attributes = termios()
        guard tcgetattr(inputFD, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ICANON | ECHO) == 0
    }

    /// True once `restore()` ran.
    public var isClosed: Bool { state.withLock(\.isClosed) }

    /// The size in cells from `TIOCGWINSZ` on the output, or on the input when the output is no terminal.
    public func size() throws(TerminalError) -> TerminalSize {
        var window = winsize()
        let found = ioctl(outputFD, UInt(TIOCGWINSZ), &window) == 0
            || ioctl(inputFD, UInt(TIOCGWINSZ), &window) == 0
        guard found else { throw .last("ioctl(TIOCGWINSZ)") }
        return TerminalSize(width: Int(window.ws_col), height: Int(window.ws_row))
    }

    /// Saves the current mode, enters raw mode, and writes `options.enterSequence`. Calling it again
    /// does nothing. On failure the terminal is left as it was found.
    public func enter() throws(TerminalError) {
        let alreadyEntered = try state.withLock { state throws(TerminalError) -> Bool in
            guard !state.isClosed else { throw .closed("enter") }
            return state.savedAttributes != nil
        }
        guard !alreadyEntered else { return }
        var current = termios()
        guard tcgetattr(inputFD, &current) == 0 else { throw .last("tcgetattr") }
        var raw = current
        cfmakeraw(&raw)
        guard tcsetattr(inputFD, TCSANOW, &raw) == 0 else { throw .last("tcsetattr") }
        state.withLock { $0.savedAttributes = current }
        if let failure = writeInOrder(options.enterSequence) {
            restore()
            throw failure
        }
        state.withLock { $0.wroteEnterSequence = true }
    }

    /// Signals the input reader loop to finish cleanly without closing the terminal descriptor.
    public func stopInput() {
        Descriptor.signal(stopPipe.writeEnd)
    }

    /// Writes `options.exitSequence` if `enter()` wrote the enter sequence, puts back the saved
    /// `termios`, and stops the reader. Only the first call does anything; later calls return true.
    /// Returns false when the terminal refused the saved mode.
    @discardableResult
    public func restore() -> Bool {
        let taken = state.withLock { state -> State? in
            guard !state.isClosed else { return nil }
            let snapshot = state
            state.isClosed = true
            state.savedAttributes = nil
            return snapshot
        }
        guard let taken else { return true }
        Descriptor.signal(stopPipe.writeEnd)
        if taken.wroteEnterSequence {
            _ = writeInOrder(options.exitSequence)
        }
        guard var attributes = taken.savedAttributes else { return true }
        return tcsetattr(inputFD, TCSANOW, &attributes) == 0
    }

    /// Writes one frame. Frames are written whole and in call order.
    public func writeFrame(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            writeQueue.async { [self] in
                guard !isClosed else {
                    continuation.resume(throwing: TerminalError.closed("writeFrame"))
                    return
                }
                do {
                    try Descriptor.writeAll(outputFD, bytes)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Writes on the output queue, after every frame queued before. Returns the failure, if any.
    private func writeInOrder(_ bytes: [UInt8]) -> TerminalError? {
        writeQueue.sync {
            do throws(TerminalError) {
                try Descriptor.writeAll(outputFD, bytes)
                return nil
            } catch {
                return error
            }
        }
    }

    /// Decoded input from now until end of input, `restore()`, or the consumer stops listening:
    /// one batch per read, with `.resize` batches on `SIGWINCH`. A driver has one reader; a second
    /// stream, or a stream asked for after `restore()`, ends at once.
    public func events() -> AsyncStream<[TerminalEvent]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [TerminalEvent].self)
        let starts = state.withLock { state -> Bool in
            guard !state.isClosed, !state.isReading else { return false }
            state.isReading = true
            return true
        }
        guard starts else {
            continuation.finish()
            return stream
        }
        continuation.onTermination = { [stopPipe] _ in Descriptor.signal(stopPipe.writeEnd) }
        // Subscribed before the thread starts so a resize right after this call is not missed.
        let subscription = WindowChangeSignal.subscribe()
        let reader = InputReader(
            inputFD: inputFD, stopFD: stopPipe.readEnd, resize: subscription, options: options,
            continuation: continuation, currentSize: { [self] in try? size() },
            lastSize: try? size(), parser: TerminalInputParser(maxPasteBytes: options.maxPasteBytes)
        )
        Thread.detachNewThread {
            var running = reader
            running.run()
            subscription.map(WindowChangeSignal.unsubscribe)
        }
        return stream
    }
}
