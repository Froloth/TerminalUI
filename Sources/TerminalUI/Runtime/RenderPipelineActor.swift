/// What one render generation hands back to the scene host.
struct RenderOutcome: Sendable {
    /// Lifecycle work to run, in order.
    var effects: [LifecycleEffect] = []
    /// Input targets of the painted frame, or `nil` when the frame was not painted again.
    var interaction: InteractionSnapshot?
    /// The node that has focus in the painted frame.
    var focus: NodeID?
    /// Focus requests the host has already acted on.
    var knownRequests: Set<NodeID> = []
}

/// Measures elapsed time on any clock.
struct Stopwatch: Sendable {
    let elapsed: @Sendable () -> Duration

    init(_ clock: any Clock<Duration>) {
        self.elapsed = Self.start(clock)
    }

    private static func start<Source: Clock<Duration>>(_ clock: Source) -> @Sendable () -> Duration {
        let begin = clock.now
        return { begin.duration(to: clock.now) }
    }
}

/// Owns the view graph of one scene and turns state changes into terminal output.
///
/// A generation evaluates dirty nodes against a frozen state snapshot, shapes text, lays out, and paints;
/// it never takes more than two passes. Painting and writing are decoupled: `render` returns as soon as the
/// buffer is painted, and one writer loop encodes the newest presented buffer against the buffer the
/// terminal really shows. A frame that is presented while a write is in flight replaces the frame that was
/// waiting, so a slow terminal skips frames instead of falling behind.
actor RenderPipelineActor {
    static let maxPasses = 2
    /// Below this many missing shapes, text is shaped on the layout path.
    static let parallelShapingThreshold = 16
    static let shapingChunks = 8

    private struct Frame {
        var buffer: CellBuffer
        var generation: UInt64
    }

    private struct ShapedChunk: Sendable {
        var start: Int
        var shapes: [ShapedText]
    }

    private let graph: ViewGraph
    private let store: GraphStore
    private let rootView: any View
    private let environment: EnvironmentValues
    private let output: any TerminalOutputSink
    private let clock: any Clock<Duration>

    private var isMounted = false
    private var generation: UInt64 = 0
    private var paintedSize: TerminalSize?
    /// The most recent painted buffer.
    private(set) var painted: CellBuffer?
    /// Painted, not yet presented.
    private var staged: Frame?
    /// Presented, waiting for the writer.
    private var latest: Frame?
    /// What the terminal shows.
    private var committed: CellBuffer?
    private var kitty = KittyPlaneEncoder()
    /// Set by `invalidate()` when the terminal may still show image placements the writer no longer knows.
    private var clearsPlacements = false
    private var isWriting = false
    private var outputWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var profile = FrameProfile()
    private(set) var statistics = PipelineStatistics()

    init(
        rootView: any View,
        store: GraphStore,
        output: any TerminalOutputSink,
        clock: any Clock<Duration>,
        redraw: RedrawTerminalAction = RedrawTerminalAction()
    ) {
        var values = EnvironmentValues()
        values.terminalClock = clock
        values.redrawTerminal = redraw
        self.graph = ViewGraph(store: store)
        self.store = store
        self.rootView = rootView
        self.environment = values
        self.output = output
        self.clock = clock
    }

    var activeNodeCount: Int { graph.nodes.count }
    var cachedTextCount: Int { graph.textCache.count }

    func debugTree() -> String {
        graph.debugDump()
    }

    // MARK: - Render

    /// Runs one generation. The painted frame stays staged until `present()`.
    func render(size: TerminalSize, focused: NodeID?, knownRequests: Set<NodeID> = []) async -> RenderOutcome {
        let stopwatch = Stopwatch(clock)
        graph.counters = FrameCounters()
        var outcome = RenderOutcome(focus: focused, knownRequests: knownRequests)
        var context = await evaluate(size: size)
        outcome.effects += graph.takeEffects()
        if store.hasPending {
            context = await evaluate(size: size)
            outcome.effects += graph.takeEffects()
        }
        paint(size: size, context: context, into: &outcome)
        record(duration: stopwatch.elapsed())
        return outcome
    }

    /// Unmounts everything and returns the disappear actions and task cancellations that follow.
    func teardown() -> [LifecycleEffect] {
        graph.teardown()
        isMounted = false
        return graph.takeEffects()
    }

    /// One pass: evaluate dirty nodes, shape, lay out, report preferences.
    ///
    /// The dirty set is taken before the snapshot. A write that lands between the two is in the snapshot
    /// and marks its readers again, which costs one evaluation; the other order would lose the update.
    private func evaluate(size: TerminalSize) async -> EvaluationContext {
        let pending = store.takePending()
        let context = EvaluationContext(store: store)
        graph.context = context
        graph.counters.passes += 1
        GraphContext.$evaluationContext.withValue(context) {
            if isMounted {
                graph.update(pending)
            } else {
                graph.mountRoot(rootView, environment: environment)
            }
        }
        isMounted = true
        await preshape()
        GraphContext.$evaluationContext.withValue(context) {
            graph.layout(size: size)
        }
        graph.notifyPreferenceObservers()
        return context
    }

    /// Shapes the texts the coming layout needs, concurrently, when there are enough of them to pay for it.
    private func preshape() async {
        var seen: Set<TextShapeRequest> = []
        let requests = graph.pendingShapes.filter { seen.insert($0).inserted }
        graph.pendingShapes = []
        guard requests.count >= Self.parallelShapingThreshold else { return }
        let shaped = await Self.shapeConcurrently(requests)
        for (request, result) in zip(requests, shaped) {
            graph.textCache.insert(result, for: request)
        }
        graph.counters.shapedTexts += requests.count
    }

    private static func shapeConcurrently(_ requests: [TextShapeRequest]) async -> [ShapedText] {
        let chunkSize = max(1, (requests.count + shapingChunks - 1) / shapingChunks)
        return await withTaskGroup(of: ShapedChunk.self) { group in
            for start in stride(from: 0, to: requests.count, by: chunkSize) {
                let slice = Array(requests[start..<min(requests.count, start + chunkSize)])
                group.addTask { ShapedChunk(start: start, shapes: slice.map(TextShaper.shape)) }
            }
            var chunks: [ShapedChunk] = []
            for await chunk in group {
                chunks.append(chunk)
            }
            return chunks.sorted { $0.start < $1.start }.flatMap(\.shapes)
        }
    }

    /// Paints when the graph, the size, or the focus changed. Focus bindings are honored here, so the
    /// frame that leaves the pipeline already shows the focus the host will be told about.
    private func paint(size: TerminalSize, context: EvaluationContext, into outcome: inout RenderOutcome) {
        guard graph.needsPaint || graph.focusedNode != outcome.focus || paintedSize != size else { return }
        graph.focusedNode = outcome.focus
        var result = GraphContext.$evaluationContext.withValue(context) { graph.paint(size: size) }
        let resolved = result.interaction.resolvedFocus(current: outcome.focus, known: outcome.knownRequests)
        if resolved != outcome.focus {
            graph.focusedNode = resolved
            outcome.focus = resolved
            result = GraphContext.$evaluationContext.withValue(context) { graph.paint(size: size) }
        }
        graph.needsPaint = false
        paintedSize = size
        generation += 1
        painted = result.buffer
        staged = Frame(buffer: result.buffer, generation: generation)
        outcome.interaction = result.interaction
        statistics.renderedFrames += 1
    }

    private func record(duration: Duration) {
        let counters = graph.counters
        var next = FrameProfile()
        next.generation = generation
        next.evaluatedBodies = counters.evaluatedBodies
        next.resolvedNodes = counters.resolvedNodes
        next.layoutVisits = counters.layoutVisits
        next.shapedTexts = counters.shapedTexts
        next.passes = counters.passes
        next.activeNodes = graph.nodes.count
        next.renderDuration = duration
        profile = next
    }

    // MARK: - Output

    /// Hands the staged frame to the writer. A frame still waiting there is dropped: the newest one wins.
    func present() {
        guard let frame = staged else { return }
        staged = nil
        if latest != nil {
            statistics.coalescedFrames += 1
        }
        latest = frame
        guard !isWriting else { return }
        isWriting = true
        Task { await self.drainOutput() }
    }

    /// Forgets what the terminal shows, so the next frame written clears the screen, deletes every image
    /// placement, and writes every cell and placement again. The painted frame is staged again when no newer
    /// one is waiting, so `present()` repaints even when nothing changed.
    func invalidate() {
        if committed?.kittyPlacements.isEmpty == false {
            clearsPlacements = true
        }
        committed = nil
        kitty = KittyPlaneEncoder()
        guard staged == nil, latest == nil, let painted else { return }
        staged = Frame(buffer: painted, generation: generation)
    }

    /// Returns when every presented frame was written or dropped.
    func waitForOutput() async {
        guard isWriting else { return }
        await withCheckedContinuation { outputWaiters.append($0) }
    }

    private func drainOutput() async {
        while let frame = latest {
            latest = nil
            let encoded = ANSIDiffEncoder.encode(
                previous: committed, next: frame.buffer, kitty: &kitty, clearsPlacements: clearsPlacements
            )
            clearsPlacements = false
            committed = frame.buffer
            if profile.generation == frame.generation {
                profile.dirtyCells = encoded.dirtyCells
                profile.encodedBytes = encoded.bytes.count
            }
            guard !encoded.isEmpty else { continue }
            do {
                try await output.writeFrame(encoded.bytes)
                statistics.writtenFrames += 1
                statistics.writtenBytes += encoded.bytes.count
            } catch {
                // The terminal state is unknown now. The next frame starts from a cleared screen.
                statistics.failedWrites += 1
                committed = nil
                kitty = KittyPlaneEncoder()
            }
        }
        isWriting = false
        let waiters = outputWaiters
        outputWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }
}
