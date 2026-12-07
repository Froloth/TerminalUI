#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import TerminalUI

/// The loop of the reader thread: sleeps in `poll` over the input, the resize self-pipe, and the stop
/// pipe, and yields one batch of events per read.
///
/// While nothing is pending, `poll` waits without a timeout, so an idle terminal costs no wake-ups.
/// Only while the parser holds a lone `ESC` or an unfinished sequence does `poll` wait
/// `escapeTimeoutMs`; when that passes with no new byte, `flush()` turns the `ESC` into the Escape key.
struct InputReader: Sendable {
    let inputFD: CInt
    let stopFD: CInt
    let resize: WindowChangeSignal.Subscription?
    let options: TerminalDriverOptions
    let continuation: AsyncStream<[TerminalEvent]>.Continuation
    let currentSize: @Sendable () -> TerminalSize?
    var lastSize: TerminalSize?
    var parser: TerminalInputParser

    private enum Index {
        static let input = 0
        static let stop = 1
        static let resize = 2
    }

    mutating func run() {
        var descriptors = [inputFD, stopFD, resize?.readEnd ?? -1].map { descriptor in
            pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let timeout = options.pollTimeout(hasPendingBytes: parser.hasPendingBytes)
            let ready = poll(&descriptors, nfds_t(descriptors.count), timeout)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 {
                emit(parser.flush())
                continue
            }
            if descriptors[Index.stop].revents != 0 { break }
            if descriptors[Index.resize].revents != 0 { reportResize() }
            if descriptors[Index.input].revents != 0, !readInput(into: &buffer) { break }
        }
        emit(parser.flush())
        continuation.finish()
    }

    /// Reads and decodes one chunk. Returns false at end of file or on a read error.
    private mutating func readInput(into buffer: inout [UInt8]) -> Bool {
        let count = Descriptor.readSome(inputFD, into: &buffer)
        if count > 0 {
            emit(parser.feed(buffer[..<count]))
            return true
        }
        return count < 0 && errno == EAGAIN
    }

    private mutating func reportResize() {
        guard let resize else { return }
        Descriptor.drain(resize.readEnd)
        guard let size = currentSize(), size != lastSize else { return }
        lastSize = size
        emit([.resize(size)])
    }

    private func emit(_ events: [TerminalEvent]) {
        guard !events.isEmpty else { return }
        continuation.yield(events)
    }
}
