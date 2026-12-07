import Synchronization

/// Stable identity of one node in the view graph. Values grow monotonically and are never recycled.
public struct NodeID: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: UInt64

    public var description: String { "#\(rawValue)" }

    private static let counter = Atomic<UInt64>(0)

    static func next() -> Self {
        Self(rawValue: counter.add(1, ordering: .relaxed).newValue)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The identity key of a graph node: where it sits under its parent, what it is, and its explicit identity.
struct NodeKey: Hashable {
    var parent: NodeID?
    var slot: Int
    var type: ObjectIdentifier
    var explicitID: AnyHashable?
}

/// Task-local evaluation scope shared by `body` evaluation, event handlers, and `.task` bodies.
public enum GraphContext {
    /// The composite node whose state the running code addresses.
    @TaskLocal public static var activeNodeID: NodeID?
    /// The frozen state snapshot of the render pass in progress, when one is.
    @TaskLocal static var evaluationContext: EvaluationContext?

    /// Runs `body` as the code of `owner`, outside any render-pass snapshot.
    static func perform<Result>(as owner: NodeID?, _ body: () -> Result) -> Result {
        $evaluationContext.withValue(nil) {
            $activeNodeID.withValue(owner, operation: body)
        }
    }
}
