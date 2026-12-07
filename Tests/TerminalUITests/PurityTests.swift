import Foundation
import Testing

/// Keeps `TerminalUI` free of platform libc, `@MainActor`, UI frameworks, pointers, and OS I/O.
@Suite struct PurityTests {
    private static let allowedImports: Set<String> = ["Foundation", "Observation", "Synchronization", "TerminalUI"]
    private static let forbiddenSymbols = [
        "Darwin", "Glibc", "Musl", "AppKit", "SwiftUI", "MainActor", "Unsafe", "withUnsafe",
        "FileManager", "FileHandle", "Process(", "ProcessInfo", "URLSession", "DispatchQueue", "DispatchSource",
        "Thread.", "NIO"
    ]
    private static let forbiddenMarkers = [
        "swiftlint:" + "disable",
        "swiftlint:" + "ignore",
        "@unchecked" + " Sendable",
        "nonisolated(" + "unsafe)",
        "@" + "preconcurrency"
    ]

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func swiftFiles(under directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        let files = (enumerator?.allObjects ?? []).compactMap { $0 as? URL }
        return files
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
    }

    @Test func terminalUITargetIsPure() throws {
        let files = Self.swiftFiles(under: Self.repoRoot.appendingPathComponent("Sources/TerminalUI"))
        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.split(separator: "\n") {
                let commentStart = line.range(of: "//")?.lowerBound ?? line.endIndex
                let code = line[..<commentStart].trimmingCharacters(in: .whitespaces)
                let words = code.split(separator: " ")
                if let importIndex = words.firstIndex(of: "import"), importIndex + 1 < words.count {
                    let module = String(words[importIndex + 1])
                    #expect(Self.allowedImports.contains(module), "\(file.lastPathComponent) imports \(module)")
                }
                for symbol in Self.forbiddenSymbols {
                    #expect(!code.contains(symbol), "\(file.lastPathComponent) uses \(symbol)")
                }
            }
        }
    }

    @Test func repositoryHasNoLintSuppressionsOrUnsafeConcurrency() throws {
        let root = Self.repoRoot
        let files = [root.appendingPathComponent("Package.swift")]
            + Self.swiftFiles(under: root.appendingPathComponent("Sources"))
            + Self.swiftFiles(under: root.appendingPathComponent("Tests"))
        #expect(files.count > 1)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let relativePath = String(file.path.dropFirst(root.path.count))
            for marker in Self.forbiddenMarkers {
                #expect(!source.contains(marker), "\(relativePath) contains \(marker)")
            }
        }
    }
}
