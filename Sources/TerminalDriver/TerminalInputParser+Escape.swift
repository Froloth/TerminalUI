import TerminalUI

extension TerminalInputParser {
    /// Keys named by the final byte of `CSI` (with optional `1;<modifier>` parameters).
    private static let csiFinalKeys: [UInt8: KeyEquivalent] = [
        UInt8(ascii: "A"): .upArrow, UInt8(ascii: "B"): .downArrow,
        UInt8(ascii: "C"): .rightArrow, UInt8(ascii: "D"): .leftArrow,
        UInt8(ascii: "H"): .home, UInt8(ascii: "F"): .end, UInt8(ascii: "Z"): .backtab,
        UInt8(ascii: "P"): .function(1), UInt8(ascii: "Q"): .function(2),
        UInt8(ascii: "R"): .function(3), UInt8(ascii: "S"): .function(4)
    ]

    /// Keys of the form `CSI <number> ~` or `CSI <number> ; <modifier> ~`.
    private static let csiNumberedKeys: [Int: KeyEquivalent] = [
        1: .home, 2: .character(insertKeyCharacter), 3: .deleteForward, 4: .end,
        5: .pageUp, 6: .pageDown, 7: .home, 8: .end,
        11: .function(1), 12: .function(2), 13: .function(3), 14: .function(4), 15: .function(5),
        17: .function(6), 18: .function(7), 19: .function(8), 20: .function(9), 21: .function(10),
        23: .function(11), 24: .function(12)
    ]

    /// Keys of the form `SS3 <final>`: cursor keys in application mode, F1-F4, and the keypad.
    private static let ss3Keys: [UInt8: KeyEquivalent] = [
        UInt8(ascii: "A"): .upArrow, UInt8(ascii: "B"): .downArrow,
        UInt8(ascii: "C"): .rightArrow, UInt8(ascii: "D"): .leftArrow,
        UInt8(ascii: "H"): .home, UInt8(ascii: "F"): .end,
        UInt8(ascii: "P"): .function(1), UInt8(ascii: "Q"): .function(2),
        UInt8(ascii: "R"): .function(3), UInt8(ascii: "S"): .function(4),
        UInt8(ascii: "M"): .return
    ].merging(keypadKeys) { first, _ in first }

    /// Application keypad (`ESC =`): `SS3 j`...`SS3 y` and `SS3 X`.
    private static let keypadKeys: [UInt8: KeyEquivalent] = Dictionary(
        uniqueKeysWithValues: zip(Array("jklmnopqrstuvwxyX".utf8), "*+,-./0123456789=").map { byte, character in
            (byte, KeyEquivalent.character(character))
        }
    )

    private static let pasteStart = Array("200".utf8)

    func escapeSequence(at start: Int) -> Step {
        guard start + 1 < buffer.count else { return .incomplete }
        let next = buffer[start + 1]
        switch next {
        case UInt8(ascii: "["):
            return controlSequence(at: start)
        case UInt8(ascii: "O"):
            return singleShift(at: start)
        case 0x20...0x7F:
            // Meta sends ESC before the key: Option with that key.
            return .consumed(2, [.key(Self.optionKey(next))])
        default:
            return .consumed(1, [.key(KeyPress(key: .escape))])
        }
    }

    private static func optionKey(_ byte: UInt8) -> KeyPress {
        var press = byte == 0x7F
            ? controlKey(byte)
            : KeyPress(key: byte == 0x20 ? .space : .character(Character(Unicode.Scalar(byte))))
        press.modifiers.insert(.option)
        return press
    }

    /// `ESC O <final>`. An unknown final means Option-O followed by that byte on its own.
    private func singleShift(at start: Int) -> Step {
        guard start + 2 < buffer.count else { return .incomplete }
        guard let key = Self.ss3Keys[buffer[start + 2]] else {
            return .consumed(2, [.key(Self.optionKey(UInt8(ascii: "O")))])
        }
        return .consumed(3, [.key(KeyPress(key: key))])
    }

    /// `ESC [`, parameter and intermediate bytes (0x20-0x3F), then one final byte (0x40-0x7E).
    private func controlSequence(at start: Int) -> Step {
        let bodyStart = start + 2
        var index = bodyStart
        while index < buffer.count, (0x20...0x3F).contains(buffer[index]) {
            index += 1
        }
        guard index < buffer.count else {
            return index - start > Self.maxSequenceLength ? .consumed(index - start, []) : .incomplete
        }
        let final = buffer[index]
        // A byte that cannot end a sequence aborts it; that byte is decoded again on its own.
        guard (0x40...0x7E).contains(final) else { return .consumed(index - start, []) }
        let count = index - start + 1
        let body = buffer[bodyStart..<index]
        if final == UInt8(ascii: "~"), body.elementsEqual(Self.pasteStart) {
            return .beginPaste(count)
        }
        return .consumed(count, Self.controlSequenceEvents(LossyUTF8.string(body), final: final))
    }

    private static func controlSequenceEvents(_ parameters: String, final: UInt8) -> [TerminalEvent] {
        if parameters.hasPrefix("<") {
            return SGRMouse.decode(parameters.dropFirst(), final: final).map { [.mouse($0)] } ?? []
        }
        if parameters.isEmpty, final == UInt8(ascii: "I") { return [.focusGained] }
        if parameters.isEmpty, final == UInt8(ascii: "O") { return [.focusLost] }
        let fields = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
        let key = final == UInt8(ascii: "~")
            ? csiNumberedKeys[fields.first.flatMap(\.self) ?? 0]
            : csiFinalKeys[final]
        guard let key else { return [] }
        let modifiers = xtermModifiers(fields.count > 1 ? fields[1] : nil)
        return [.key(KeyPress(key: key, modifiers: modifiers))]
    }

    /// The xterm modifier parameter: 1 + (Shift 1 | Alt 2 | Ctrl 4 | Meta 8).
    static func xtermModifiers(_ parameter: Int?) -> EventModifiers {
        guard let parameter, parameter > 1 else { return [] }
        let bits = parameter - 1
        var modifiers: EventModifiers = []
        if bits & 1 != 0 { modifiers.insert(.shift) }
        if bits & 2 != 0 { modifiers.insert(.option) }
        if bits & 4 != 0 { modifiers.insert(.control) }
        if bits & 8 != 0 { modifiers.insert(.command) }
        return modifiers
    }
}
