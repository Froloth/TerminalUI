import TerminalUI
import Testing

/// A view with state, an appear and a disappear action, and a task that runs until it is cancelled.
private struct Probe: View {
    let name: String
    let recorder: Recorder
    @State private var count = 0

    var body: some View {
        let label = name
        let log = recorder
        return Button("\(label) \(count)") { count += 1 }
            .onAppear { log.record("\(label) appear") }
            .onDisappear { log.record("\(label) disappear") }
            .task {
                log.record("\(label) task")
                await suspendUntilCancelled()
                log.record("\(label) cancelled")
            }
    }
}

private struct OtherProbe: View {
    let recorder: Recorder

    var body: some View {
        Probe(name: "other", recorder: recorder)
    }
}

private struct IdentityHost: View {
    let recorder: Recorder
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading) {
            Button("next") { generation += 1 }
            Probe(name: "probe", recorder: recorder).id(generation)
        }
    }
}

private struct ErasedHost: View {
    let recorder: Recorder
    @State private var step = 0

    var body: some View {
        VStack(alignment: .leading) {
            Button("step \(step)") { step += 1 }
            erased
        }
    }

    /// Steps 0 and 1 hold the same view type; step 2 holds another one.
    private var erased: AnyView {
        step < 2 ? AnyView(Probe(name: "probe", recorder: recorder)) : AnyView(OtherProbe(recorder: recorder))
    }
}

private struct BranchHost: View {
    let recorder: Recorder
    @State private var isFirst = true

    var body: some View {
        VStack(alignment: .leading) {
            Button("flip") { isFirst.toggle() }
            if isFirst {
                Probe(name: "a", recorder: recorder)
            } else {
                Probe(name: "b", recorder: recorder)
            }
        }
    }
}

private struct Rows: View {
    let recorder: Recorder
    @State private var names = ["x", "y", "z"]

    var body: some View {
        VStack(alignment: .leading) {
            Button("reverse") { names.reverse() }
            Button("drop") { names.removeFirst() }
            ForEach(names, id: \.self) { name in
                Probe(name: name, recorder: recorder)
            }
        }
    }
}

@Suite("Identity")
struct IdentityTests {
    @Test("Changing .id tears the subtree down and mounts a fresh one")
    func explicitIdentity() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(IdentityHost(recorder: recorder), size: cells(30, 3))
        #expect(recorder.events == ["probe appear", "probe task"])
        let before = nodeNumbers(in: await renderer.debugTree)
        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.return)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "probe 2")
        recorder.removeAll()

        await renderer.press(.backtab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "probe 0")
        #expect(recorder.events.sorted() == ["probe appear", "probe cancelled", "probe disappear", "probe task"])

        let after = nodeNumbers(in: await renderer.debugTree)
        #expect(after.count == before.count)
        #expect(await renderer.activeNodeCount == after.count)
        let reused = Set(before).intersection(after)
        let fresh = Set(after).subtracting(before)
        #expect(!fresh.isEmpty)
        #expect(fresh.allSatisfy { $0 > (before.max() ?? 0) })
        #expect(reused.count == before.count - fresh.count)
        await renderer.shutdown()
    }

    @Test("AnyView keeps state for the same type and tears down when the type changes")
    func erasedTypeSwap() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(ErasedHost(recorder: recorder), size: cells(30, 3))
        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "probe 1")
        recorder.removeAll()

        await renderer.press(.backtab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "probe 1")
        #expect(recorder.events.isEmpty)

        await renderer.press(.return)
        #expect(await renderer.line(1) == "other 0")
        #expect(recorder.events.sorted() == ["other appear", "other task", "probe cancelled", "probe disappear"])
        await renderer.shutdown()
    }

    @Test("The two branches of a condition are different places")
    func conditionalBranches() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(BranchHost(recorder: recorder), size: cells(30, 3))
        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "a 1")
        await renderer.press(.backtab)
        await renderer.press(.return)
        #expect(await renderer.line(1) == "b 0")
        await renderer.press(.return)
        #expect(await renderer.line(1) == "a 0")
        #expect(recorder.count(of: "a appear") == 2)
        #expect(recorder.count(of: "a cancelled") == 1)
        await renderer.shutdown()
    }

    @Test("ForEach rows keep their state when the data is reordered, and lose it when removed")
    func forEachIdentity() async {
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Rows(recorder: recorder), size: cells(30, 6))
        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.text == "reverse\ndrop\nx 1\ny 0\nz 0\n")
        recorder.removeAll()

        await renderer.click(x: 0, y: 0)
        #expect(await renderer.text == "reverse\ndrop\nz 0\ny 0\nx 1\n")
        #expect(recorder.events.isEmpty)

        await renderer.click(x: 0, y: 1)
        #expect(await renderer.text == "reverse\ndrop\ny 0\nx 1\n\n")
        #expect(recorder.events.sorted() == ["z cancelled", "z disappear"])
        await renderer.shutdown()
    }
}
