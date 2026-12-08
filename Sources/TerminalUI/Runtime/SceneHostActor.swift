import Synchronization

/// Runs one scene: owns its state store, routes input, keeps focus, and runs lifecycle tasks and actions.
///
/// The host never polls. A state write signals a wake-up stream, the pump task turns the signal into one
/// flush, and a flush asks the render pipeline for as many generations as it takes for state to settle.
/// With nothing to do, every task of the session is suspended.
public actor SceneHostActor: TerminalRuntimeSession {
    /// Generations one flush runs before it presents a frame, so a view that keeps changing its own state
    /// still reaches the screen.
    static let maxFlushRounds = 8

    private enum Phase {
        case created
        case running
        case stopped
    }

    let store: GraphStore
    let pipeline: RenderPipelineActor
    /// Set by `invalidate()` and by `@Environment(\.redrawTerminal)`; the next flush repaints everything.
    let redrawRequest: RedrawRequest
    private let wakeups: AsyncStream<Void>
    private let wakeSignal: AsyncStream<Void>.Continuation
    private var pump: Task<Void, Never>?
    private var phase = Phase.created
    private var isFlushing = false
    private var flushWaiters: [CheckedContinuation<Void, Never>] = []

    var size: TerminalSize
    var focus: NodeID?
    var snapshot = InteractionSnapshot()
    /// The focus requests that were standing when the host last looked. A request that is not among them
    /// in the next frame was made by the app.
    var knownRequests: Set<NodeID> = []
    /// Set when something the store does not know about changed: the size or the focus.
    var needsRender = false

    private var nextToken: UInt64 = 0
    /// Token of the task a `.task` modifier is running, by node.
    private var lifecycleTokens: [NodeID: UInt64] = [:]
    /// Lifecycle tasks that have not finished, including cancelled ones.
    private var lifecycleTasks: [UInt64: Task<Void, Never>] = [:]
    private var cancelledTokens: Set<UInt64> = []
    private var actionTasks: [UInt64: Task<Void, Never>] = [:]
    /// Controls whose exclusive action is running.
    private var busyControls: Set<NodeID> = []

    init(rootView: any View, size: TerminalSize, output: any TerminalOutputSink, clock: any Clock<Duration>) {
        let (stream, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let graphStore = GraphStore { signal.yield() }
        let request = RedrawRequest()
        let redraw = RedrawTerminalAction {
            request.request()
            signal.yield()
        }
        self.store = graphStore
        self.redrawRequest = request
        self.pipeline = RenderPipelineActor(
            rootView: rootView, store: graphStore, output: output, clock: clock, redraw: redraw
        )
        self.wakeups = stream
        self.wakeSignal = signal
        self.size = size
    }

    var isRunning: Bool { phase == .running }

    // MARK: - TerminalRuntimeSession

    /// Mounts the root view and renders the first frame.
    public func start() async {
        guard phase == .created else { return }
        phase = .running
        let stream = wakeups
        pump = Task { [weak self] in
            for await _ in stream {
                await self?.flush()
            }
        }
        needsRender = true
        await flush()
    }

    /// Routes events in order. A frame is rendered after every event that changed something, so the next
    /// event meets the targets its predecessor created.
    public func send(_ events: [TerminalEvent]) async {
        for event in events where isRunning {
            dispatch(event)
            await flush()
        }
    }

    /// Returns when no state change is waiting to be rendered and every presented frame was written.
    /// Running `.task` bodies and actions are not waited for.
    public func waitUntilIdle() async {
        repeat {
            await flush()
            await pipeline.waitForOutput()
        } while isRunning && (needsRender || isFlushing || store.hasPending || redrawRequest.isPending)
    }

    /// Unmounts the scene: disappear actions run, every task is cancelled, and pending output is written.
    public func shutdown() async {
        guard phase != .stopped else { return }
        let wasRunning = isRunning
        phase = .stopped
        wakeSignal.finish()
        pump?.cancel()
        pump = nil
        while isFlushing {
            await withCheckedContinuation { flushWaiters.append($0) }
        }
        if wasRunning {
            for effect in await pipeline.teardown() {
                perform(effect)
            }
        }
        for task in lifecycleTasks.values {
            task.cancel()
        }
        for task in actionTasks.values {
            task.cancel()
        }
        await pipeline.waitForOutput()
    }

    // MARK: - Settling

    /// Like `waitUntilIdle()`, and also waits for running actions and for cancelled tasks to end.
    func settle() async {
        while true {
            await waitUntilIdle()
            let work = Array(actionTasks.values) + cancelledTokens.compactMap { lifecycleTasks[$0] }
            if work.isEmpty {
                if !isRunning || !(needsRender || store.hasPending || redrawRequest.isPending) { return }
                continue
            }
            for task in work {
                await task.value
            }
        }
    }

    /// Waits until every `.task` body returned, then settles. Never returns for a task that never ends.
    func waitForTasks() async {
        while !lifecycleTasks.isEmpty {
            for task in Array(lifecycleTasks.values) {
                await task.value
            }
            await settle()
        }
        await settle()
    }

    /// Waits for every task the session started to end. After `shutdown()` all of them are cancelled, so
    /// this returns as soon as they have noticed.
    func drainTasks() async {
        while let task = lifecycleTasks.values.first ?? actionTasks.values.first {
            await task.value
        }
    }

    // MARK: - Flush

    /// Renders until nothing is waiting. Calls made while a flush runs wait for it and then look again.
    func flush() async {
        while isRunning {
            if isFlushing {
                await withCheckedContinuation { flushWaiters.append($0) }
                continue
            }
            guard needsRender || store.hasPending || redrawRequest.isPending else { return }
            isFlushing = true
            // Taken before rendering: a repaint requested while this flush renders gets a flush of its own.
            let repaints = redrawRequest.take()
            if needsRender || store.hasPending {
                await renderUntilSettled()
            }
            if repaints {
                await pipeline.invalidate()
            }
            await pipeline.present()
            isFlushing = false
            let waiters = flushWaiters
            flushWaiters = []
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    /// Runs generations until state settles or the round limit is reached.
    private func renderUntilSettled() async {
        var rounds = 0
        repeat {
            needsRender = false
            apply(await pipeline.render(size: size, focused: focus, knownRequests: knownRequests))
            rounds += 1
        } while isRunning && rounds < Self.maxFlushRounds && (needsRender || store.hasPending)
    }

    private func apply(_ outcome: RenderOutcome) {
        if let interaction = outcome.interaction {
            let previous = snapshot
            snapshot = interaction
            setFocus(outcome.focus, leaving: previous)
            knownRequests = snapshot.liveRequests
        }
        var deferredTasks: [TaskStart] = []
        for effect in outcome.effects {
            if case .startTask(let start) = effect {
                deferredTasks.append(start)
            } else {
                perform(effect)
            }
        }
        for start in deferredTasks {
            startTask(start)
        }
    }

    /// Records the new focus and tells the focus bindings of the old and the new target.
    func setFocus(_ next: NodeID?, leaving previous: InteractionSnapshot) {
        guard next != focus else { return }
        if let old = previous.target(focus), let link = old.link {
            GraphContext.perform(as: old.owner) { link.update(false) }
        }
        focus = next
        if let new = snapshot.target(next), let link = new.link {
            GraphContext.perform(as: new.owner) { link.update(true) }
        }
        knownRequests = snapshot.liveRequests
    }

    // MARK: - Effects

    private func perform(_ effect: LifecycleEffect) {
        switch effect {
        case let .run(owner, action): GraphContext.perform(as: owner, action)
        case .startTask(let start): startTask(start)
        case .cancelTask(let node): cancelTask(node)
        case .release(let nodes): store.remove(nodes)
        }
    }

    private func startTask(_ start: TaskStart) {
        cancelTask(start.node)
        nextToken += 1
        let token = nextToken
        let owner = start.owner
        let operation = start.operation
        lifecycleTokens[start.node] = token
        lifecycleTasks[token] = Task(priority: start.priority) { [weak self] in
            await GraphContext.$activeNodeID.withValue(owner) { await operation() }
            await self?.taskFinished(token, node: start.node)
        }
    }

    private func cancelTask(_ node: NodeID) {
        guard let token = lifecycleTokens.removeValue(forKey: node), let task = lifecycleTasks[token] else { return }
        cancelledTokens.insert(token)
        task.cancel()
    }

    private func taskFinished(_ token: UInt64, node: NodeID) {
        lifecycleTasks[token] = nil
        cancelledTokens.remove(token)
        if lifecycleTokens[node] == token {
            lifecycleTokens[node] = nil
        }
    }

    /// Runs what activating a control does. An exclusive asynchronous action that is still running makes
    /// the activation a no-op.
    func activate(_ action: NodeAction, node: NodeID, owner: NodeID?) {
        switch action {
        case .sync(let body):
            GraphContext.perform(as: owner, body)
        case let .async(exclusive, operation):
            if exclusive, busyControls.contains(node) { return }
            nextToken += 1
            let token = nextToken
            if exclusive { busyControls.insert(node) }
            actionTasks[token] = Task { [weak self] in
                await GraphContext.$activeNodeID.withValue(owner) { await operation() }
                await self?.actionFinished(token, node: exclusive ? node : nil)
            }
        }
    }

    private func actionFinished(_ token: UInt64, node: NodeID?) {
        actionTasks[token] = nil
        if let node {
            busyControls.remove(node)
        }
    }
}

extension SceneHostActor {
    /// Repaints the whole terminal from the current frame and returns when the repaint was written.
    public func invalidate() async {
        guard isRunning else { return }
        redrawRequest.request()
        await flush()
        await pipeline.waitForOutput()
    }
}

/// A full repaint that was asked for and not yet handed to the render pipeline.
final class RedrawRequest: Sendable {
    private let pending = Atomic<Bool>(false)

    var isPending: Bool { pending.load(ordering: .acquiring) }

    func request() {
        pending.store(true, ordering: .releasing)
    }

    /// Returns whether a repaint was pending, and clears the request.
    func take() -> Bool {
        pending.exchange(false, ordering: .acquiringAndReleasing)
    }
}
