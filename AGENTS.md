# TerminalUI Working Rules

`TerminalUI` is a standalone, zero-dependency, SwiftUI-faithful declarative terminal UI framework rendered asynchronously off `@MainActor` via background actors and `Synchronization.Mutex`.

## Engineering Standards

- Swift 6 language mode with strict concurrency (`ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`, `treatAllWarnings(as: .error)`).
- Pass `swiftlint lint --strict --config .swiftlint.yml` with zero violations and zero `swiftlint:disable`, `@unchecked Sendable`, `nonisolated(unsafe)`, or `@preconcurrency`.
- Keep `TerminalUI` strictly pure (`Foundation`, `Observation`, `Synchronization` only), enforced by `PurityTests`. Push all POSIX/libc (`Darwin`/`Glibc`/`Musl`), `termios`, `SIGWINCH`, and `pty` code into `TerminalDriver`.
- Write tests with `swift-testing`. Keep artifacts out of `.build/` / `Build/` via `eyebuild` and `/Volumes/eyedisk/tmp`.
- Never commit secrets, personal emails, or user-home absolute paths. Write code, comments, and docs in English.
