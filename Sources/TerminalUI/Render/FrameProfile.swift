/// Work counted while one frame is produced.
struct FrameCounters {
    var evaluatedBodies = 0
    var resolvedNodes = 0
    var layoutVisits = 0
    var shapedTexts = 0
    var passes = 0
}

/// What producing the most recent frame cost.
public struct FrameProfile: Sendable, Equatable {
    /// Number of the frame, counted from one.
    public var generation: UInt64 = 0
    /// Composite `body` evaluations.
    public var evaluatedBodies = 0
    /// Nodes resolved, composite and primitive.
    public var resolvedNodes = 0
    /// Size and placement computations that missed every cache.
    public var layoutVisits = 0
    /// Texts shaped because the layout cache had no entry.
    public var shapedTexts = 0
    /// Cells that differed from the frame the terminal was showing when this one was written.
    public var dirtyCells = 0
    /// Nodes alive in the graph after the frame.
    public var activeNodes = 0
    /// Evaluate and layout passes the frame took. Never more than two.
    public var passes = 0
    /// Bytes of the encoded frame, zero when nothing changed.
    public var encodedBytes = 0
    /// Time from the start of evaluation to the painted buffer, on the session clock.
    public var renderDuration = Duration.zero

    public init() {}
}

/// Totals of the output side of the pipeline since the session started.
public struct PipelineStatistics: Sendable, Equatable {
    /// Frames painted.
    public var renderedFrames = 0
    /// Frames handed to the output sink.
    public var writtenFrames = 0
    /// Painted frames that were replaced by a newer one before they could be written.
    public var coalescedFrames = 0
    public var writtenBytes = 0
    public var failedWrites = 0

    public init() {}
}
