import Dispatch
import Foundation
import Synchronization
import Testing

@Suite struct SwiftLintTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var configPath: String {
        repoRoot.appendingPathComponent(".swiftlint.yml").path
    }

    private static func locateSwiftLint() -> URL? {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/swiftlint" }
        let candidates = pathDirectories + ["/opt/homebrew/bin/swiftlint", "/usr/local/bin/swiftlint"]
        return candidates
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    private static func runLint(_ executable: URL, extraArguments: [String] = []) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["lint", "--strict", "--quiet", "--config", configPath] + extraArguments
        process.currentDirectoryURL = repoRoot
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        let outBox = Mutex<Data>(Data())
        let errBox = Mutex<Data>(Data())
        let group = DispatchGroup()
        Self.drain(stdout, group: group) { data in outBox.withLock { $0 = data } }
        Self.drain(stderr, group: group) { data in errBox.withLock { $0 = data } }
        let waited = exited.wait(timeout: .now() + .seconds(60))
        if waited == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + .seconds(5))
        }
        group.wait()
        let outText = String(bytes: outBox.withLock { $0 }, encoding: .utf8) ?? ""
        let errText = String(bytes: errBox.withLock { $0 }, encoding: .utf8) ?? ""
        return (process.terminationStatus, outText + errText)
    }

    private static func drain(_ pipe: Pipe, group: DispatchGroup, into sink: @escaping @Sendable (Data) -> Void) {
        group.enter()
        let handle = pipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            sink(handle.readDataToEndOfFile())
            group.leave()
        }
    }

    @Test func repositoryPassesStrictSwiftLint() async throws {
        #if os(macOS)
        let swiftlint = try #require(Self.locateSwiftLint(), "swiftlint must be installed to run the lint gate")
        #else
        guard let swiftlint = Self.locateSwiftLint() else { return }
        #endif
        let (status, output) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try Self.runLint(swiftlint) })
            }
        }
        #expect(status == 0, "swiftlint exited \(status): \(output)")
        #expect(output.isEmpty, "swiftlint reported: \(output)")
    }
}
