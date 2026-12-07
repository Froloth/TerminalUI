/// Pure lookups on the input targets of one painted frame.
extension InteractionSnapshot {
    func target(_ node: NodeID?) -> FocusTarget? {
        guard let node else { return nil }
        return focusTargets.first { $0.node == node }
    }

    /// The targets whose focus binding asks for focus right now, read from live state.
    var liveRequests: Set<NodeID> {
        Set(focusTargets.filter { $0.link?.isRequested() ?? false }.map(\.node))
    }

    /// The node that has focus once the focus bindings of the frame are honored.
    ///
    /// `known` holds the requests the host has already acted on. A target that asks for focus and is not
    /// among them was set by the app, and it takes focus. Otherwise the focused target keeps focus while
    /// its binding still asks for it, or while it has no binding at all; a focused target whose binding
    /// stopped asking, or that left the frame, loses focus. Nothing is focused on its own.
    func resolvedFocus(current: NodeID?, known: Set<NodeID>) -> NodeID? {
        let requested = focusTargets.filter(\.isRequested)
        if let fresh = requested.first(where: { $0.node != current && !known.contains($0.node) }) {
            return fresh.node
        }
        guard let focused = target(current) else { return requested.first?.node }
        if focused.link == nil || focused.isRequested { return focused.node }
        return requested.first?.node
    }

    /// The target Tab moves to from `current`, in tree order, wrapping at the ends.
    func focusTarget(after current: NodeID?, forward: Bool) -> FocusTarget? {
        guard !focusTargets.isEmpty else { return nil }
        guard let position = focusTargets.firstIndex(where: { $0.node == current }) else {
            return forward ? focusTargets.first : focusTargets.last
        }
        let count = focusTargets.count
        return focusTargets[(position + (forward ? 1 : count - 1)) % count]
    }

    /// The topmost focus target drawn at `point`.
    func focusTarget(at point: TerminalPoint) -> FocusTarget? {
        focusTargets.last { $0.visible.contains(point) }
    }

    /// The innermost scroll view drawn at `point`.
    func scrollTarget(at point: TerminalPoint) -> ScrollTarget? {
        scrollTargets.last { $0.visible.contains(point) }
    }

    /// The scroll view keys act on: the one around the focused target, or the first one on screen.
    func scrollTarget(near target: FocusTarget?) -> ScrollTarget? {
        if let index = target?.scroll, scrollTargets.indices.contains(index) {
            return scrollTargets[index]
        }
        return scrollTargets.first { !$0.visible.isEmpty }
    }

    /// Asks the scroll view around `target` to bring it into view.
    func reveal(_ target: FocusTarget) {
        guard let index = target.scroll, scrollTargets.indices.contains(index) else { return }
        let scroll = scrollTargets[index]
        let origin = TerminalPoint(x: -scroll.frame.minX, y: -scroll.frame.minY)
        scroll.controller.send(.reveal(target.frame.offset(by: origin)))
    }
}
