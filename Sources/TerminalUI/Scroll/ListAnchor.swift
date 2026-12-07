/// How far a lazy list realizes rows around its viewport, in viewport heights.
public enum LazyListMetrics {
    /// Rows within this many viewports above and below the viewport are realized.
    public static let lazyMargin = 1.5
    /// Realized rows further than this many viewports from the viewport are released with their state.
    public static let lazyKeep = 4.0

    static func rows(_ viewports: Double, of viewportRows: Int) -> Int {
        Int((Double(viewportRows) * viewports).rounded(.up))
    }
}

/// A row that was on screen in the previous layout.
struct CarriedRow: Equatable {
    /// Index of the row in the list.
    var index: Int
    /// Row of the viewport its top was on. Negative when the row started above the viewport.
    var row: Int
}

/// The difference between two key lists, found from both ends.
///
/// Keys that are equal at the start and at the end of both lists are skipped by comparison alone. Only the
/// keys between them are hashed, so everything but the two scans costs `O(edit)`.
struct ListDiff {
    let oldCount: Int
    let newCount: Int
    /// Length of the common prefix.
    let prefix: Int
    /// Length of the common suffix after the prefix.
    let suffix: Int
    private let oldKeys: [AnyHashable]
    /// New index of every key in the changed middle of the new list.
    private let newMiddle: [AnyHashable: Int]

    init(old: [AnyHashable], new: [AnyHashable]) {
        let shorter = min(old.count, new.count)
        var head = 0
        while head < shorter, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < shorter - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        var middle: [AnyHashable: Int] = [:]
        for index in head..<(new.count - tail) {
            middle[new[index]] = index
        }
        self.oldCount = old.count
        self.newCount = new.count
        self.prefix = head
        self.suffix = tail
        self.oldKeys = old
        self.newMiddle = middle
    }

    var isIdentity: Bool { oldCount == newCount && prefix == oldCount }

    /// Where the row at `index` of the old list is in the new list, or `nil` when it was removed.
    func newIndex(ofOld index: Int) -> Int? {
        guard index >= 0, index < oldCount else { return nil }
        if index < prefix { return index }
        if index >= oldCount - suffix { return index + newCount - oldCount }
        return newMiddle[oldKeys[index]]
    }
}

/// Picks the row that stays still when a list changes.
///
/// After rows are inserted, removed, or moved, some of the rows that were visible are still in the list.
/// Among them, the rows that kept their relative order form a longest increasing subsequence of their new
/// indices; rows outside it were moved. The topmost row of that subsequence is the anchor: the list is laid
/// out so that its top stays on the same viewport row.
public enum ListAnchor {
    /// Positions in `values` of one longest strictly increasing subsequence, in increasing order.
    /// Patience sorting with predecessor links: `O(n log n)`.
    public static func longestIncreasingSubsequence(_ values: [Int]) -> [Int] {
        // tails[length - 1] is the position of the smallest value that ends a subsequence of that length.
        var tails: [Int] = []
        var predecessors = Array(repeating: -1, count: values.count)
        for (position, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if values[tails[middle]] < value {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            if low > 0 { predecessors[position] = tails[low - 1] }
            if low == tails.count {
                tails.append(position)
            } else {
                tails[low] = position
            }
        }
        var result: [Int] = []
        var position = tails.last ?? -1
        while position >= 0 {
            result.append(position)
            position = predecessors[position]
        }
        return result.reversed()
    }

    /// The topmost carried row that kept its place in the order. `carried` is in the old screen order.
    static func choose(_ carried: [CarriedRow]) -> CarriedRow? {
        longestIncreasingSubsequence(carried.map(\.index)).first.map { carried[$0] }
    }
}
