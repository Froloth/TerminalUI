/// Creates runtime sessions. A session renders a view tree into an output sink and reacts to the events
/// it is sent; what reads the keyboard and owns the terminal is the caller's business.
public enum TerminalSession {
    /// Creates a session for a root view. Nothing is rendered until the session is started.
    ///
    /// - Parameters:
    ///   - output: Receives every encoded frame.
    ///   - clock: Available to views as `EnvironmentValues.terminalClock`. Tests pass their own clock.
    public static func make(
        rootView: some View,
        initialSize: TerminalSize,
        output: any TerminalOutputSink,
        clock: any Clock<Duration> = ContinuousClock()
    ) -> any TerminalRuntimeSession {
        SceneHostActor(rootView: rootView, size: initialSize, output: output, clock: clock)
    }

    /// Creates a session for the first window of a scene.
    public static func make(
        scene: some Scene,
        initialSize: TerminalSize,
        output: any TerminalOutputSink,
        clock: any Clock<Duration> = ContinuousClock()
    ) -> any TerminalRuntimeSession {
        SceneHostActor(rootView: SceneRoot.view(of: scene), size: initialSize, output: output, clock: clock)
    }

    /// Creates a session for the first window of an app.
    public static func make(
        app: some App,
        initialSize: TerminalSize,
        output: any TerminalOutputSink,
        clock: any Clock<Duration> = ContinuousClock()
    ) -> any TerminalRuntimeSession {
        make(scene: app.body, initialSize: initialSize, output: output, clock: clock)
    }
}

/// A part of an app's user interface with a life cycle of its own.
public protocol Scene: Sendable {
    associatedtype Body: Scene

    @SceneBuilder var body: Body { get }
}

/// The entry point of a terminal app. The app's `main` is supplied by the module that owns the terminal.
public protocol App: Sendable {
    associatedtype Body: Scene

    @SceneBuilder var body: Body { get }

    init()
}

extension Never: Scene {}

extension Scene where Body == Never {
    public var body: Never {
        fatalError("\(Self.self) is a primitive scene and has no body.")
    }
}

/// Builds the body of an `App` or `Scene`. A terminal has one window, so the first scene is the one shown.
@resultBuilder
public enum SceneBuilder {
    public static func buildBlock<Content: Scene>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<First: Scene, each Other: Scene>(_ first: First, _: repeat each Other) -> First {
        first
    }
}

/// A scene that shows a view hierarchy in the terminal.
public struct WindowGroup<Content: View>: Scene {
    public typealias Body = Never

    let title: String?
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.title = nil
        self.content = content()
    }

    public init(_ title: some StringProtocol, @ViewBuilder content: () -> Content) {
        self.title = String(title)
        self.content = content()
    }
}

/// A scene that can name the view at its root.
protocol RootViewProvider {
    var rootView: any View { get }
}

extension WindowGroup: RootViewProvider {
    var rootView: any View { content }
}

enum SceneRoot {
    /// The root view of the first window `scene` declares.
    static func view(of scene: some Scene) -> any View {
        if let provider = scene as? any RootViewProvider {
            return provider.rootView
        }
        return view(of: scene.body)
    }
}
