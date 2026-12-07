typealias KeyHandler = @Sendable (KeyPress) -> KeyPress.Result
/// Receives a mouse event and the receiving view's placed frame in terminal cells. Return `true` if handled.
public typealias MouseEventHandler = @Sendable (MouseEvent, TerminalRect) -> Bool

/// What activating a control does.
enum NodeAction: Sendable {
    case sync(@Sendable () -> Void)
    /// An exclusive action ignores activations while an earlier one is still running.
    case async(exclusive: Bool, operation: @Sendable () async -> Void)
}

/// A key combination that activates a control from anywhere in the scene.
public struct KeyboardShortcut: Sendable, Hashable {
    public var key: KeyEquivalent
    public var modifiers: EventModifiers

    public init(_ key: KeyEquivalent, modifiers: EventModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    func matches(_ press: KeyPress) -> Bool {
        press.key == key && press.modifiers == modifiers
    }
}

/// Connects a focusable node to a `@FocusState` value.
struct FocusLink: Sendable {
    let isRequested: @Sendable () -> Bool
    let update: @Sendable (Bool) -> Void
}

/// The input behavior a node declares while it is resolved.
struct NodeInteraction {
    var isFocusable = false
    var keyHandler: KeyHandler?
    var mouseHandler: MouseEventHandler?
    var pasteHandler: (@Sendable (String) -> Void)?
    var activation: NodeAction?
    var shortcut: KeyboardShortcut?
    var focusLink: FocusLink?
    var isFocusRequested = false
    var scroll: ScrollController?
}

struct KeyHandlerEntry: Sendable {
    var node: NodeID
    var owner: NodeID?
    var handler: KeyHandler
}

struct FocusTarget: Sendable {
    var node: NodeID
    var owner: NodeID?
    /// Absolute cells of the target, not clipped.
    var frame: TerminalRect
    /// The part of the target that is on screen.
    var visible: TerminalRect
    var keyHandler: KeyHandler?
    /// Indices into `InteractionSnapshot.keyHandlers` of the enclosing handlers, nearest first.
    var chain: [Int]
    var pasteHandler: (@Sendable (String) -> Void)?
    var activation: NodeAction?
    var link: FocusLink?
    var isRequested: Bool
    /// Index into `InteractionSnapshot.scrollTargets` of the nearest enclosing scroll view.
    var scroll: Int?
}

struct ShortcutEntry: Sendable {
    var shortcut: KeyboardShortcut
    var node: NodeID
    var owner: NodeID?
    var action: NodeAction
}

struct ScrollTarget: Sendable {
    var node: NodeID
    /// Absolute cells of the viewport, not clipped.
    var frame: TerminalRect
    /// The part of the viewport that is on screen.
    var visible: TerminalRect
    var controller: ScrollController
}

struct MouseHandlerEntry: Sendable {
    var node: NodeID
    var owner: NodeID?
    var frame: TerminalRect
    var visible: TerminalRect
    var handler: MouseEventHandler
}

/// Everything the scene host needs to route input, captured from one painted frame.
struct InteractionSnapshot: Sendable {
    var focusTargets: [FocusTarget] = []
    var keyHandlers: [KeyHandlerEntry] = []
    var mouseHandlers: [MouseHandlerEntry] = []
    var shortcuts: [ShortcutEntry] = []
    var scrollTargets: [ScrollTarget] = []
}

/// Builds an `InteractionSnapshot` while the tree is painted.
struct InteractionCollector {
    var snapshot = InteractionSnapshot()
    private var keyStack: [Int] = []
    private var scrollStack: [Int] = []

    /// Records `node` and returns what must be popped after its children were visited.
    mutating func enter(_ node: ViewNode, frame: TerminalRect, visible: TerminalRect) -> Scope {
        guard let interaction = node.interaction else { return Scope() }
        var scope = Scope()
        if interaction.isFocusable {
            var target = target(node, interaction, frame: frame)
            target.visible = visible
            snapshot.focusTargets.append(target)
            if let shortcut = interaction.shortcut, let action = interaction.activation {
                let entry = ShortcutEntry(shortcut: shortcut, node: node.id, owner: node.ownerID, action: action)
                snapshot.shortcuts.append(entry)
            }
        } else if let handler = interaction.keyHandler {
            snapshot.keyHandlers.append(KeyHandlerEntry(node: node.id, owner: node.ownerID, handler: handler))
            keyStack.append(snapshot.keyHandlers.count - 1)
            scope.poppedKeyHandler = true
        }
        if let mouseHandler = interaction.mouseHandler {
            let entry = MouseHandlerEntry(
                node: node.id, owner: node.ownerID, frame: frame, visible: visible, handler: mouseHandler
            )
            snapshot.mouseHandlers.append(entry)
        }
        if let controller = interaction.scroll {
            let target = ScrollTarget(node: node.id, frame: frame, visible: visible, controller: controller)
            snapshot.scrollTargets.append(target)
            scrollStack.append(snapshot.scrollTargets.count - 1)
            scope.poppedScroll = true
        }
        return scope
    }

    mutating func leave(_ scope: Scope) {
        if scope.poppedKeyHandler { keyStack.removeLast() }
        if scope.poppedScroll { scrollStack.removeLast() }
    }

    private func target(_ node: ViewNode, _ interaction: NodeInteraction, frame: TerminalRect) -> FocusTarget {
        FocusTarget(
            node: node.id,
            owner: node.ownerID,
            frame: frame,
            visible: frame,
            keyHandler: interaction.keyHandler,
            chain: keyStack.reversed(),
            pasteHandler: interaction.pasteHandler,
            activation: interaction.activation,
            link: interaction.focusLink,
            isRequested: interaction.isFocusRequested,
            scroll: scrollStack.last
        )
    }

    struct Scope {
        var poppedKeyHandler = false
        var poppedScroll = false
    }
}

/// A task a `.task` modifier asks the scene host to run.
struct TaskStart: Sendable {
    var node: NodeID
    var owner: NodeID?
    var priority: TaskPriority
    var operation: @Sendable () async -> Void
}

/// Work a render pass hands to the scene host, in the order it must happen.
enum LifecycleEffect: Sendable {
    case run(owner: NodeID?, action: @Sendable () -> Void)
    case startTask(TaskStart)
    case cancelTask(node: NodeID)
    /// Drop the stored state of unmounted nodes. Sent after their disappear actions.
    case release([NodeID])
}
