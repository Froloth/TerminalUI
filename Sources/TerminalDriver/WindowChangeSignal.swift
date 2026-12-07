#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Synchronization

/// Delivers `SIGWINCH` to reader threads through self-pipes, the only thing a signal handler may safely do.
///
/// The pipe of a slot is created once and never closed, so the handler can never write to a descriptor
/// that was closed and reused for something else.
enum WindowChangeSignal {
    struct Subscription: Sendable {
        var slot: Int
        var readEnd: CInt
    }

    private final class Slot: Sendable {
        let isActive = Atomic<Bool>(false)
        let readEnd = Atomic<CInt>(-1)
        let writeEnd = Atomic<CInt>(-1)
    }

    /// Readers beyond this many at once get no resize events.
    private static let slots: [Slot] = (0..<16).map { _ in Slot() }
    private static let isInstalled = Mutex(false)

    static func subscribe() -> Subscription? {
        for (index, slot) in slots.enumerated() {
            let claimed = slot.isActive.compareExchange(
                expected: false, desired: true, ordering: .sequentiallyConsistent
            )
            guard claimed.exchanged else { continue }
            guard prepare(slot) else {
                slot.isActive.store(false, ordering: .sequentiallyConsistent)
                return nil
            }
            let subscription = Subscription(slot: index, readEnd: slot.readEnd.load(ordering: .sequentiallyConsistent))
            Descriptor.drain(subscription.readEnd)
            install()
            return subscription
        }
        return nil
    }

    static func unsubscribe(_ subscription: Subscription) {
        slots[subscription.slot].isActive.store(false, ordering: .sequentiallyConsistent)
    }

    private static func prepare(_ slot: Slot) -> Bool {
        guard slot.readEnd.load(ordering: .sequentiallyConsistent) < 0 else { return true }
        guard let pipe = try? Descriptor.makePipe(nonBlocking: true) else { return false }
        slot.writeEnd.store(pipe.writeEnd, ordering: .sequentiallyConsistent)
        slot.readEnd.store(pipe.readEnd, ordering: .sequentiallyConsistent)
        return true
    }

    private static func install() {
        isInstalled.withLock { installed in
            guard !installed else { return }
            installed = true
            _ = signal(SIGWINCH) { _ in Self.notify() }
        }
    }

    /// Runs in the signal handler: atomic loads and `write` only.
    private static func notify() {
        let saved = errno
        for slot in slots where slot.isActive.load(ordering: .relaxed) {
            let descriptor = slot.writeEnd.load(ordering: .relaxed)
            if descriptor >= 0 { Descriptor.signal(descriptor) }
        }
        errno = saved
    }
}
