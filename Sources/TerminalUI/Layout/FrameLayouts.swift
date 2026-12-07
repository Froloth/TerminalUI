/// A frame with a fixed width, height, or both.
struct FixedFrameElement: UnaryElement {
    let width: Int?
    let height: Int?
    let alignment: Alignment

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let child = group(node, graph).sizeThatFits(childProposal(proposal))
        return TerminalSize(width: width ?? child.width, height: height ?? child.height)
    }

    func placeChildren(in size: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let bounds = TerminalRect(origin: .zero, size: size)
        group(node, graph).place(in: bounds, alignment: alignment, proposal: childProposal(proposal))
    }

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: width ?? proposal.width, height: height ?? proposal.height)
    }
}

/// The limits of a flexible frame along one axis, normalized so that `minimum <= ideal <= maximum`.
struct FrameLimits: Sendable {
    let minimum: Int?
    let ideal: Int?
    let maximum: Int?

    init(minimum: Int?, ideal: Int?, maximum: Int?) {
        let lower = minimum.map(LayoutMath.clamp)
        let upper = maximum.map { max(LayoutMath.clamp($0), lower ?? 0) }
        self.minimum = lower
        self.maximum = upper
        self.ideal = ideal.map { LayoutMath.bounded(LayoutMath.clamp($0), lower: lower, upper: upper) }
    }

    /// What the content is offered: the proposal, or the ideal when there is none, kept inside the limits.
    func proposal(_ proposed: Int?) -> Int? {
        guard let value = proposed ?? ideal else { return nil }
        return LayoutMath.bounded(value, lower: minimum, upper: maximum)
    }

    /// The frame's own length given what the content took.
    func length(child: Int, proposed: Int?) -> Int {
        if proposed == nil, let ideal { return ideal }
        let target = proposed ?? child
        switch (minimum, maximum) {
        case (nil, nil): return child
        case let (lower?, upper?): return LayoutMath.bounded(target, lower: lower, upper: upper)
        case let (lower?, nil): return max(lower, min(child, target))
        case let (nil, upper?): return min(upper, max(child, target))
        }
    }
}

/// A frame with minimum, ideal, and maximum lengths.
struct FlexibleFrameElement: UnaryElement {
    let horizontal: FrameLimits
    let vertical: FrameLimits
    let alignment: Alignment

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        let child = group(node, graph).sizeThatFits(childProposal(proposal))
        return TerminalSize(
            width: horizontal.length(child: child.width, proposed: proposal.width),
            height: vertical.length(child: child.height, proposed: proposal.height)
        )
    }

    func placeChildren(in size: TerminalSize, proposal _: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        let bounds = TerminalRect(origin: .zero, size: size)
        group(node, graph).place(in: bounds, alignment: alignment, proposal: childProposal(ProposedViewSize(size)))
    }

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: horizontal.proposal(proposal.width), height: vertical.proposal(proposal.height))
    }
}

/// Lets the content take its ideal size along the chosen axes, whatever is proposed.
struct FixedSizeElement: UnaryElement {
    let horizontal: Bool
    let vertical: Bool

    func sizeThatFits(_ proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) -> TerminalSize {
        group(node, graph).sizeThatFits(childProposal(proposal))
    }

    func placeChildren(in _: TerminalSize, proposal: ProposedViewSize, node: ViewNode, graph: ViewGraph) {
        group(node, graph).place(at: .zero, proposal: childProposal(proposal))
    }

    private func childProposal(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: horizontal ? nil : proposal.width, height: vertical ? nil : proposal.height)
    }
}

extension View {
    /// Positions this view in a frame of the given size. A `nil` dimension follows the view.
    public func frame(width: Int? = nil, height: Int? = nil, alignment: Alignment = .center) -> some View {
        let element = FixedFrameElement(
            width: width.map(LayoutMath.clamp), height: height.map(LayoutMath.clamp), alignment: alignment
        )
        return UnaryView(content: self, element: element)
    }

    /// Positions this view in a frame with flexible limits. `Int.infinity` as a maximum makes the frame take
    /// all the space it is offered.
    public func frame(
        minWidth: Int? = nil,
        idealWidth: Int? = nil,
        maxWidth: Int? = nil,
        minHeight: Int? = nil,
        idealHeight: Int? = nil,
        maxHeight: Int? = nil,
        alignment: Alignment = .center
    ) -> some View {
        let element = FlexibleFrameElement(
            horizontal: FrameLimits(minimum: minWidth, ideal: idealWidth, maximum: maxWidth),
            vertical: FrameLimits(minimum: minHeight, ideal: idealHeight, maximum: maxHeight),
            alignment: alignment
        )
        return UnaryView(content: self, element: element)
    }

    /// Fixes this view at its ideal size along the chosen axes.
    public func fixedSize(horizontal: Bool = true, vertical: Bool = true) -> some View {
        UnaryView(content: self, element: FixedSizeElement(horizontal: horizontal, vertical: vertical))
    }
}
