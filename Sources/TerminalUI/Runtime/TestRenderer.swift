/// An output sink that keeps every frame it is given.
public actor RecordingOutputSink: TerminalOutputSink {
    public private(set) var frames: [[UInt8]] = []

    public init() {}

    public func writeFrame(_ bytes: [UInt8]) {
        frames.append(bytes)
    }

    /// Everything written so far, as text.
    public var text: String {
        frames.map { String(validating: $0, as: UTF8.self) ?? "" }.joined()
    }

    public func removeAll() {
        frames.removeAll()
    }
}

/// Drives a scene without a terminal: sends events, waits for the scene to settle, and exposes the
/// painted cells, the encoded output, and what each frame cost.
public struct TestRenderer: Sendable {
    public static let defaultSize = TerminalSize(width: 80, height: 24)

    /// The sink frames are written to. A `RecordingOutputSink` unless another one was passed in.
    public let output: any TerminalOutputSink
    let host: SceneHostActor

    /// Creates a renderer. Call `start()` before anything else, or use `TestRenderer.start(...)`.
    public init(
        _ rootView: some View,
        size: TerminalSize = Self.defaultSize,
        output: any TerminalOutputSink = RecordingOutputSink(),
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.output = output
        self.host = SceneHostActor(rootView: rootView, size: size, output: output, clock: clock)
    }

    /// Creates a renderer, renders the first frame, and waits for the scene to settle.
    public static func start(
        _ rootView: some View,
        size: TerminalSize = Self.defaultSize,
        output: any TerminalOutputSink = RecordingOutputSink(),
        clock: any Clock<Duration> = ContinuousClock()
    ) async -> Self {
        let renderer = Self(rootView, size: size, output: output, clock: clock)
        await renderer.start()
        return renderer
    }

    /// The session under test, for code that takes a `TerminalRuntimeSession`.
    public var session: any TerminalRuntimeSession { host }

    // MARK: - Driving

    public func start() async {
        await host.start()
        await host.settle()
    }

    /// Sends events and waits for the scene to settle.
    public func send(_ events: TerminalEvent...) async {
        await host.send(events)
        await host.settle()
    }

    /// Sends events without waiting for anything beyond their own frames.
    public func sendWithoutSettling(_ events: [TerminalEvent]) async {
        await host.send(events)
    }

    public func press(_ key: KeyEquivalent, modifiers: EventModifiers = []) async {
        await send(.key(KeyPress(key: key, modifiers: modifiers)))
    }

    /// Types `text` one key at a time.
    public func type(_ text: String) async {
        let events = text.map { character in
            TerminalEvent.key(KeyPress(key: character == " " ? .space : .character(character)))
        }
        await host.send(events)
        await host.settle()
    }

    public func paste(_ text: String) async {
        await send(.paste(text))
    }

    public func click(x: Int, y: Int) async {
        let location = TerminalPoint(x: x, y: y)
        await send(
            .mouse(MouseEvent(kind: .down, button: .left, location: location)),
            .mouse(MouseEvent(kind: .up, button: .left, location: location))
        )
    }

    /// Turns the wheel at a cell. Positive `notches` scroll toward the end of the content.
    public func scroll(notches: Int, x: Int, y: Int) async {
        let button: MouseButton = notches < 0 ? .wheelUp : .wheelDown
        let event = TerminalEvent.mouse(
            MouseEvent(kind: .scroll, button: button, location: TerminalPoint(x: x, y: y))
        )
        await host.send(Array(repeating: event, count: abs(notches)))
        await host.settle()
    }

    public func resize(to size: TerminalSize) async {
        await send(.resize(size))
    }

    /// Waits until state, output, running actions, and cancelled tasks are all at rest.
    public func settle() async {
        await host.settle()
    }

    /// Waits until every `.task` body returned. Never returns for a task that runs forever.
    public func waitForTasks() async {
        await host.waitForTasks()
    }

    /// Shuts the session down and waits for its cancelled tasks to end.
    public func shutdown() async {
        await host.shutdown()
        await host.drainTasks()
    }

    // MARK: - Inspecting

    /// The most recent painted frame.
    public var buffer: CellBuffer {
        get async { await host.pipeline.painted ?? CellBuffer(size: .zero) }
    }

    /// The painted frame as text, one line per row, trailing blanks removed.
    public var text: String {
        get async {
            let lines = await buffer.dump().split(separator: "\n", omittingEmptySubsequences: false)
            return lines.map(Self.trimmed).joined(separator: "\n")
        }
    }

    /// One row of the painted frame, trailing blanks removed.
    public func line(_ row: Int) async -> String {
        let painted = await buffer
        guard row >= 0, row < painted.size.height else { return "" }
        return Self.trimmed(Substring(painted.line(row: row)))
    }

    /// True when a row of the painted frame contains `fragment`.
    public func contains(_ fragment: String) async -> Bool {
        await text.contains(fragment)
    }

    public var profile: FrameProfile {
        get async { await host.pipeline.profile }
    }

    public var statistics: PipelineStatistics {
        get async { await host.pipeline.statistics }
    }

    /// The view graph as indented text. State values, and so the text of a secure field, are not in it.
    public var debugTree: String {
        get async { await host.pipeline.debugTree() }
    }

    public var focusedNode: NodeID? {
        get async { await host.focus }
    }

    public var activeNodeCount: Int {
        get async { await host.pipeline.activeNodeCount }
    }

    /// Every frame written to the recording sink, as text. Empty with a custom sink.
    public var writtenText: String {
        get async { await (output as? RecordingOutputSink)?.text ?? "" }
    }

    public var writtenFrames: [[UInt8]] {
        get async { await (output as? RecordingOutputSink)?.frames ?? [] }
    }

    private static func trimmed(_ line: Substring) -> String {
        var end = line.endIndex
        while end > line.startIndex, line[line.index(before: end)] == " " {
            end = line.index(before: end)
        }
        return String(line[line.startIndex..<end])
    }
}

/// The name this type has in the architecture document.
public typealias TerminalTestDriver = TestRenderer
