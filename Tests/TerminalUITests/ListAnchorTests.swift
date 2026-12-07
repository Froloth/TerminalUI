@testable import TerminalUI
import Testing

/// Tall rows come in two lines, so a row can be cut by the top of the viewport.
private struct Journal: View {
    let store: ObservableStore<[Int]>

    var body: some View {
        List(store.state, id: \.self) { item in
            Text(item.isMultiple(of: 5) ? "item \(item)\n  more \(item)" : "item \(item)")
        }
    }
}

/// A row that is at least partly on screen: the item and the viewport row of its top.
private struct Shown: Equatable {
    var item: Int
    var row: Int
}

@Suite("List anchoring")
struct ListAnchorTests {
    static let height = 10

    private static func shown(_ renderer: TestRenderer) async -> [Shown] {
        var result: [Shown] = []
        for row in 0..<height {
            let line = await renderer.line(row)
            if line.hasPrefix("item "), let item = Int(line.dropFirst(5)) {
                result.append(Shown(item: item, row: row))
            } else if row == 0, line.hasPrefix("  more "), let item = Int(line.dropFirst(7)) {
                result.append(Shown(item: item, row: -1))
            }
        }
        return result
    }

    /// Applies a few random insertions, removals, and moves around and inside the visible rows.
    private static func edit(_ items: [Int], visible: [Int], using generator: inout SeededGenerator) -> [Int] {
        var result = items
        for step in 0..<Int.random(in: 1...4, using: &generator) {
            let first = result.firstIndex { visible.contains($0) } ?? 0
            let fresh = 10_000 + step * 100
            switch Int.random(in: 0..<6, using: &generator) {
            case 0: insertAbove(&result, first: first, fresh: fresh, using: &generator)
            case 1: removeAbove(&result, first: first, using: &generator)
            case 2: result.insert(fresh, at: min(result.count, first + Int.random(in: 0...12, using: &generator)))
            case 3: removeVisible(&result, visible: visible, using: &generator)
            case 4: moveVisible(&result, visible: visible, using: &generator)
            default: result.removeLast(Int.random(in: 1...30, using: &generator))
            }
        }
        return result
    }

    private static func insertAbove(
        _ items: inout [Int], first: Int, fresh: Int, using generator: inout SeededGenerator
    ) {
        for offset in 0..<Int.random(in: 1...20, using: &generator) {
            items.insert(fresh + offset, at: Int.random(in: 0...first, using: &generator))
        }
    }

    private static func removeAbove(_ items: inout [Int], first: Int, using generator: inout SeededGenerator) {
        for _ in 0..<min(first, Int.random(in: 1...20, using: &generator)) {
            items.remove(at: Int.random(in: 0..<max(1, first), using: &generator))
        }
    }

    private static func removeVisible(
        _ items: inout [Int], visible: [Int], using generator: inout SeededGenerator
    ) {
        let survivors = visible.filter(items.contains)
        guard survivors.count > 2, let victim = survivors.randomElement(using: &generator) else { return }
        items.removeAll { $0 == victim }
    }

    private static func moveVisible(_ items: inout [Int], visible: [Int], using generator: inout SeededGenerator) {
        guard let moved = visible.filter(items.contains).randomElement(using: &generator) else { return }
        items.removeAll { $0 == moved }
        items.insert(moved, at: Int.random(in: 0...items.count, using: &generator))
    }

    @Test("The topmost visible row that kept its place stays on its screen row", arguments: 0..<120)
    func anchoring(seed: Int) async throws {
        var generator = SeededGenerator(seed: UInt64(seed))
        let store = ObservableStore(Array(0..<400))
        let renderer = await TestRenderer.start(Journal(store: store), size: cells(16, Self.height))
        await renderer.scroll(notches: Int.random(in: 4...40, using: &generator), x: 0, y: 0)
        if Bool.random(using: &generator) {
            await renderer.press(.downArrow)
        }
        let before = await Self.shown(renderer)
        #expect(before.count >= Self.height / 2)

        let next = Self.edit(store.state, visible: before.map(\.item), using: &generator)
        var positions: [Int: Int] = [:]
        for (index, item) in next.enumerated() {
            positions[item] = index
        }
        let carried = before.filter { positions[$0.item] != nil }
        let kept = ListAnchor.longestIncreasingSubsequence(carried.compactMap { positions[$0.item] })
        let anchor = try #require(kept.first.map { carried[$0] })

        store.state = next
        await renderer.settle()
        let after = await Self.shown(renderer)
        #expect(after.first { $0.item == anchor.item } == anchor)
        await renderer.shutdown()
    }

    @Test("The longest increasing subsequence is strictly increasing and as long as possible", arguments: 0..<40)
    func longestIncreasingSubsequence(seed: Int) {
        var generator = SeededGenerator(seed: UInt64(seed))
        let values = (0..<Int.random(in: 0...60, using: &generator)).map { _ in
            Int.random(in: 0..<40, using: &generator)
        }
        let positions = ListAnchor.longestIncreasingSubsequence(values)
        #expect(zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 && values[$0] < values[$1] })
        var best = Array(repeating: 1, count: values.count)
        for index in values.indices {
            for earlier in 0..<index where values[earlier] < values[index] {
                best[index] = max(best[index], best[earlier] + 1)
            }
        }
        #expect(positions.count == (best.max() ?? 0))
    }

    @Test("Known subsequences")
    func knownSubsequences() {
        #expect(ListAnchor.longestIncreasingSubsequence([]).isEmpty)
        #expect(ListAnchor.longestIncreasingSubsequence([5]) == [0])
        #expect(ListAnchor.longestIncreasingSubsequence([1, 2, 3]) == [0, 1, 2])
        #expect(ListAnchor.longestIncreasingSubsequence([3, 2, 1]).count == 1)
        #expect(ListAnchor.longestIncreasingSubsequence([10, 1, 2, 11, 3]) == [1, 2, 4])
        #expect(ListAnchor.choose([CarriedRow(index: 9, row: 0), CarriedRow(index: 4, row: 1)])?.row == 1)
        #expect(ListAnchor.choose([]) == nil)
        #expect(LazyListMetrics.lazyMargin == 1.5)
        #expect(LazyListMetrics.lazyKeep == 4.0)
    }

    @Test("The two-ended diff maps every old index like a full comparison would", arguments: 0..<40)
    func twoEndedDiff(seed: Int) {
        var generator = SeededGenerator(seed: UInt64(seed))
        let old = Array(0..<Int.random(in: 0...80, using: &generator))
        var new = old
        for _ in 0..<Int.random(in: 0...6, using: &generator) {
            if Bool.random(using: &generator) || new.isEmpty {
                new.insert(1000 + new.count, at: Int.random(in: 0...new.count, using: &generator))
            } else {
                new.remove(at: Int.random(in: 0..<new.count, using: &generator))
            }
        }
        if seed.isMultiple(of: 4) {
            new.shuffle(using: &generator)
        }
        let diff = ListDiff(old: old.map(AnyHashable.init), new: new.map(AnyHashable.init))
        for (index, key) in old.enumerated() {
            #expect(diff.newIndex(ofOld: index) == new.firstIndex(of: key))
        }
        #expect(diff.newIndex(ofOld: -1) == nil)
        #expect(diff.newIndex(ofOld: old.count) == nil)
        #expect(diff.isIdentity == (old == new))
        #expect(diff.prefix + diff.suffix <= min(old.count, new.count))
    }

    @Test("An edit at one end is found without hashing the rest")
    func diffEnds() {
        let old = (0..<1000).map(AnyHashable.init)
        let appended = ListDiff(old: old, new: old + [AnyHashable(1000)])
        #expect(appended.prefix == 1000)
        #expect(appended.suffix == 0)
        let prepended = ListDiff(old: old, new: [AnyHashable(-1)] + old)
        #expect(prepended.prefix == 0)
        #expect(prepended.suffix == 1000)
        #expect(prepended.newIndex(ofOld: 7) == 8)
        #expect(ListDiff(old: old, new: old).isIdentity)
    }
}
