import TerminalUI

/// Decodes SGR-1006 mouse reports: `CSI < Cb ; Cx ; Cy M` (press or motion) and `... m` (release).
enum SGRMouse {
    private static let buttons: [MouseButton] = [.left, .middle, .right]

    /// Bit flags of `Cb`.
    private static let shiftBit = 4
    private static let metaBit = 8
    private static let controlBit = 16
    private static let motionBit = 32
    private static let wheelBit = 64
    private static let extraButtonBit = 128

    static func decode(_ parameters: Substring, final: UInt8) -> MouseEvent? {
        let fields = parameters.split(separator: ";").compactMap { Int($0) }
        guard fields.count == 3, fields[0] >= 0, fields[1] >= 1, fields[2] >= 1 else { return nil }
        let isPress = final == UInt8(ascii: "M")
        guard isPress || final == UInt8(ascii: "m") else { return nil }
        let code = fields[0]
        // Buttons 8-11 have no `MouseButton`.
        guard code & extraButtonBit == 0 else { return nil }
        let location = TerminalPoint(x: fields[1] - 1, y: fields[2] - 1)
        let held = modifiers(code)
        if code & wheelBit != 0 {
            return wheel(code, isPress: isPress, location: location, modifiers: held)
        }
        let low = code & 3
        let button: MouseButton? = low < buttons.count ? buttons[low] : nil
        let kind: MouseEvent.Kind
        if code & motionBit != 0 {
            kind = button == nil ? .move : .drag
        } else {
            kind = isPress ? .down : .up
        }
        return MouseEvent(kind: kind, button: button, location: location, modifiers: held)
    }

    /// Codes 64 and 65 are one wheel step up or down. Horizontal wheel codes (66, 67) are dropped.
    private static func wheel(
        _ code: Int, isPress: Bool, location: TerminalPoint, modifiers: EventModifiers
    ) -> MouseEvent? {
        let low = code & 3
        guard isPress, low < 2 else { return nil }
        return MouseEvent(
            kind: .scroll, button: low == 0 ? .wheelUp : .wheelDown, location: location, modifiers: modifiers
        )
    }

    private static func modifiers(_ code: Int) -> EventModifiers {
        var modifiers: EventModifiers = []
        if code & shiftBit != 0 { modifiers.insert(.shift) }
        if code & metaBit != 0 { modifiers.insert(.option) }
        if code & controlBit != 0 { modifiers.insert(.control) }
        return modifiers
    }
}
