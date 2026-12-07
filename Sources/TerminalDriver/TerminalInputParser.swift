public import TerminalUI

/// Turns the bytes a raw-mode terminal sends into `TerminalEvent`s.
///
/// The parser is a pure value that does no I/O. Bytes may arrive in chunks cut anywhere: a sequence or
/// UTF-8 character split by the end of a chunk waits for the next one. A lone `ESC` is both the Escape
/// key and the start of every sequence, so a trailing `ESC` waits too; `hasPendingBytes` reports this
/// and `flush()` resolves it once no more bytes arrive in time.
///
/// Bracketed paste (`CSI 200 ~` ... `CSI 201 ~`) is collected into one `.paste` event. The payload is
/// capped at `maxPasteBytes`, and C0/C1 control characters other than newline and tab are removed.
public struct TerminalInputParser: Sendable {
    /// Default cap on one bracketed paste payload: 1 MiB.
    public static let defaultMaxPasteBytes = 1 << 20

    /// `TerminalUI.KeyEquivalent` has no Insert case. Insert is reported as this character, the value
    /// AppKit uses for `NSInsertFunctionKey`.
    public static let insertKeyCharacter: Character = "\u{F727}"

    static let escape: UInt8 = 0x1B
    /// An unfinished control sequence longer than this is dropped instead of buffered.
    static let maxSequenceLength = 64

    enum Step {
        /// The bytes at the start of the buffer are not a whole sequence yet.
        case incomplete
        case consumed(Int, [TerminalEvent])
        case beginPaste(Int)
    }

    /// The largest paste payload kept, in bytes. Further pasted bytes are dropped.
    public let maxPasteBytes: Int

    private(set) var buffer: [UInt8] = []
    private var paste: PasteAccumulator?

    public init(maxPasteBytes: Int = Self.defaultMaxPasteBytes) {
        self.maxPasteBytes = max(0, maxPasteBytes)
    }

    /// True while an unfinished sequence is held back and `flush()` would resolve it. False during a
    /// bracketed paste, which only ends with its terminator.
    public var hasPendingBytes: Bool { paste == nil && !buffer.isEmpty }

    /// True between `CSI 200 ~` and `CSI 201 ~`.
    public var isReceivingPaste: Bool { paste != nil }

    public mutating func feed(_ bytes: some Sequence<UInt8>) -> [TerminalEvent] {
        buffer.append(contentsOf: bytes)
        var events: [TerminalEvent] = []
        var start = 0
        scan: while start < buffer.count {
            if paste != nil {
                start += consumePaste(buffer[start...], into: &events)
                continue
            }
            switch step(at: start) {
            case .incomplete:
                break scan
            case let .consumed(count, decoded):
                events += decoded
                start += count
            case let .beginPaste(count):
                paste = PasteAccumulator(limit: maxPasteBytes)
                start += count
            }
        }
        buffer.removeFirst(start)
        return events
    }

    /// Resolves held-back bytes when no more are coming: a pending `ESC` becomes the Escape key and the
    /// bytes after it are decoded on their own. An unfinished UTF-8 character becomes U+FFFD.
    /// A bracketed paste in progress is left untouched.
    public mutating func flush() -> [TerminalEvent] {
        guard paste == nil, let first = buffer.first else { return [] }
        let rest = buffer.dropFirst()
        buffer = []
        guard first == Self.escape else {
            // Only an unfinished UTF-8 character can be pending without a leading ESC.
            return [.key(KeyPress(key: .character("\u{FFFD}")))]
        }
        return [.key(KeyPress(key: .escape))] + feed(rest) + flush()
    }

    private mutating func consumePaste(_ bytes: ArraySlice<UInt8>, into events: inout [TerminalEvent]) -> Int {
        guard var active = paste else { return 0 }
        let progress = active.consume(bytes)
        if progress.isComplete {
            events.append(.paste(active.text()))
            paste = nil
        } else {
            paste = active
        }
        return progress.count
    }

    private func step(at start: Int) -> Step {
        let byte = buffer[start]
        if byte == Self.escape { return escapeSequence(at: start) }
        if byte >= 0x20, byte != 0x7F { return text(at: start) }
        return .consumed(1, [.key(Self.controlKey(byte))])
    }

    /// A run of printable characters. A UTF-8 character cut by the end of the buffer stays pending.
    private func text(at start: Int) -> Step {
        var end = start
        while end < buffer.count, buffer[end] >= 0x20, buffer[end] != 0x7F {
            guard let length = utf8Length(at: end) else { break }
            end += length
        }
        guard end > start else { return .incomplete }
        return .consumed(end - start, Self.characterEvents(buffer[start..<end]))
    }

    /// The length of the UTF-8 character at `index`, 1 for an invalid byte, or nil when cut short.
    private func utf8Length(at index: Int) -> Int? {
        let expected = Self.sequenceLength(buffer[index])
        for offset in 1..<expected {
            guard index + offset < buffer.count else { return nil }
            guard (0x80...0xBF).contains(buffer[index + offset]) else { return 1 }
        }
        return expected
    }

    private static func sequenceLength(_ lead: UInt8) -> Int {
        switch lead {
        case 0xC2...0xDF: 2
        case 0xE0...0xEF: 3
        case 0xF0...0xF4: 4
        default: 1
        }
    }

    /// Decodes UTF-8; invalid bytes become U+FFFD so nothing typed is silently lost.
    static func characterEvents(_ bytes: ArraySlice<UInt8>) -> [TerminalEvent] {
        LossyUTF8.string(bytes).map { character in
            .key(KeyPress(key: character == " " ? .space : .character(character)))
        }
    }

    static func controlKey(_ byte: UInt8) -> KeyPress {
        switch byte {
        case 0x0D, 0x0A:
            KeyPress(key: .return)
        case 0x09:
            KeyPress(key: .tab)
        case 0x08, 0x7F:
            KeyPress(key: .delete)
        case 0x00:
            KeyPress(key: .space, modifiers: .control)
        case 0x01...0x1A:
            KeyPress(key: .character(Character(Unicode.Scalar(byte + 0x60))), modifiers: .control)
        default:
            // 0x1C...0x1F: Ctrl with `\ ] ^ _`.
            KeyPress(key: .character(Character(Unicode.Scalar(byte + 0x40))), modifiers: .control)
        }
    }
}
