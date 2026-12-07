#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Synchronization
import TerminalDriver
import TerminalUI

func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> TerminalEvent {
    .key(KeyPress(key: key, modifiers: modifiers))
}

func characters(_ text: String) -> [TerminalEvent] {
    text.map { key($0 == " " ? .space : .character($0)) }
}

/// Polls `condition` every 2 ms until it holds or `timeout` passes.
func eventually(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}

/// The `termios` flags of a descriptor, to prove a mode was put back exactly.
///
/// `PENDIN` is masked out: BSD kernels set it themselves when `ICANON` is turned back on, to mark input
/// for reprocessing. It is kernel status, not part of the mode a program saves and restores.
struct TerminalModeSnapshot: Equatable {
    var input: UInt
    var output: UInt
    var control: UInt
    var local: UInt

    init(_ descriptor: CInt) throws {
        var attributes = termios()
        guard tcgetattr(descriptor, &attributes) == 0 else {
            throw TerminalError(operation: "tcgetattr", code: errno)
        }
        input = UInt(attributes.c_iflag)
        output = UInt(attributes.c_oflag)
        control = UInt(attributes.c_cflag)
        local = UInt(attributes.c_lflag & ~tcflag_t(PENDIN))
    }
}

/// A plain pipe whose ends close when the value is dropped.
final class TestPipe: Sendable {
    let readEnd: CInt
    let writeEnd: CInt

    init() throws {
        var ends: [CInt] = [-1, -1]
        guard pipe(&ends) == 0 else { throw TerminalError(operation: "pipe", code: errno) }
        readEnd = ends[0]
        writeEnd = ends[1]
    }

    deinit {
        close(readEnd)
        close(writeEnd)
    }
}

extension PtyPair {
    /// Reads what the terminal side wrote until `needle` appears or `timeout` passes.
    func readPrimary(until needle: [UInt8], timeout: Duration = .seconds(5)) async throws -> [UInt8] {
        var received: [UInt8] = []
        let deadline = ContinuousClock.now + timeout
        while !received.contains(needle), ContinuousClock.now < deadline {
            let chunk = try readPrimaryNonBlocking()
            if chunk.isEmpty {
                try? await Task.sleep(for: .milliseconds(2))
            } else {
                received += chunk
            }
        }
        if !received.contains(needle) {
            received += try readPrimaryNonBlocking()
        }
        return received
    }
}

/// Collects event batches from a driver, with the time each batch arrived.
final class EventCollector: Sendable {
    struct Arrival: Sendable {
        var events: [TerminalEvent]
        var instant: ContinuousClock.Instant
    }

    private let state = Mutex<[Arrival]>([])

    init(_ stream: AsyncStream<[TerminalEvent]>) {
        Task { [self] in
            for await batch in stream {
                let arrival = Arrival(events: batch, instant: .now)
                state.withLock { $0.append(arrival) }
            }
        }
    }

    var arrivals: [Arrival] { state.withLock { $0 } }
    var events: [TerminalEvent] { arrivals.flatMap(\.events) }

    func waitForEvents(count: Int) async -> Bool {
        await eventually { events.count >= count }
    }
}
