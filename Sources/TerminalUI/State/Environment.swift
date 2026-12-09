import Synchronization

/// A key for a value carried down the view tree.
public protocol EnvironmentKey {
    associatedtype Value: Sendable
    static var defaultValue: Value { get }
}

/// Triggers programmatic termination of the active `TerminalHost` session.
public struct ExitTerminalAction: Sendable {
    private let handler: @Sendable () -> Void

    public init(_ handler: @escaping @Sendable () -> Void = {}) {
        self.handler = handler
    }

    public func callAsFunction() {
        handler()
    }
}

/// Asks the running session to repaint the whole terminal: the screen is cleared and every cell and image
/// placement of the current frame is written again, even when nothing changed.
///
/// Use it after something outside the session wrote to the terminal, such as a child process or a
/// terminal that lost its contents. The repaint happens asynchronously; outside a running session the
/// action does nothing.
public struct RedrawTerminalAction: Sendable {
    private let handler: @Sendable () -> Void

    public init(_ handler: @escaping @Sendable () -> Void = {}) {
        self.handler = handler
    }

    public func callAsFunction() {
        handler()
    }
}

/// Framework-defined environment values, stored inline so styling modifiers copy no dictionary.
struct BuiltinEnvironment: Sendable {
    var isEnabled = true
    var lineLimit: Int?
    var multilineTextAlignment = TextAlignment.leading
    var truncationMode = TruncationMode.tail
    var foregroundStyle = Color.default
    var backgroundStyle = Color.default
    var fontModifiers: FontModifiers = []
    var layoutAxis: Axis?
    var submitAction: (@Sendable () -> Void)?
    var focusLink: FocusLink?
    var shortcut: KeyboardShortcut?
    var scrollRegistry: ScrollRegistry?
    var defaultScrollAnchor: UnitPoint?
    var scrollOffsetAction: (@Sendable (Int) -> Void)?
    var clock: any Clock<Duration> = ContinuousClock()
    var exitTerminal = ExitTerminalAction()
    var redrawTerminal = RedrawTerminalAction()
    var terminalGraphics = TerminalGraphicsProtocol.kitty
}

/// The values a view inherits from its ancestors.
public struct EnvironmentValues: Sendable {
    private static let versions = Atomic<UInt64>(0)

    var builtins = BuiltinEnvironment() {
        didSet { stamp() }
    }

    private var custom: [ObjectIdentifier: any Sendable] = [:] {
        didSet { stamp() }
    }

    /// Changes on every mutation. Two values with the same version are identical.
    private(set) var version: UInt64 = 0

    public init() {}

    public subscript<Key: EnvironmentKey>(key: Key.Type) -> Key.Value {
        get { custom[ObjectIdentifier(key)] as? Key.Value ?? Key.defaultValue }
        set { custom[ObjectIdentifier(key)] = newValue }
    }

    /// A model object placed with `environment(_:)`, looked up by its type.
    public subscript<Object: AnyObject & Sendable>(object type: Object.Type) -> Object? {
        get { custom[ObjectIdentifier(type)] as? Object }
        set { custom[ObjectIdentifier(type)] = newValue }
    }

    private mutating func stamp() {
        version = Self.versions.add(1, ordering: .relaxed).newValue
    }
}

extension EnvironmentValues {
    public var isEnabled: Bool {
        get { builtins.isEnabled }
        set { builtins.isEnabled = newValue }
    }

    /// The most lines a text may use. `nil` means no limit.
    public var lineLimit: Int? {
        get { builtins.lineLimit }
        set { builtins.lineLimit = newValue.map { max(1, $0) } }
    }

    public var multilineTextAlignment: TextAlignment {
        get { builtins.multilineTextAlignment }
        set { builtins.multilineTextAlignment = newValue }
    }

    public var truncationMode: TruncationMode {
        get { builtins.truncationMode }
        set { builtins.truncationMode = newValue }
    }

    public var foregroundStyle: Color {
        get { builtins.foregroundStyle }
        set { builtins.foregroundStyle = newValue }
    }

    public var backgroundStyle: Color {
        get { builtins.backgroundStyle }
        set { builtins.backgroundStyle = newValue }
    }

    public var fontModifiers: FontModifiers {
        get { builtins.fontModifiers }
        set { builtins.fontModifiers = newValue }
    }

    /// The clock the session was created with. Tasks that sleep on it follow an injected test clock.
    public var terminalClock: any Clock<Duration> {
        get { builtins.clock }
        set { builtins.clock = newValue }
    }

    /// Ends the active terminal host session cleanly and restores the terminal mode.
    public var exitTerminal: ExitTerminalAction {
        get { builtins.exitTerminal }
        set { builtins.exitTerminal = newValue }
    }

    /// Repaints the whole terminal. Every session sets it; see `TerminalRuntimeSession.invalidate()`.
    public var redrawTerminal: RedrawTerminalAction {
        get { builtins.redrawTerminal }
        set { builtins.redrawTerminal = newValue }
    }

    /// The image protocol the host terminal supports. `TerminalHost` sets it; the default is `.kitty`.
    public var terminalGraphics: TerminalGraphicsProtocol {
        get { builtins.terminalGraphics }
        set { builtins.terminalGraphics = newValue }
    }
}

/// The shared reference behind one `@Environment` declaration: the environment of each node it is bound to.
final class EnvironmentHandle: Sendable {
    private struct Box {
        var bindings: [NodeID: EnvironmentValues] = [:]
        weak var store: GraphStore?
    }

    private struct Bound: Sendable {
        var bindings: [NodeID: EnvironmentValues]
        var store: GraphStore?
    }

    private let box = Mutex(Box())

    func bind(_ installation: PropertyInstallation) {
        let target = installation.store
        let environment = installation.environment
        let node = installation.node
        box.withLock { state in
            state.bindings[node] = environment
            state.store = target
        }
    }

    func current() -> EnvironmentValues {
        let bound = box.withLock { Bound(bindings: $0.bindings, store: $0.store) }
        let bindings = bound.bindings
        guard !bindings.isEmpty else { return EnvironmentValues() }
        let only = bindings.count == 1 ? bindings.first?.key : nil
        let node = HandleResolver.resolve(explicit: nil, store: bound.store, only: only) { bindings[$0] != nil }
        return node.flatMap { bindings[$0] } ?? EnvironmentValues()
    }
}

/// Reads a value from the environment of the view that declares it.
@propertyWrapper
public struct Environment<Value: Sendable>: DynamicProperty, InstallableProperty {
    private let read: @Sendable (EnvironmentValues) -> Value
    private let handle = EnvironmentHandle()

    public init(_ keyPath: any KeyPath<EnvironmentValues, Value> & Sendable) {
        self.read = { $0[keyPath: keyPath] }
    }

    /// Reads a model object placed with `environment(_:)`. A missing object is a programmer error.
    public init(_ type: Value.Type) where Value: AnyObject {
        self.read = { environment in
            guard let object = environment[object: type] else {
                fatalError("No \(type) in the environment. Add .environment(_:) to an ancestor view.")
            }
            return object
        }
    }

    /// Reads a model object placed with `environment(_:)`, or `nil` when there is none.
    @_disfavoredOverload
    public init<Object: AnyObject & Sendable>(_ type: Object.Type) where Value == Object? {
        self.read = { $0[object: type] }
    }

    public var wrappedValue: Value {
        read(handle.current())
    }

    func install(_ installation: PropertyInstallation) {
        handle.bind(installation)
    }
}

/// Changes the environment of its content.
struct EnvironmentWriter<Content: View>: View, PrimitiveView {
    typealias Body = Never

    private struct Cache {
        var inputVersion: UInt64
        var signature: AnyID
        var output: EnvironmentValues
    }

    let content: Content
    /// Identifies the written value. With one, an unchanged write keeps the environment version, so
    /// equatable subtrees below can be skipped.
    var signature: AnyID?
    let transform: @Sendable (inout EnvironmentValues) -> Void

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        let input = node.environment
        if let signature, let cache = node.storage as? Cache,
           cache.inputVersion == input.version, cache.signature == signature {
            node.childEnvironment = cache.output
            return [ChildSpec(view: content)]
        }
        var output = input
        transform(&output)
        node.childEnvironment = output
        if let signature {
            node.storage = Cache(inputVersion: input.version, signature: signature, output: output)
        }
        return [ChildSpec(view: content)]
    }
}

extension View {
    /// Sets an environment value for this view and its descendants.
    public func environment<Value: Sendable>(
        _ keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable, _ value: Value
    ) -> some View {
        EnvironmentWriter(content: self) { $0[keyPath: keyPath] = value }
    }

    /// Sets an environment value whose equality lets unchanged subtrees be skipped.
    public func environment<Value: Hashable & Sendable>(
        _ keyPath: any WritableKeyPath<EnvironmentValues, Value> & Sendable, _ value: Value
    ) -> some View {
        let signature = AnyID(EnvironmentSignature(keyPath: keyPath, value: value))
        return EnvironmentWriter(content: self, signature: signature) { $0[keyPath: keyPath] = value }
    }

    /// Places a model object in the environment, keyed by its type.
    public func environment<Object: AnyObject & Sendable>(_ object: Object) -> some View {
        let signature = AnyID(ObjectIdentifier(object))
        return EnvironmentWriter(content: self, signature: signature) { $0[object: Object.self] = object }
    }

    func builtinEnvironment<Value: Hashable & Sendable>(
        _ keyPath: any WritableKeyPath<BuiltinEnvironment, Value> & Sendable, _ value: Value
    ) -> some View {
        let signature = AnyID(EnvironmentSignature(keyPath: keyPath, value: value))
        return EnvironmentWriter(content: self, signature: signature) { $0.builtins[keyPath: keyPath] = value }
    }
}

struct EnvironmentSignature<Root, Value: Hashable & Sendable>: Hashable, Sendable {
    let keyPath: any KeyPath<Root, Value> & Sendable
    let value: Value

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.keyPath == rhs.keyPath && lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(keyPath)
        hasher.combine(value)
    }
}
