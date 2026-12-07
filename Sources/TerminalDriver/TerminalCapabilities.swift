import Foundation
public import TerminalUI

/// Detects what the host terminal can show, from its environment variables.
public enum TerminalCapabilities {
    /// The image protocol to use in a terminal with these environment variables.
    ///
    /// Inside `tmux` the Kitty graphics protocol does not reach the outer terminal, so half blocks are used
    /// there. Kitty and Ghostty are recognized by their window or resource variables, `TERM`, or
    /// `TERM_PROGRAM`. Every other terminal gets half blocks.
    public static func detectGraphics(environment: [String: String]) -> TerminalGraphicsProtocol {
        if isSet(environment["TMUX"]) { return .halfBlock }
        if isSet(environment["KITTY_WINDOW_ID"]) || isSet(environment["GHOSTTY_RESOURCES_DIR"]) { return .kitty }
        if let term = environment["TERM"], ["xterm-kitty", "xterm-ghostty"].contains(term) { return .kitty }
        if let program = environment["TERM_PROGRAM"]?.lowercased(), ["kitty", "ghostty"].contains(program) {
            return .kitty
        }
        return .halfBlock
    }

    /// The image protocol to use in the terminal this process runs in.
    public static func detectGraphics() -> TerminalGraphicsProtocol {
        detectGraphics(environment: ProcessInfo.processInfo.environment)
    }

    private static func isSet(_ value: String?) -> Bool {
        !(value ?? "").isEmpty
    }
}
