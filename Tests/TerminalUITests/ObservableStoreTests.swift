import TerminalUI
import Testing

private struct Model: Sendable, Equatable {
    var name = "ada"
    var count = 0
    var isOn = false
}

private struct NameView: View {
    let store: ObservableStore<Model>
    let recorder: Recorder

    var body: some View {
        recorder.record("name")
        return Text("name \(store.name)")
    }
}

private struct CountView: View {
    let store: ObservableStore<Model>
    let recorder: Recorder

    var body: some View {
        recorder.record("count")
        return Text("count \(store.count)")
    }
}

private struct WholeView: View {
    let store: ObservableStore<Model>
    let recorder: Recorder

    var body: some View {
        recorder.record("whole")
        return Text("whole \(store.state.count)")
    }
}

private struct Dashboard: View {
    let store: ObservableStore<Model>
    let recorder: Recorder

    var body: some View {
        recorder.record("dashboard")
        return VStack(alignment: .leading) {
            NameView(store: store, recorder: recorder)
            CountView(store: store, recorder: recorder)
            WholeView(store: store, recorder: recorder)
        }
    }
}

private struct Form: View {
    @Bindable var store: ObservableStore<Model>

    var body: some View {
        VStack(alignment: .leading) {
            TextField("name", text: $store.name)
            Toggle("on", isOn: $store.isOn)
            Text("\(store.name) \(store.isOn ? "yes" : "no")")
        }
    }
}

private struct EnvironmentReader: View {
    @Environment(ObservableStore<Model>.self) private var store
    @Environment(Recorder.self) private var missing: Recorder?

    var body: some View {
        Text("env \(store.count) \(missing == nil ? "none" : "some")")
    }
}

@Suite("ObservableStore")
struct ObservableStoreTests {
    @Test("A write invalidates only the views that read the written key path")
    func tracksPerKeyPath() async {
        let store = ObservableStore(Model())
        let recorder = Recorder()
        let renderer = await TestRenderer.start(Dashboard(store: store, recorder: recorder), size: cells(30, 4))
        #expect(recorder.events == ["dashboard", "name", "count", "whole"])
        recorder.removeAll()

        store.count = 5
        await renderer.settle()
        #expect(recorder.events.sorted() == ["count", "whole"])
        #expect(await renderer.line(1) == "count 5")
        #expect(await renderer.line(2) == "whole 5")
        recorder.removeAll()

        store.name = "grace"
        await renderer.settle()
        #expect(recorder.events.sorted() == ["name", "whole"])
        #expect(await renderer.line(0) == "name grace")
        recorder.removeAll()

        store.update { model in
            model.count = 8
            model.name = "lin"
        }
        await renderer.settle()
        #expect(recorder.events.sorted() == ["count", "name", "whole"])
        #expect(await renderer.text == "name lin\ncount 8\nwhole 8\n")
        await renderer.shutdown()
    }

    @Test("Writes from many tasks are all kept")
    func concurrentWrites() async {
        let store = ObservableStore(Model())
        let recorder = Recorder()
        let renderer = await TestRenderer.start(CountView(store: store, recorder: recorder), size: cells(30, 1))
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<250 {
                        store.update { $0.count += 1 }
                    }
                }
            }
        }
        await renderer.settle()
        #expect(store.count == 2000)
        #expect(await renderer.line(0) == "count 2000")
        await renderer.shutdown()
    }

    @Test("@Bindable projects bindings that controls write through")
    func bindable() async {
        let store = ObservableStore(Model())
        let renderer = await TestRenderer.start(Form(store: store), size: cells(30, 4))
        await renderer.press(.tab)
        await renderer.type("!")
        #expect(store.name == "ada!")
        await renderer.press(.tab)
        await renderer.press(.space)
        #expect(store.isOn)
        #expect(await renderer.line(2) == "ada! yes")
        store.name = "outside"
        await renderer.settle()
        #expect(await renderer.line(0) == "outside")
        await renderer.shutdown()
    }

    @Test("A store placed in the environment is read by type")
    func environmentObject() async {
        let store = ObservableStore(Model())
        let renderer = await TestRenderer.start(EnvironmentReader().environment(store), size: cells(30, 1))
        #expect(await renderer.line(0) == "env 0 none")
        store.count = 3
        await renderer.settle()
        #expect(await renderer.line(0) == "env 3 none")
        await renderer.shutdown()
    }

    @Test("A binding made by the store reads and writes live state")
    func storeBinding() {
        let store = ObservableStore(Model())
        let binding = store.binding(\.count)
        binding.wrappedValue = 4
        #expect(store.count == 4)
        #expect(binding.wrappedValue == 4)
        #expect(store.state == Model(name: "ada", count: 4, isOn: false))
    }
}
