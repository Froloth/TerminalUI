/// Input routing.
extension SceneHostActor {
    static let wheelLines = 3

    private static let scrollKeys: [KeyEquivalent: ScrollMotion] = [
        .upArrow: .lines(-1),
        .downArrow: .lines(1),
        .pageUp: .pages(-1),
        .pageDown: .pages(1),
        .home: .toStart,
        .end: .toEnd
    ]

    func dispatch(_ event: TerminalEvent) {
        switch event {
        case .key(let press): route(press)
        case .paste(let text): paste(text)
        case .mouse(let mouse): route(mouse)
        case .resize(let next): resize(to: next)
        case .focusGained, .focusLost: break
        }
    }

    /// A key goes to the focused control and then to the `onKeyPress` handlers around it. With nothing
    /// focused it goes to every handler in the scene, the deepest first. After that come keyboard
    /// shortcuts, focus movement, and scrolling. The first taker ends the search.
    private func route(_ press: KeyPress) {
        let target = snapshot.target(focus)
        if let target {
            if deliver(press, to: target) { return }
        } else if deliverToHandlers(press) {
            return
        }
        if let entry = snapshot.shortcuts.first(where: { $0.shortcut.matches(press) }) {
            activate(entry.action, node: entry.node, owner: entry.owner)
            return
        }
        if moveFocus(press) { return }
        guard press.modifiers.isEmpty, let motion = Self.scrollKeys[press.key] else { return }
        snapshot.scrollTarget(near: target)?.controller.send(motion)
    }

    private func deliver(_ press: KeyPress, to target: FocusTarget) -> Bool {
        if let handler = target.keyHandler, handle(press, with: handler, owner: target.owner) { return true }
        if let action = target.activation, press.modifiers.isEmpty, press.key == .return || press.key == .space {
            activate(action, node: target.node, owner: target.owner)
            return true
        }
        for index in target.chain where snapshot.keyHandlers.indices.contains(index) {
            let entry = snapshot.keyHandlers[index]
            if handle(press, with: entry.handler, owner: entry.owner) { return true }
        }
        return false
    }

    private func deliverToHandlers(_ press: KeyPress) -> Bool {
        for entry in snapshot.keyHandlers.reversed() where handle(press, with: entry.handler, owner: entry.owner) {
            return true
        }
        return false
    }

    private func handle(_ press: KeyPress, with handler: KeyHandler, owner: NodeID?) -> Bool {
        GraphContext.perform(as: owner) { handler(press) } == .handled
    }

    /// Tab and Shift-Tab move focus through the focus targets in tree order.
    private func moveFocus(_ press: KeyPress) -> Bool {
        let isBackward = press.key == .backtab || (press.key == .tab && press.modifiers == .shift)
        let isForward = press.key == .tab && press.modifiers.isEmpty
        guard isForward || isBackward else { return false }
        guard let target = snapshot.focusTarget(after: focus, forward: isForward) else { return false }
        focusTarget(target)
        return true
    }

    private func focusTarget(_ target: FocusTarget) {
        snapshot.reveal(target)
        guard target.node != focus else { return }
        setFocus(target.node, leaving: snapshot)
        needsRender = true
    }

    private func paste(_ text: String) {
        guard let target = snapshot.target(focus), let handler = target.pasteHandler else { return }
        GraphContext.perform(as: target.owner) { handler(text) }
    }

    /// Sends hit mouse events to innermost `.onMouseEvent` handlers first; unhandled clicks focus and
    /// activate controls and unhandled wheels scroll the innermost scroll view under the pointer.
    private func route(_ mouse: MouseEvent) {
        for entry in snapshot.mouseHandlers.reversed() where entry.visible.contains(mouse.location) {
            if GraphContext.perform(as: entry.owner, { entry.handler(mouse, entry.frame) }) {
                return
            }
        }
        switch mouse.button {
        case .wheelUp:
            snapshot.scrollTarget(at: mouse.location)?.controller.send(.lines(-Self.wheelLines))
        case .wheelDown:
            snapshot.scrollTarget(at: mouse.location)?.controller.send(.lines(Self.wheelLines))
        case .left where mouse.kind == .down:
            guard let target = snapshot.focusTarget(at: mouse.location) else { return }
            focusTarget(target)
            if let action = target.activation {
                activate(action, node: target.node, owner: target.owner)
            }
        default:
            break
        }
    }

    private func resize(to next: TerminalSize) {
        guard next != size else { return }
        size = next
        needsRender = true
    }
}
