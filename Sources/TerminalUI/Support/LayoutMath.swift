extension Int {
    /// Unbounded layout dimension, the integer-cell counterpart of a floating-point infinity in proposals.
    public static var infinity: Int { LayoutLimits.infinityDimension }
}

/// Saturating arithmetic on cell dimensions. A dimension at the sentinel stays at the sentinel.
enum LayoutMath {
    static let infinity = LayoutLimits.infinityDimension

    static func clamp(_ value: Int) -> Int {
        min(max(0, value), infinity)
    }

    static func add(_ lhs: Int, _ rhs: Int) -> Int {
        lhs >= infinity || rhs >= infinity ? infinity : clamp(lhs + rhs)
    }

    static func subtract(_ value: Int, _ amount: Int) -> Int {
        value >= infinity ? infinity : max(0, value - amount)
    }

    static func subtract(_ value: Int?, _ amount: Int) -> Int? {
        value.map { subtract($0, amount) }
    }

    static func bounded(_ value: Int, lower: Int?, upper: Int?) -> Int {
        var result = value
        if let upper { result = min(result, upper) }
        if let lower { result = max(result, lower) }
        return result
    }
}

extension Axis {
    var cross: Axis { self == .horizontal ? .vertical : .horizontal }
}

extension ProposedViewSize {
    init(axis: Axis, major: Int?, minor: Int?) {
        switch axis {
        case .horizontal: self.init(width: major, height: minor)
        case .vertical: self.init(width: minor, height: major)
        }
    }

    func dimension(_ axis: Axis) -> Int? {
        axis == .horizontal ? width : height
    }

    func inset(by insets: EdgeInsets) -> Self {
        Self(
            width: LayoutMath.subtract(width, insets.horizontal),
            height: LayoutMath.subtract(height, insets.vertical)
        )
    }
}

extension TerminalSize {
    init(axis: Axis, major: Int, minor: Int) {
        switch axis {
        case .horizontal: self.init(width: major, height: minor)
        case .vertical: self.init(width: minor, height: major)
        }
    }

    func dimension(_ axis: Axis) -> Int {
        axis == .horizontal ? width : height
    }

    func expanded(by insets: EdgeInsets) -> Self {
        Self(
            width: LayoutMath.add(width, insets.horizontal),
            height: LayoutMath.add(height, insets.vertical)
        )
    }
}

extension TerminalPoint {
    init(axis: Axis, major: Int, minor: Int) {
        switch axis {
        case .horizontal: self.init(x: major, y: minor)
        case .vertical: self.init(x: minor, y: major)
        }
    }

    func offset(by other: Self) -> Self {
        Self(x: x + other.x, y: y + other.y)
    }
}

extension TerminalRect {
    func offset(by point: TerminalPoint) -> Self {
        Self(origin: origin.offset(by: point), size: size)
    }

    func union(_ other: Self) -> Self {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let left = min(minX, other.minX)
        let top = min(minY, other.minY)
        return Self(x: left, y: top, width: max(maxX, other.maxX) - left, height: max(maxY, other.maxY) - top)
    }
}

/// A type-erased identifier that can cross isolation domains.
public struct AnyID: Hashable, Sendable {
    public let base: any Hashable & Sendable

    public init<ID: Hashable & Sendable>(_ base: ID) {
        self.base = (base as? Self)?.base ?? base
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hashable == rhs.hashable
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(hashable)
    }

    var hashable: AnyHashable { AnyHashable(base) }
}
