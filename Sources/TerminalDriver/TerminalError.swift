#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A failed POSIX call: the operation that failed and the `errno` it left behind.
public struct TerminalError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The failed call, for example `tcgetattr` or `ioctl(TIOCGWINSZ)`.
    public var operation: String
    /// The `errno` value reported by the call.
    public var code: Int32

    public init(operation: String, code: Int32) {
        self.operation = operation
        self.code = code
    }

    public var description: String {
        "\(operation) failed: \(String(cString: strerror(code))) (errno \(code))"
    }

    /// The error for `operation` with the current value of `errno`.
    static func last(_ operation: String) -> Self {
        Self(operation: operation, code: errno)
    }

    /// The error reported when a closed driver is asked to do I/O.
    static func closed(_ operation: String) -> Self {
        Self(operation: operation, code: EBADF)
    }
}
