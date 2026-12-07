#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A pseudo-terminal from `openpty`: `ttyFD` is what a program uses as its terminal and `primaryFD` is
/// the side a terminal emulator holds. Tests run a `LiveTerminalDriver` on `ttyFD` without a screen.
public final class PtyPair: Sendable {
    /// The emulator side. Bytes written here arrive at `ttyFD` as keyboard input.
    public let primaryFD: CInt
    /// The terminal side.
    public let ttyFD: CInt

    /// Opens a pseudo-terminal of the given size.
    public init(cols: Int = 80, rows: Int = 24) throws(TerminalError) {
        var primary: CInt = -1
        var tty: CInt = -1
        var window = Self.window(cols: cols, rows: rows)
        guard openpty(&primary, &tty, nil, nil, &window) == 0 else { throw .last("openpty") }
        primaryFD = primary
        ttyFD = tty
        // Fully initialized: a throw from here on runs `deinit`, which closes both descriptors.
        try Descriptor.setCloseOnExec(primary)
        try Descriptor.setCloseOnExec(tty)
    }

    deinit {
        close()
    }

    /// Sets the window size with `TIOCSWINSZ`.
    ///
    /// The kernel signals the change only to the foreground process group of the terminal. A process that
    /// merely holds the descriptors is not in it, so with `notify` this process is sent `SIGWINCH` itself
    /// and a driver on `ttyFD` reports the new size.
    public func setWindowSize(cols: Int, rows: Int, notify: Bool = true) throws(TerminalError) {
        var window = Self.window(cols: cols, rows: rows)
        guard ioctl(primaryFD, UInt(TIOCSWINSZ), &window) == 0 else { throw .last("ioctl(TIOCSWINSZ)") }
        if notify { _ = kill(getpid(), SIGWINCH) }
    }

    /// Types `bytes` into the terminal.
    public func writePrimary(_ bytes: [UInt8]) throws(TerminalError) {
        try Descriptor.writeAll(primaryFD, bytes)
    }

    /// Returns what the terminal side wrote, waiting up to `timeoutMs` for the first byte. Returns an
    /// empty array when nothing came.
    public func readPrimary(timeoutMs: Int32, limit: Int = 65_536) throws(TerminalError) -> [UInt8] {
        var target = pollfd(fd: primaryFD, events: Int16(POLLIN), revents: 0)
        var ready: CInt
        repeat {
            ready = poll(&target, 1, timeoutMs)
        } while ready < 0 && errno == EINTR
        guard ready >= 0 else { throw .last("poll") }
        guard ready > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: max(1, limit))
        let count = Descriptor.readSome(primaryFD, into: &buffer)
        // A closed terminal side reads as EIO on some systems and as end of file on others.
        return count > 0 ? Array(buffer[..<count]) : []
    }

    /// Returns what is available now without waiting.
    public func readPrimaryNonBlocking(limit: Int = 65_536) throws(TerminalError) -> [UInt8] {
        try readPrimary(timeoutMs: 0, limit: limit)
    }

    private func close() {
        Descriptor.closeQuietly(ttyFD)
        Descriptor.closeQuietly(primaryFD)
    }

    private static func window(cols: Int, rows: Int) -> winsize {
        winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
    }
}
