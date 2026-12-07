# TerminalUI

`TerminalUI` implements SwiftUI's declarative programming model (`View`, `@ViewBuilder`, `ViewModifier`, `DynamicProperty`, `@State`, `@Binding`, `@Bindable` + `Observation`, `@Environment`, `@FocusState`, `PreferenceKey`, `Layout`, `ScrollView`, LIS-anchored `List`, `.task(id:)`, `App`/`Scene`/`WindowGroup`) while running layout, grapheme shaping, diffing, and terminal output asynchronously off `@MainActor`.

## Targets

- `TerminalUI`: pure declarative framework and actor pipeline (`Foundation`, `Observation`, `Synchronization` only).
- `TerminalDriver`: POSIX raw `termios`, `SIGWINCH` self-pipe, UTF-8/CSI/SGR-1006/bracketed-paste input parser, `PtyPair`, and `TerminalHost`.

## Build and Test

```bash
swiftlint lint --strict --config .swiftlint.yml
eyebuild xcode-check TerminalUI.xcworkspace
TMPDIR=/Volumes/eyedisk/tmp eyebuild swift dev -- test
eyebuild rm dev
```
