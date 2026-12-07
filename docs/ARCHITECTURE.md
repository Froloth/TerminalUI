# TerminalUI Architecture

## Core Design Principles

1. **SwiftUI Programming Model Without `@MainActor`:**
   - Views compose with `@ViewBuilder`, `ViewModifier`, and `DynamicProperty` (`@State`, `@Binding`, `@Bindable`, `@Environment`, `@FocusState`).
   - `SceneHostActor` coordinates input, focus, and `.task`/action lifecycles (`TerminalRuntimeSession`).
   - `RenderPipelineActor` evaluates dirty view bodies against an `O(1)` CoW state snapshot (`@TaskLocal`), shapes graphemes concurrently inside `withTaskGroup` (4,096-entry LRU cache), resolves integer-cell `Layout` (`LayoutLimits.infinityDimension = 1_000_000`, 16-entry cache, max 2 preference passes), paints `CellBuffer` + `KittyPlacement` records, and encodes `DECSET 2026` synchronized diffs with latest-wins generation coalescing and zero timers at rest.
2. **Thread-Safe `DynamicProperty` Without `UnsafePointer`:**
   - Wrappers hold `Sendable` reference handles backed by `Synchronization.Mutex` keyed by `@TaskLocal` `NodeID` so reused view values maintain isolated per-site storage, `View.init` `$state` projections remain valid, synchronous double-mutations (`count += 1; count += 1`) never lose updates, and unmounted closures no-op gracefully.
   - `ObservableStore<State>` bridges `Observation.ObservationRegistrar` and `Mutex<State>` cleanly on macOS 15+ and Linux Swift 6.2 without `willSet` lost-update races.
3. **Standalone `TerminalDriver` Boundary:**
   - Sleeps with infinite `poll(-1)` at rest and arms a one-shot ~30 ms escape flush timer ONLY when `parser.hasPendingBytes` is true so standalone `Esc` resolves immediately while idle loops burn zero CPU.
   - Supports SGR-1006 mouse, bracketed paste (`DECSET 2004`), alternate screen (`DECSET 1049`), idempotent restoration on exit/error/Ctrl-C, and embeddable `TerminalHost.run(...)` alongside `App.main()`.
