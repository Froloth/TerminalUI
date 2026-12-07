import Synchronization
import TerminalUI

/// Collects events from view callbacks, in order.
final class Recorder: Sendable {
    private let storage = Mutex<[String]>([])

    var events: [String] {
        storage.withLock { $0 }
    }

    func record(_ event: String) {
        storage.withLock { $0.append(event) }
    }

    func count(of event: String) -> Int {
        storage.withLock { events in events.count { $0 == event } }
    }

    func removeAll() {
        storage.withLock { $0.removeAll() }
    }
}

/// A value shared between a test and the views it renders.
final class Shared<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>

    init(_ value: Value) {
        self.storage = Mutex(value)
    }

    var value: Value {
        get { storage.withLock { $0 } }
        set { storage.withLock { $0 = newValue } }
    }
}

/// An output sink that holds every write until it is opened.
actor GatedSink: TerminalOutputSink {
    private(set) var frames: [[UInt8]] = []
    private(set) var startedWrites = 0
    private var isOpen = false
    private var blocked: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func writeFrame(_ bytes: [UInt8]) async {
        startedWrites += 1
        let waiting = watchers
        watchers = []
        for watcher in waiting {
            watcher.resume()
        }
        if !isOpen {
            await withCheckedContinuation { blocked.append($0) }
        }
        frames.append(bytes)
    }

    /// Returns when a write has reached the sink.
    func waitForWrite() async {
        while startedWrites == 0 {
            await withCheckedContinuation { watchers.append($0) }
        }
    }

    func open() {
        isOpen = true
        let waiting = blocked
        blocked = []
        for writer in waiting {
            writer.resume()
        }
    }
}

/// An output sink that fails a chosen number of writes and then records.
actor FailingSink: TerminalOutputSink {
    struct Failure: Error {}

    private(set) var frames: [[UInt8]] = []
    private var failuresLeft: Int

    init(failures: Int) {
        self.failuresLeft = failures
    }

    func writeFrame(_ bytes: [UInt8]) throws {
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw Failure()
        }
        frames.append(bytes)
    }
}

/// A deterministic random number generator (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

func cells(_ width: Int, _ height: Int) -> TerminalSize {
    TerminalSize(width: width, height: height)
}

/// Suspends until the task is cancelled, without using any processor time.
func suspendUntilCancelled() async {
    while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(3600))
    }
}

/// The node numbers a debug tree mentions.
func nodeNumbers(in tree: String) -> [UInt64] {
    tree.split(separator: "\n").compactMap { line in
        guard let hash = line.firstIndex(of: "#") else { return nil }
        let digits = line[line.index(after: hash)...].prefix(while: \.isNumber)
        return UInt64(digits)
    }
}

/// Fills all the space it is offered with one character.
struct Fill: View {
    let character: Character

    init(_ character: Character) {
        self.character = character
    }

    var body: some View {
        let glyph = character
        return Canvas { context, size in
            context.fill(TerminalRect(origin: .zero, size: size), character: glyph)
        }
    }
}

/// Holds asynchronous callers until it is opened, and tells how many are waiting.
actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        let waiting = watchers
        watchers = []
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            for watcher in waiting {
                watcher.resume()
            }
        }
    }

    /// Returns when at least `count` callers are held.
    func waitForWaiters(_ count: Int) async {
        while waiters.count < count, !isOpen {
            await withCheckedContinuation { watchers.append($0) }
        }
    }

    func open() {
        isOpen = true
        let held = waiters + watchers
        waiters = []
        watchers = []
        for continuation in held {
            continuation.resume()
        }
    }
}
