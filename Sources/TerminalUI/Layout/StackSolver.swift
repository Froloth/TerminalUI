/// Distributes the length of a stack among its subviews.
///
/// Subviews are served by layout priority, highest first. Lower priorities keep their minimum length in
/// reserve. Inside one priority the least flexible subview (smallest `max - min`) is served first, and each
/// is offered an equal share of what is still unclaimed: `remaining / remainingCount`. Because the share is
/// recomputed after every subview, cells a subview declines and the remainder of the division go to the
/// subviews after it, and no cell is dropped.
struct StackSolver {
    struct Solution {
        var sizes: [TerminalSize]
        var total: TerminalSize
    }

    private struct Probe {
        var index: Int
        var priority: Double
        var minimum: Int
        var flexibility: Int
    }

    let axis: Axis
    let spacing: Int

    func solve(proposal: ProposedViewSize, subviews: LayoutSubviews) -> Solution {
        guard !subviews.isEmpty else { return Solution(sizes: [], total: .zero) }
        let minor = proposal.dimension(axis.cross)
        let gaps = spacing * (subviews.count - 1)
        var sizes: [TerminalSize]
        if let major = proposal.dimension(axis) {
            sizes = distribute(LayoutMath.subtract(major, gaps), minor: minor, subviews: subviews)
        } else {
            sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(axis: axis, major: nil, minor: minor)) }
        }
        var length = gaps
        var breadth = 0
        for size in sizes {
            length = LayoutMath.add(length, size.dimension(axis))
            breadth = max(breadth, size.dimension(axis.cross))
        }
        sizes = sizes.map(Self.clamped)
        return Solution(sizes: sizes, total: TerminalSize(axis: axis, major: length, minor: breadth))
    }

    /// Positions the subviews of a solved stack inside `bounds`.
    func place(_ solution: Solution, in bounds: TerminalRect, alignment: Alignment, subviews: LayoutSubviews) {
        let minor = bounds.size.dimension(axis.cross)
        var cursor = 0
        for (offset, subview) in subviews.enumerated() {
            let size = solution.sizes[offset]
            let breadth = size.dimension(axis.cross)
            let lead: Int
            switch axis {
            case .horizontal: lead = alignment.vertical.offset(containerHeight: minor, childHeight: breadth)
            case .vertical: lead = alignment.horizontal.offset(containerWidth: minor, childWidth: breadth)
            }
            let local = TerminalPoint(axis: axis, major: cursor, minor: lead)
            subview.place(at: local.offset(by: bounds.origin), proposal: ProposedViewSize(size))
            cursor += size.dimension(axis) + spacing
        }
    }

    private static func clamped(_ size: TerminalSize) -> TerminalSize {
        TerminalSize(width: LayoutMath.clamp(size.width), height: LayoutMath.clamp(size.height))
    }

    private func distribute(_ available: Int, minor: Int?, subviews: LayoutSubviews) -> [TerminalSize] {
        let probes = subviews.indices.map { probe(subviews[$0], index: $0, minor: minor) }
        var sizes = Array(repeating: TerminalSize.zero, count: subviews.count)
        var unclaimed = available
        var reserved = probes.reduce(0) { LayoutMath.add($0, $1.minimum) }
        for group in Self.groups(probes) {
            reserved = max(0, reserved - group.reduce(0) { LayoutMath.add($0, $1.minimum) })
            var share = LayoutMath.subtract(unclaimed, reserved)
            for (served, probe) in group.enumerated() {
                let offer = share / (group.count - served)
                let size = subviews[probe.index].sizeThatFits(ProposedViewSize(axis: axis, major: offer, minor: minor))
                sizes[probe.index] = size
                share = LayoutMath.subtract(share, size.dimension(axis))
                unclaimed = LayoutMath.subtract(unclaimed, size.dimension(axis))
            }
        }
        return sizes
    }

    /// The three probes of a subview: minimum, maximum, and from them its flexibility.
    private func probe(_ subview: LayoutSubview, index: Int, minor: Int?) -> Probe {
        let minimum = subview.sizeThatFits(ProposedViewSize(axis: axis, major: 0, minor: minor)).dimension(axis)
        let unbounded = ProposedViewSize(axis: axis, major: LayoutMath.infinity, minor: minor)
        let maximum = subview.sizeThatFits(unbounded).dimension(axis)
        return Probe(
            index: index, priority: subview.priority, minimum: minimum, flexibility: max(0, maximum - minimum)
        )
    }

    /// Probes grouped by priority, highest first, each group ordered from least to most flexible.
    private static func groups(_ probes: [Probe]) -> [[Probe]] {
        let ordered = probes.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.flexibility != rhs.flexibility { return lhs.flexibility < rhs.flexibility }
            return lhs.index < rhs.index
        }
        var groups: [[Probe]] = []
        for probe in ordered {
            if let last = groups.indices.last, groups[last][0].priority == probe.priority {
                groups[last].append(probe)
            } else {
                groups.append([probe])
            }
        }
        return groups
    }
}
