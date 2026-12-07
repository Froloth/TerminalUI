/// Integer cell coordinate in a terminal grid, origin at top-left `(0, 0)`.
public struct TerminalPoint: Sendable, Hashable, Codable {
    public static let zero = Self(x: 0, y: 0)

    public var x: Int
    public var y: Int

    public init(x: Int = 0, y: Int = 0) {
        self.x = x
        self.y = y
    }
}

/// Integer cell dimensions in columns (`width`) and rows (`height`).
public struct TerminalSize: Sendable, Hashable, Codable {
    public static let zero = Self(width: 0, height: 0)

    public var width: Int
    public var height: Int

    public var area: Int { width * height }

    public init(width: Int = 0, height: Int = 0) {
        self.width = max(0, width)
        self.height = max(0, height)
    }
}

/// Integer cell rectangle in terminal coordinates.
public struct TerminalRect: Sendable, Hashable, Codable {
    public static let zero = Self(origin: .zero, size: .zero)

    public var origin: TerminalPoint
    public var size: TerminalSize

    public var width: Int { size.width }
    public var height: Int { size.height }
    public var minX: Int { origin.x }
    public var minY: Int { origin.y }
    public var maxX: Int { origin.x + size.width }
    public var maxY: Int { origin.y + size.height }
    public var isEmpty: Bool { size.width == 0 || size.height == 0 }

    public init(origin: TerminalPoint = .zero, size: TerminalSize = .zero) {
        self.origin = origin
        self.size = size
    }

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.origin = TerminalPoint(x: x, y: y)
        self.size = TerminalSize(width: width, height: height)
    }

    public func contains(_ point: TerminalPoint) -> Bool {
        point.x >= minX && point.x < maxX && point.y >= minY && point.y < maxY
    }

    public func intersection(_ other: Self) -> Self {
        let left = max(minX, other.minX)
        let top = max(minY, other.minY)
        let right = min(maxX, other.maxX)
        let bottom = min(maxY, other.maxY)
        guard right > left, bottom > top else { return .zero }
        return Self(x: left, y: top, width: right - left, height: bottom - top)
    }

    public func inset(by insets: EdgeInsets) -> Self {
        Self(
            x: minX + insets.leading,
            y: minY + insets.top,
            width: max(0, width - insets.horizontal),
            height: max(0, height - insets.vertical)
        )
    }
}

/// Layout axis for stacks and scrolling.
public enum Axis: String, Sendable, Hashable, CaseIterable, Codable {
    case horizontal
    case vertical

    public struct Set: OptionSet, Sendable, Hashable {
        public var rawValue: UInt8

        public static let horizontal = Self(rawValue: 1 << 0)
        public static let vertical = Self(rawValue: 1 << 1)
        public static let all: Self = [.horizontal, .vertical]

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }
    }
}

/// Rectangular edges for padding and alignment.
public enum Edge: String, Sendable, Hashable, CaseIterable, Codable {
    case top
    case leading
    case bottom
    case trailing

    public struct Set: OptionSet, Sendable, Hashable {
        public var rawValue: UInt8

        public static let top = Self(rawValue: 1 << 0)
        public static let leading = Self(rawValue: 1 << 1)
        public static let bottom = Self(rawValue: 1 << 2)
        public static let trailing = Self(rawValue: 1 << 3)
        public static let horizontal: Self = [.leading, .trailing]
        public static let vertical: Self = [.top, .bottom]
        public static let all: Self = [.top, .leading, .bottom, .trailing]

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }
    }
}

/// Cell insets around a rectangle.
public struct EdgeInsets: Sendable, Hashable, Codable {
    public static let zero = Self(top: 0, leading: 0, bottom: 0, trailing: 0)

    public var top: Int
    public var leading: Int
    public var bottom: Int
    public var trailing: Int

    public var horizontal: Int { leading + trailing }
    public var vertical: Int { top + bottom }

    public init(top: Int = 0, leading: Int = 0, bottom: Int = 0, trailing: Int = 0) {
        self.top = max(0, top)
        self.leading = max(0, leading)
        self.bottom = max(0, bottom)
        self.trailing = max(0, trailing)
    }

    public init(_ edges: Edge.Set = .all, _ length: Int) {
        let clamped = max(0, length)
        self.top = edges.contains(.top) ? clamped : 0
        self.leading = edges.contains(.leading) ? clamped : 0
        self.bottom = edges.contains(.bottom) ? clamped : 0
        self.trailing = edges.contains(.trailing) ? clamped : 0
    }
}

public enum HorizontalAlignment: Sendable, Hashable, Codable {
    case leading
    case center
    case trailing

    public func offset(containerWidth: Int, childWidth: Int) -> Int {
        switch self {
        case .leading: 0
        case .center: (containerWidth - childWidth) / 2
        case .trailing: containerWidth - childWidth
        }
    }
}

public enum VerticalAlignment: Sendable, Hashable, Codable {
    case top
    case center
    case bottom

    public func offset(containerHeight: Int, childHeight: Int) -> Int {
        switch self {
        case .top: 0
        case .center: (containerHeight - childHeight) / 2
        case .bottom: containerHeight - childHeight
        }
    }
}

public struct Alignment: Sendable, Hashable, Codable {
    public var horizontal: HorizontalAlignment
    public var vertical: VerticalAlignment

    public static let topLeading = Self(horizontal: .leading, vertical: .top)
    public static let top = Self(horizontal: .center, vertical: .top)
    public static let topTrailing = Self(horizontal: .trailing, vertical: .top)
    public static let leading = Self(horizontal: .leading, vertical: .center)
    public static let center = Self(horizontal: .center, vertical: .center)
    public static let trailing = Self(horizontal: .trailing, vertical: .center)
    public static let bottomLeading = Self(horizontal: .leading, vertical: .bottom)
    public static let bottom = Self(horizontal: .center, vertical: .bottom)
    public static let bottomTrailing = Self(horizontal: .trailing, vertical: .bottom)

    public init(horizontal: HorizontalAlignment, vertical: VerticalAlignment) {
        self.horizontal = horizontal
        self.vertical = vertical
    }

    public func origin(in container: TerminalRect, for child: TerminalSize) -> TerminalPoint {
        TerminalPoint(
            x: container.minX + horizontal.offset(containerWidth: container.width, childWidth: child.width),
            y: container.minY + vertical.offset(containerHeight: container.height, childHeight: child.height)
        )
    }
}

public struct UnitPoint: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public static let zero = Self(x: 0, y: 0)
    public static let center = Self(x: 0.5, y: 0.5)
    public static let topLeading = Self(x: 0, y: 0)
    public static let top = Self(x: 0.5, y: 0)
    public static let topTrailing = Self(x: 1, y: 0)
    public static let leading = Self(x: 0, y: 0.5)
    public static let trailing = Self(x: 1, y: 0.5)
    public static let bottomLeading = Self(x: 0, y: 1)
    public static let bottom = Self(x: 0.5, y: 1)
    public static let bottomTrailing = Self(x: 1, y: 1)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Safe bounded sentinel avoiding integer overflow in terminal layout arithmetic.
public enum LayoutLimits {
    public static let infinityDimension = 1_000_000
}

/// Proposed size in whole cells, matching SwiftUI's `ProposedViewSize` (`nil` = ideal).
public struct ProposedViewSize: Sendable, Hashable, Codable {
    public static let zero = Self(width: 0, height: 0)
    public static let unspecified = Self(width: nil, height: nil)
    public static let infinity = Self(
        width: LayoutLimits.infinityDimension,
        height: LayoutLimits.infinityDimension
    )

    public var width: Int?
    public var height: Int?

    public init(width: Int? = nil, height: Int? = nil) {
        self.width = width.map(Self.clampDimension)
        self.height = height.map(Self.clampDimension)
    }

    public init(_ size: TerminalSize) {
        self.init(width: size.width, height: size.height)
    }

    public func replacingUnspecifiedDimensions(
        by size: TerminalSize = TerminalSize(width: 10, height: 10)
    ) -> TerminalSize {
        TerminalSize(width: width ?? size.width, height: height ?? size.height)
    }

    public static func clampDimension(_ value: Int) -> Int {
        min(max(0, value), LayoutLimits.infinityDimension)
    }
}
