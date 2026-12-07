/// Values a view attaches to itself for its container to read.
struct ViewTraits {
    var layoutPriority: Double?
    var layoutValues: [ObjectIdentifier: any Sendable] = [:]
    var tag: AnyID?
    var scrollID: AnyHashable?
    var gridCellColumns: Int?
    var gridColumnAlignment: HorizontalAlignment?
}

/// The most recent sizes a node returned, keyed by proposal. Sixteen entries, least recently used out first.
struct SizeCache {
    static let capacity = 16

    private struct Entry {
        var proposal: ProposedViewSize
        var size: TerminalSize
        var stamp: UInt64
    }

    private var entries: [Entry] = []
    private var clock: UInt64 = 0

    var count: Int { entries.count }

    mutating func value(for proposal: ProposedViewSize) -> TerminalSize? {
        guard let position = entries.firstIndex(where: { $0.proposal == proposal }) else { return nil }
        clock += 1
        entries[position].stamp = clock
        return entries[position].size
    }

    mutating func insert(_ proposal: ProposedViewSize, _ size: TerminalSize) {
        clock += 1
        let entry = Entry(proposal: proposal, size: size, stamp: clock)
        if entries.count < Self.capacity {
            entries.append(entry)
        } else if let oldest = entries.indices.min(by: { entries[$0].stamp < entries[$1].stamp }) {
            entries[oldest] = entry
        }
    }

    mutating func removeAll() {
        entries.removeAll(keepingCapacity: true)
    }
}

/// Layout results of one node. Frames are in the coordinate space of the nearest layout ancestor.
struct LayoutRecord {
    var frame = TerminalRect.zero
    var isPlaced = false
    /// Set when this node or a descendant changed and no ancestor layout has read it since.
    var isInvalid = false
    var needsPlacement = true
    var placedProposal: ProposedViewSize?
    var sizes = SizeCache()
    var flattened: [ViewNode]?
    var cache: Any?
    var cacheIsStale = true

    mutating func invalidate() {
        isInvalid = true
        needsPlacement = true
        sizes.removeAll()
        flattened = nil
        cacheIsStale = true
    }
}

/// What a node contributes to lifecycle handling when it leaves the graph.
struct LifecycleRecord {
    var onDisappear: (@Sendable () -> Void)?
    var hasTask = false
}

/// An environment a node derived for its children, kept so that the same derivation from the same input
/// gives the same value, version included.
struct DerivedEnvironment {
    var inputVersion: UInt64
    var value: AnyHashable
    var output: EnvironmentValues
}

/// One persistent node of the view graph. Confined to the render pipeline.
final class ViewNode {
    let id: NodeID
    let key: NodeKey
    weak var parent: ViewNode?
    var view: any View
    var children: [ViewNode] = []
    /// The nearest composite ancestor: the node whose state this node's closures address.
    var ownerID: NodeID?
    var depth = 0
    var isComposite = false
    var isMounted = true
    var isFresh = true
    var reusesChildren = false
    var hasDependencies = false
    var resolvedPass: UInt64 = 0
    var reconcileStamp: UInt64 = 0

    var environment: EnvironmentValues
    var childEnvironment: EnvironmentValues?
    private var derivations: [String: DerivedEnvironment] = [:]
    /// Layout and paint behavior. `nil` makes the node transparent: its children belong to the container.
    var element: (any NodeElement)?
    var traits = ViewTraits()
    var interaction: NodeInteraction?
    var lifecycle = LifecycleRecord()
    var preferences: [ObjectIdentifier: PreferenceEntry]?
    var preferenceObserver: PreferenceObserver?
    /// State a primitive keeps across resolves.
    var storage: Any?
    var layout = LayoutRecord()
    var unmountHooks: [() -> Void] = []

    init(key: NodeKey, view: any View, parent: ViewNode?, environment: EnvironmentValues) {
        self.id = .next()
        self.key = key
        self.view = view
        self.parent = parent
        self.environment = environment
        if let parent {
            self.depth = parent.depth + 1
            self.ownerID = parent.isComposite ? parent.id : parent.ownerID
        }
    }

    /// Clears what a resolve declares, so a declaration that is no longer made disappears.
    func resetDeclarations() {
        reusesChildren = false
        childEnvironment = nil
        element = nil
        traits = ViewTraits()
        interaction = nil
        lifecycle.onDisappear = nil
        preferences = nil
        preferenceObserver = nil
    }

    /// Changes the environment the children inherit. `site` names the change and `value` what it writes;
    /// while both and the inherited environment stay the same, the children keep one environment version,
    /// which is what lets an equatable subtree below be skipped.
    func deriveChildEnvironment(
        _ site: String, value: AnyHashable, _ change: (inout EnvironmentValues) -> Void
    ) {
        let input = childEnvironment ?? environment
        if let cached = derivations[site], cached.inputVersion == input.version, cached.value == value {
            childEnvironment = cached.output
            return
        }
        var output = input
        change(&output)
        derivations[site] = DerivedEnvironment(inputVersion: input.version, value: value, output: output)
        childEnvironment = output
    }

    var typeName: String {
        let full = String(describing: type(of: view))
        return String(full.prefix { $0 != "<" })
    }
}
