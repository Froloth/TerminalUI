@testable import TerminalUI
import Testing

/// Reads its state twice in one evaluation, with work in between, while a task keeps writing it.
private struct TornReader: View {
    static let writes = 4000

    let recorder: Recorder
    @State private var value = 0

    var body: some View {
        let first = value
        var spin = 0
        for step in 0..<20_000 {
            spin &+= step
        }
        let second = value
        recorder.record(first == second ? "same" : "torn \(spin % 2)")
        return HStack {
            Text("\(first)")
            Mirror(value: $value)
        }
        .task {
            for step in 1...Self.writes {
                value += 1
                if step.isMultiple(of: 16) {
                    await Task.yield()
                }
            }
        }
    }
}

private struct Mirror: View {
    @Binding var value: Int

    var body: some View {
        Text("\(value)")
    }
}

@Suite("Render snapshot")
struct SnapshotTests {
    @Test("A body sees one value of a state while a task writes it concurrently")
    func noTornReads() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(TornReader(recorder: recorder), size: cells(30, 2))
        await renderer.waitForTasks()
        #expect(await renderer.line(0) == "\(TornReader.writes) \(TornReader.writes)")
        #expect(recorder.events.allSatisfy { $0 == "same" })
        #expect(recorder.events.count > 1)
        await renderer.shutdown()
    }

    @Test("An evaluation context keeps the values it was created with")
    func contextIsFrozen() {
        let store = GraphStore()
        let slot = StateSlot(node: NodeID.next(), index: 0)
        store.initialize(slot, seed: 1)
        let context = EvaluationContext(store: store)
        store.write(slot, 2, isEqual: nil as (@Sendable (Int, Int) -> Bool)?)
        #expect(context.value(slot, in: store) as? Int == 1)
        #expect(store.value(slot) as? Int == 2)
        #expect(context.drainReads() == [slot])
        #expect(context.drainReads().isEmpty)
    }

    @Test("A slot created after the snapshot is read live")
    func newSlotIsReadLive() {
        let store = GraphStore()
        let context = EvaluationContext(store: store)
        let slot = StateSlot(node: NodeID.next(), index: 0)
        store.initialize(slot, seed: "fresh")
        #expect(context.value(slot, in: store) as? String == "fresh")
    }

    @Test("Writes mark readers dirty, wake once, and stop after the node is removed")
    func storeBookkeeping() {
        let wakes = Shared(0)
        let store = GraphStore { wakes.value += 1 }
        let reader = NodeID.next()
        let slot = StateSlot(node: NodeID.next(), index: 0)
        store.initialize(slot, seed: 0)
        store.initialize(slot, seed: 99)
        #expect(store.value(slot) as? Int == 0)
        store.setDependencies(reader, [slot])
        let isEqual: @Sendable (Int, Int) -> Bool = { $0 == $1 }
        store.write(slot, 1, isEqual: isEqual)
        store.write(slot, 2, isEqual: isEqual)
        store.write(slot, 2, isEqual: isEqual)
        #expect(wakes.value == 1)
        #expect(store.takePending().nodes == [reader])
        store.write(slot, 2, isEqual: isEqual)
        #expect(!store.hasPending)
        store.remove([slot.node])
        store.write(slot, 3, isEqual: isEqual)
        #expect(store.value(slot) == nil)
        #expect(!store.hasPending)
    }

    @Test("Node identifiers only grow")
    func nodeIdentifiersAreMonotonic() {
        let first = NodeID.next()
        let second = NodeID.next()
        #expect(first < second)
        #expect(second.rawValue > first.rawValue)
    }
}
