#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// `EINTR`-safe helpers around raw file descriptors.
enum Descriptor {
    struct Pipe: Sendable {
        var readEnd: CInt
        var writeEnd: CInt
    }

    /// Opens a close-on-exec pipe. With `nonBlocking`, both ends never block.
    static func makePipe(nonBlocking: Bool = false) throws(TerminalError) -> Pipe {
        var ends: [CInt] = [-1, -1]
        guard pipe(&ends) == 0 else { throw .last("pipe") }
        let made = Pipe(readEnd: ends[0], writeEnd: ends[1])
        do throws(TerminalError) {
            for descriptor in ends {
                try setCloseOnExec(descriptor)
                if nonBlocking { try setNonBlocking(descriptor) }
            }
        } catch {
            closeQuietly(made.readEnd)
            closeQuietly(made.writeEnd)
            throw error
        }
        return made
    }

    static func setNonBlocking(_ descriptor: CInt) throws(TerminalError) {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw .last("fcntl(O_NONBLOCK)")
        }
    }

    static func setCloseOnExec(_ descriptor: CInt) throws(TerminalError) {
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else { throw .last("fcntl(FD_CLOEXEC)") }
    }

    static func closeQuietly(_ descriptor: CInt) {
        guard descriptor >= 0 else { return }
        _ = close(descriptor)
    }

    /// Reads at most `buffer.count` bytes, retrying on `EINTR`. Returns the count, 0 at end of file,
    /// or -1 with `errno` set.
    static func readSome(_ descriptor: CInt, into buffer: inout [UInt8]) -> Int {
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                read(descriptor, raw.baseAddress, raw.count)
            }
            if count < 0, errno == EINTR { continue }
            return count
        }
    }

    /// Writes every byte, retrying on `EINTR` and waiting for `POLLOUT` on `EAGAIN`.
    static func writeAll(_ descriptor: CInt, _ bytes: [UInt8]) throws(TerminalError) {
        var sent = 0
        while sent < bytes.count {
            let count = bytes.withUnsafeBytes { raw in
                write(descriptor, raw.baseAddress.map { $0 + sent }, raw.count - sent)
            }
            if count >= 0 {
                sent += count
                continue
            }
            switch errno {
            case EINTR:
                continue
            case EAGAIN:
                try waitWritable(descriptor)
            default:
                throw .last("write")
            }
        }
    }

    /// Writes one wake-up byte. Never blocks on a non-blocking pipe and is async-signal-safe.
    static func signal(_ descriptor: CInt, _ token: UInt8 = 1) {
        var byte = token
        _ = write(descriptor, &byte, 1)
    }

    /// Empties a non-blocking pipe so several wake-ups count as one.
    static func drain(_ descriptor: CInt) {
        var buffer = [UInt8](repeating: 0, count: 64)
        while readSome(descriptor, into: &buffer) > 0 {}
    }

    private static func waitWritable(_ descriptor: CInt) throws(TerminalError) {
        var target = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        while poll(&target, 1, -1) < 0 {
            guard errno == EINTR else { throw .last("poll(POLLOUT)") }
        }
    }
}
