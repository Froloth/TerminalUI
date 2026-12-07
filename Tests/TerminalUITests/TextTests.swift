import TerminalUI
import Testing

private func lines(_ text: String, width: Int, limit: Int = 0, truncation: TruncationMode = .tail) -> [String] {
    let request = TextShapeRequest(text: text, maxWidth: width, lineLimit: limit, truncation: truncation)
    return TextShaper.shape(request).lines.map(\.text)
}

@Suite("Text shaping")
struct TextShapingTests {
    @Test("Graphemes are measured in terminal cells", arguments: [
        ("a", 1), ("한", 2), ("👍", 2), ("e\u{301}", 1), ("👨‍👩‍👧", 2), ("🇰🇷", 2), ("\u{1B}", 0), ("\u{200B}", 0),
        ("한글 abc", 8), ("", 0)
    ])
    func graphemeWidth(text: String, expected: Int) {
        #expect(GraphemeWidth.width(of: text) == expected)
    }

    @Test("The width tables are sorted and do not overlap")
    func widthTables() {
        for table in [GraphemeWidthTables.zeroWidth, GraphemeWidthTables.wide] {
            #expect(!table.isEmpty)
            for (range, next) in zip(table, table.dropFirst()) {
                #expect(range.upperBound < next.lowerBound)
            }
        }
    }

    @Test("Text wraps at spaces, inside long words, and between wide graphemes")
    func wrapping() {
        #expect(lines("the quick brown fox", width: 10) == ["the quick", "brown fox"])
        #expect(lines("abcdefghij", width: 4) == ["abcd", "efgh", "ij"])
        #expect(lines("한글한글", width: 5) == ["한글", "한글"])
        #expect(lines("one\ntwo\n\nfour", width: 20) == ["one", "two", "", "four"])
        #expect(lines("tab\there", width: 20) == ["tab here"])
        #expect(lines("", width: 5) == [""])
    }

    @Test("A line limit truncates the last line at the tail, the head, or the middle")
    func truncation() {
        #expect(lines("abcdefghij", width: 5, limit: 1) == ["abcd…"])
        #expect(lines("abcdefghij", width: 5, limit: 1, truncation: .head) == ["…ghij"])
        #expect(lines("abcdefghij", width: 5, limit: 1, truncation: .middle) == ["ab…ij"])
        #expect(lines("the quick brown fox jumps", width: 10, limit: 2) == ["the quick", "brown fox…"])
        #expect(lines("한글한글한글", width: 5, limit: 1) == ["한글…"])
        #expect(lines("fits", width: 5, limit: 1) == ["fits"])
        let shaped = TextShaper.shape("abcdefghij", maxWidth: 5, lineLimit: 1)
        #expect(shaped.isTruncated)
        #expect(shaped.usedCols == 5)
        #expect(shaped.lines.allSatisfy { $0.cols <= 5 })
    }

    @Test("Control characters never reach a shaped line")
    func controlCharactersAreDropped() {
        #expect(lines("a\u{1B}[31mb\u{07}\u{0}", width: 20) == ["a[31mb"])
    }

    @Test("Segments of a concatenated text keep their index through wrapping")
    func segments() {
        let request = TextShapeRequest(text: "abcdef", segmentLengths: [2, 4], maxWidth: 4)
        let shaped = TextShaper.shape(request)
        #expect(shaped.lines.count == 2)
        #expect(shaped.lines[0].runs.map(\.segment) == [0, 1])
        #expect(shaped.lines[0].runs.map(\.text) == ["ab", "cd"])
        #expect(shaped.lines[1].runs.map(\.segment) == [1])
        #expect(TextShaper.shape(request) == shaped)
    }

    @Test("No line is wider than the limit for any text and width", arguments: 0..<24)
    func randomWrapping(seed: Int) {
        var generator = SeededGenerator(seed: UInt64(seed))
        let alphabet: [Character] = ["a", "b", " ", " ", "한", "👍", "\n", "e\u{301}", "-"]
        let text = String((0..<Int.random(in: 0...120, using: &generator)).map { _ in
            alphabet[Int.random(in: 0..<alphabet.count, using: &generator)]
        })
        for width in [2, 3, 5, 8, 13, 40] {
            let shaped = TextShaper.shape(text, maxWidth: width)
            #expect(shaped.lines.allSatisfy { $0.cols <= width })
            #expect(shaped.usedCols <= width)
            let visible = shaped.lines.map(\.text).joined().filter { $0 != " " }
            #expect(visible == text.filter { $0 != " " && $0 != "\n" })
            let limited = TextShaper.shape(text, maxWidth: width, lineLimit: 2)
            #expect(limited.lines.count <= 2)
            #expect(limited.lines.allSatisfy { $0.cols <= width })
        }
    }
}

@Suite("Text layout cache")
struct TextLayoutCacheTests {
    private static func request(_ text: String, width: Int = TextShaper.unbounded) -> TextShapeRequest {
        TextShapeRequest(text: text, maxWidth: width)
    }

    @Test("One shape answers every width between the columns it used and the width it was wrapped at")
    func widthRangeReuse() {
        var cache = TextLayoutCache()
        _ = cache.shape(Self.request("hello", width: 20))
        _ = cache.shape(Self.request("hello", width: 10))
        _ = cache.shape(Self.request("hello", width: 5))
        #expect(cache.misses == 1)
        #expect(cache.hits == 2)
        _ = cache.shape(Self.request("hello", width: 3))
        #expect(cache.misses == 2)
        #expect(cache.count == 2)
        cache.resetCounters()
        #expect(cache.hits == 0)
    }

    @Test("The least recently used entry is evicted first")
    func eviction() {
        var cache = TextLayoutCache(capacity: 3)
        for text in ["a", "b", "c"] {
            _ = cache.shape(Self.request(text))
        }
        _ = cache.shape(Self.request("a"))
        _ = cache.shape(Self.request("d"))
        #expect(cache.count == 3)
        #expect(cache.contains(Self.request("a")))
        #expect(!cache.contains(Self.request("b")))
        #expect(cache.contains(Self.request("c")))
        #expect(cache.contains(Self.request("d")))
        cache.insert(TextShaper.shape(Self.request("e")), for: Self.request("e"))
        #expect(!cache.contains(Self.request("c")))
        #expect(cache.contains(Self.request("e")))
    }

    @Test("The cache holds 4,096 entries and its contents depend only on the order of requests")
    func capacityAndDeterminism() {
        #expect(TextLayoutCache.defaultCapacity == 4096)
        var first = TextLayoutCache()
        var second = TextLayoutCache()
        var generator = SeededGenerator(seed: 7)
        let requests = (0..<6000).map { _ in Self.request("t\(Int.random(in: 0..<20_000, using: &generator))") }
        for request in requests {
            _ = first.shape(request)
            _ = second.shape(request)
        }
        #expect(first.count == 4096)
        #expect(first.misses == second.misses)
        #expect(first.hits == second.hits)
        for probe in 0..<20_000 {
            #expect(first.contains(Self.request("t\(probe)")) == second.contains(Self.request("t\(probe)")))
        }
        var overflow = TextLayoutCache()
        for index in 0...4096 {
            _ = overflow.shape(Self.request("n\(index)"))
        }
        #expect(overflow.count == 4096)
        #expect(!overflow.contains(Self.request("n0")))
        #expect(overflow.contains(Self.request("n1")))
    }
}

private struct Wall: View {
    static let count = 200

    @State private var changed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(changed ? "changed" : "change") { changed = true }
            ForEach(0..<Self.count, id: \.self) { index in
                Text("text number \(index) of the wall")
            }
        }
    }
}

@Suite("Text view")
struct TextViewTests {
    @Test("Concatenated texts keep their own styles")
    func concatenation() async {
        let view = Text("ab").foregroundStyle(.red) + Text("cd").bold() + Text("ef")
        let renderer = await TestRenderer.start(view.foregroundStyle(.green), size: cells(10, 1))
        let buffer = await renderer.buffer
        #expect(await renderer.line(0) == "abcdef")
        #expect(buffer[0, 0].foreground == .red)
        #expect(buffer[2, 0].foreground == .green)
        #expect(buffer[2, 0].modifiers == .bold)
        #expect(buffer[4, 0].modifiers.isEmpty)
        #expect(view.content == "abcdef")
        await renderer.shutdown()
    }

    @Test("A text wraps to its width, obeys its line limit, and is cut to the height it gets")
    func wrappingAndLimits() async {
        let words = "the quick brown fox jumps over the lazy dog"
        let view = VStack(alignment: .leading, spacing: 1) {
            Text(words)
            Text(words).lineLimit(2)
            Text(words).frame(height: 1)
            Text(words).lineLimit(1).truncationMode(.head)
            Text(words).lineLimit(1).truncationMode(.middle)
        }
        let renderer = await TestRenderer.start(view.frame(width: 10, alignment: .leading), size: cells(12, 16))
        let expected = [
            "the quick", "brown fox", "jumps over", "the lazy", "dog", "",
            "the quick", "brown fox…", "",
            "the quick…", "",
            "… lazy dog", "",
            "the q… dog", "", ""
        ]
        #expect(await renderer.text == expected.joined(separator: "\n"))
        await renderer.shutdown()
    }

    @Test("Wrapped lines are aligned inside the text's width")
    func alignment() async {
        let view = VStack(alignment: .leading, spacing: 0) {
            Text("aaaa b").multilineTextAlignment(.center)
            Text("aaaa b").multilineTextAlignment(.trailing)
        }
        let renderer = await TestRenderer.start(view.frame(width: 4), size: cells(6, 4))
        #expect(await renderer.text == "aaaa\n b\naaaa\n   b")
        await renderer.shutdown()
    }

    @Test("Many new texts are shaped once, concurrently, and never again while they are unchanged")
    func parallelShaping() async {
        let renderer = await TestRenderer.start(Wall(), size: cells(40, 210))
        #expect(await renderer.profile.shapedTexts == Wall.count + 1)
        #expect(await renderer.line(Wall.count) == "text number \(Wall.count - 1) of the wall")
        await renderer.resize(to: cells(50, 210))
        #expect(await renderer.profile.shapedTexts == 0)
        await renderer.press(.tab)
        await renderer.press(.return)
        #expect(await renderer.profile.shapedTexts == 1)
        #expect(await renderer.profile.evaluatedBodies == 1)
        await renderer.shutdown()
    }
}
