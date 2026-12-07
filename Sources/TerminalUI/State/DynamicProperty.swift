import Synchronization

/// A stored property of a view that the graph binds to per-node storage before `body` runs.
public protocol DynamicProperty: Sendable {}

/// What a wrapper needs to bind itself to one graph node.
struct PropertyInstallation {
    let node: NodeID
    let index: Int
    let store: GraphStore
    let environment: EnvironmentValues

    var slot: StateSlot { StateSlot(node: node, index: index) }
}

/// A wrapper the graph installs itself. Other `DynamicProperty` types are containers that are searched.
protocol InstallableProperty: DynamicProperty {
    func install(_ installation: PropertyInstallation)
}

/// Finds the wrappers of a view value by reflection and binds them to a node.
enum DynamicPropertyInstaller {
    private static let cache = Mutex<[ObjectIdentifier: Bool]>([:])

    /// Whether values of this type carry dynamic properties. Reflected once per type, then cached, so a
    /// stateless view never pays for a mirror.
    static func hasDynamicProperties(_ host: Any) -> Bool {
        let key = ObjectIdentifier(type(of: host))
        if let known = cache.withLock({ $0[key] }) { return known }
        let found = Mirror(reflecting: host).children.contains { $0.value is any DynamicProperty }
        cache.withLock { $0[key] = found }
        return found
    }

    /// Installs every wrapper of `host` in declaration order and returns how many there were.
    @discardableResult
    static func install(_ host: Any, node: NodeID, store: GraphStore, environment: EnvironmentValues) -> Int {
        guard hasDynamicProperties(host) else { return 0 }
        var index = 0
        visit(Mirror(reflecting: host)) { property in
            property.install(PropertyInstallation(node: node, index: index, store: store, environment: environment))
            index += 1
        }
        return index
    }

    /// Descends only into fields that are themselves dynamic properties, never into plain data.
    private static func visit(_ mirror: Mirror, _ body: (any InstallableProperty) -> Void) {
        for child in mirror.children {
            guard let property = child.value as? any DynamicProperty else { continue }
            if let installable = property as? any InstallableProperty {
                body(installable)
            } else {
                visit(Mirror(reflecting: property), body)
            }
        }
    }
}

/// Picks the node a handle addresses from the nodes it is bound to.
enum HandleResolver {
    /// - Parameters:
    ///   - bound: Whether the handle is installed on a node.
    ///   - only: The single bound node, when there is exactly one.
    static func resolve(
        explicit: NodeID?, store: GraphStore?, only: NodeID?, bound: (NodeID) -> Bool
    ) -> NodeID? {
        if let explicit { return bound(explicit) ? explicit : nil }
        let active = GraphContext.activeNodeID
        if let active, bound(active) { return active }
        if let only { return only }
        guard let active, let store else { return nil }
        return store.nearestOwner(from: active, where: bound)
    }
}
