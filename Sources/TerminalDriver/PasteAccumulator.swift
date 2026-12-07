/// Collects one bracketed paste until its `CSI 201 ~` terminator, keeping at most `limit` bytes.
struct PasteAccumulator: Sendable {
    struct Progress {
        var count: Int
        var isComplete: Bool
    }

    private static let terminator = Array("\u{1B}[201~".utf8)

    let limit: Int
    private var payload: [UInt8] = []
    /// How many leading bytes of the terminator were seen last.
    private var matched = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// Takes bytes until the terminator completes. Bytes after the terminator are not consumed.
    mutating func consume(_ bytes: ArraySlice<UInt8>) -> Progress {
        for (offset, byte) in zip(0..., bytes) {
            if byte == Self.terminator[matched] {
                matched += 1
                if matched == Self.terminator.count {
                    return Progress(count: offset + 1, isComplete: true)
                }
                continue
            }
            if matched > 0 {
                // A false start: the bytes seen so far were payload. The terminator holds ESC only at
                // its start, so the current byte can only begin a new match.
                append(Self.terminator[..<matched])
                matched = byte == Self.terminator[0] ? 1 : 0
                if matched == 1 { continue }
            }
            append(CollectionOfOne(byte))
        }
        return Progress(count: bytes.count, isComplete: false)
    }

    /// The payload as text: invalid UTF-8 becomes U+FFFD, `\r\n` and `\r` become `\n`, and every
    /// other C0 or C1 control character except tab is removed, so a paste cannot inject sequences.
    func text() -> String {
        var scalars = String.UnicodeScalarView()
        var afterCarriageReturn = false
        for scalar in LossyUTF8.string(payload).unicodeScalars {
            defer { afterCarriageReturn = scalar == "\r" }
            switch scalar.value {
            case 0x0D:
                scalars.append("\n")
            case 0x0A where afterCarriageReturn:
                continue
            case 0x09, 0x0A:
                scalars.append(scalar)
            case 0x00...0x1F, 0x7F...0x9F:
                continue
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    private mutating func append(_ bytes: some Collection<UInt8>) {
        let room = max(0, limit - payload.count)
        payload.append(contentsOf: bytes.prefix(room))
    }
}
