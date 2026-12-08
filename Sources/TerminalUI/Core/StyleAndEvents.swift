/// Terminal foreground or background color.
public enum Color: Sendable, Hashable, Codable {
    case `default`
    case primary
    case secondary
    case tertiary
    case accentColor
    case black
    case red
    case green
    case yellow
    case blue
    case magenta
    case cyan
    case white
    case brightBlack
    case brightRed
    case brightGreen
    case brightYellow
    case brightBlue
    case brightMagenta
    case brightCyan
    case brightWhite
    case palette(UInt8)
    case rgb(red: UInt8, green: UInt8, blue: UInt8)
}

/// Text attributes rendered into ANSI SGR sequences.
public struct FontModifiers: OptionSet, Sendable, Hashable, Codable {
    public var rawValue: UInt16

    public static let bold = Self(rawValue: 1 << 0)
    public static let dim = Self(rawValue: 1 << 1)
    public static let italic = Self(rawValue: 1 << 2)
    public static let underline = Self(rawValue: 1 << 3)
    public static let strikethrough = Self(rawValue: 1 << 4)
    public static let inverse = Self(rawValue: 1 << 5)
    public static let monospacedDigit = Self(rawValue: 1 << 6)

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }
}

/// How a terminal shows images: the Kitty graphics protocol, or colored upper-half-block cells.
public enum TerminalGraphicsProtocol: String, Sendable, Hashable, Codable, CaseIterable {
    case kitty
    case halfBlock
}

public enum TextAlignment: String, Sendable, Hashable, Codable {
    case leading
    case center
    case trailing
}

public enum TruncationMode: String, Sendable, Hashable, Codable {
    case head
    case middle
    case tail
}

public enum Visibility: String, Sendable, Hashable, Codable {
    case automatic
    case visible
    case hidden
}

public struct EventModifiers: OptionSet, Sendable, Hashable, Codable {
    public var rawValue: UInt8

    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    public static let option = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }
}

public enum KeyEquivalent: Sendable, Hashable {
    case character(Character)
    case upArrow
    case downArrow
    case leftArrow
    case rightArrow
    case escape
    case `return`
    case tab
    case backtab
    case space
    case delete
    case deleteForward
    case home
    case end
    case pageUp
    case pageDown
    case function(Int)
}

public struct KeyPress: Sendable, Hashable {
    public enum Result: String, Sendable, Hashable {
        case handled
        case ignored
    }

    public var key: KeyEquivalent
    public var modifiers: EventModifiers

    public var characters: String {
        switch key {
        case .character(let char): String(char)
        case .space: " "
        case .tab: "\t"
        case .return: "\n"
        default: ""
        }
    }

    public init(key: KeyEquivalent, modifiers: EventModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

public enum MouseButton: String, Sendable, Hashable, Codable {
    case left
    case middle
    case right
    case wheelUp
    case wheelDown
}

public struct MouseEvent: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case down
        case up
        case drag
        case move
        case scroll
    }

    public var kind: Kind
    public var button: MouseButton?
    public var location: TerminalPoint
    public var modifiers: EventModifiers

    public init(kind: Kind, button: MouseButton?, location: TerminalPoint, modifiers: EventModifiers = []) {
        self.kind = kind
        self.button = button
        self.location = location
        self.modifiers = modifiers
    }
}

public enum TerminalEvent: Sendable, Hashable {
    case key(KeyPress)
    case paste(String)
    case mouse(MouseEvent)
    case resize(TerminalSize)
    case focusGained
    case focusLost
}

/// Destination for encoded ANSI/Kitty synchronized frames (`TerminalDriver` or test sink).
public protocol TerminalOutputSink: Sendable {
    func writeFrame(_ bytes: [UInt8]) async throws
}

/// Runtime lifecycle interface driven by `TerminalHost` or embedded CLI hosts.
public protocol TerminalRuntimeSession: Sendable {
    func start() async
    func send(_ events: [TerminalEvent]) async
    func waitUntilIdle() async
    func shutdown() async
    /// Repaints the whole terminal from the current frame, even when its size and state are unchanged: the
    /// screen is cleared, image placements are deleted and placed again, and every cell is written. Returns
    /// when the repaint was written. Before `start()` and after `shutdown()` it does nothing.
    func invalidate() async
}
