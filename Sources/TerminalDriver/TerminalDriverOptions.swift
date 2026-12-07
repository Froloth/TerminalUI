public import TerminalUI

/// Terminal modes a `LiveTerminalDriver` turns on when it enters and off when it restores.
public struct TerminalDriverOptions: Sendable, Hashable {
    /// Everything a full-screen app wants: alternate screen, hidden cursor, mouse, paste, and focus.
    public static let `default` = Self()

    /// Raw mode only, with no mode sequences written.
    public static let rawOnly: Self = {
        var options = Self()
        options.alternateScreen = false
        options.hideCursor = false
        options.mouseTracking = false
        options.bracketedPaste = false
        options.focusReporting = false
        return options
    }()

    /// `DECSET 1049`: switch to the alternate screen and back.
    public var alternateScreen = true
    /// `DECTCEM` (`?25l`): hide the cursor while running.
    public var hideCursor = true
    /// `?1000h ?1002h ?1006h`: button and drag tracking reported in SGR-1006 form.
    public var mouseTracking = true
    /// `DECSET 2004`: wrap pasted text in `CSI 200 ~` ... `CSI 201 ~`.
    public var bracketedPaste = true
    /// `DECSET 1004`: report `CSI I` and `CSI O` when the window gains or loses focus.
    public var focusReporting = true
    /// `DECKPAM` (`ESC =`): application keypad. Off by default.
    public var applicationKeypad = false
    /// How long a lone `ESC` may wait for the rest of a sequence before it counts as the Escape key.
    public var escapeTimeoutMs: Int32 = 30
    /// The largest bracketed paste payload kept, in bytes.
    public var maxPasteBytes = TerminalInputParser.defaultMaxPasteBytes
    /// The image protocol views are told to use. `nil` detects it from the environment variables.
    public var graphicsProtocol: TerminalGraphicsProtocol?

    public init() {}

    /// The bytes written when the driver enters.
    public var enterSequence: [UInt8] {
        var sequence = ""
        if alternateScreen { sequence += "\u{1B}[?1049h" }
        if hideCursor { sequence += "\u{1B}[?25l" }
        if mouseTracking { sequence += "\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h" }
        if bracketedPaste { sequence += "\u{1B}[?2004h" }
        if focusReporting { sequence += "\u{1B}[?1004h" }
        if applicationKeypad { sequence += "\u{1B}=" }
        return Array(sequence.utf8)
    }

    /// The bytes written when the driver restores. It always ends any open synchronized update
    /// (`?2026l`) and resets text attributes, then undoes the entered modes in reverse order.
    public var exitSequence: [UInt8] {
        var sequence = "\u{1B}[?2026l\u{1B}[0m"
        if applicationKeypad { sequence += "\u{1B}>" }
        if focusReporting { sequence += "\u{1B}[?1004l" }
        if bracketedPaste { sequence += "\u{1B}[?2004l" }
        if mouseTracking { sequence += "\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l" }
        if hideCursor { sequence += "\u{1B}[?25h" }
        if alternateScreen { sequence += "\u{1B}[?1049l" }
        return Array(sequence.utf8)
    }

    /// The `poll` timeout for the reader: sleep without limit while nothing is pending, and wait only
    /// `escapeTimeoutMs` while a lone `ESC` or an unfinished sequence is held back.
    public func pollTimeout(hasPendingBytes: Bool) -> Int32 {
        hasPendingBytes ? max(0, escapeTimeoutMs) : -1
    }
}
