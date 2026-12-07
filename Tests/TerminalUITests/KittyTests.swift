import Foundation
@testable import TerminalUI
import Testing

private func image(_ hash: UInt64, bytes: Int = 6, format: KittyFormat = .png) -> KittyImageData {
    let data = (0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(hash)) }
    return KittyImageData(contentHash: hash, bytes: data, format: format, pixelSize: cells(16, 32))
}

private func placement(_ id: UInt32, _ data: KittyImageData, x: Int = 0, y: Int = 0) -> KittyPlacement {
    KittyPlacement(id: id, image: data, cellRect: TerminalRect(x: x, y: y, width: 2, height: 2))
}

/// The control data of the graphics commands in `output`.
private func commands(_ output: String) -> [String] {
    var model = ScreenModel(size: cells(40, 10))
    model.feed(Array((ANSIDiffEncoder.beginSynchronizedUpdate + output).utf8))
    return model.graphics
}

private struct Gallery: View {
    let picture: KittyImageData
    @State private var isShown = true
    @State private var indent = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("toggle") { isShown.toggle() }
            Button("move") { indent += 3 }
            if isShown {
                KittyImage(picture).padding(.leading, indent)
            }
        }
    }
}

@Suite("Kitty graphics plane")
struct KittyTests {
    @Test("Image data is transmitted once and placed by reference after that")
    func transmitOnce() {
        var encoder = KittyPlaneEncoder()
        let picture = image(7)
        let first = commands(encoder.encode(previous: [], next: [placement(1, picture)]))
        #expect(first == ["a=t,f=100,i=1,q=2,m=0", "a=p,i=1,p=1,c=2,r=2,z=0,C=1,q=2"])
        #expect(encoder.transmittedImageCount == 1)

        let unchanged = encoder.encode(previous: [placement(1, picture)], next: [placement(1, picture)])
        #expect(unchanged.isEmpty)

        let moved = encoder.encode(previous: [placement(1, picture)], next: [placement(1, picture, x: 5, y: 3)])
        #expect(moved.hasPrefix("\u{1B}[4;6H"))
        #expect(commands(moved) == ["a=p,i=1,p=1,c=2,r=2,z=0,C=1,q=2"])

        let second = encoder.encode(
            previous: [placement(1, picture, x: 5, y: 3)],
            next: [placement(1, picture, x: 5, y: 3), placement(2, picture)]
        )
        #expect(commands(second) == ["a=p,i=1,p=2,c=2,r=2,z=0,C=1,q=2"])
        #expect(encoder.transmittedImageCount == 1)
    }

    @Test("A removed placement is deleted, and data nothing uses is freed and sent again when needed")
    func deleteAndFree() {
        var encoder = KittyPlaneEncoder()
        let picture = image(7)
        let other = image(8)
        let both = [placement(1, picture), placement(2, other, x: 4)]
        #expect(commands(encoder.encode(previous: [], next: both)).count { $0.hasPrefix("a=t") } == 2)

        let removed = commands(encoder.encode(previous: both, next: [placement(2, other, x: 4)]))
        #expect(removed == ["a=d,d=i,i=1,p=1,q=2", "a=d,d=I,i=1,q=2"])
        #expect(encoder.transmittedImageCount == 1)

        let back = commands(encoder.encode(previous: [placement(2, other, x: 4)], next: both))
        #expect(back.count == 2)
        #expect(back[0].hasPrefix("a=t,f=100,i=3"))
        #expect(back[1].hasPrefix("a=p,i=3,p=1"))
    }

    @Test("A placement whose content changed is deleted and its new data transmitted")
    func contentChange() {
        var encoder = KittyPlaneEncoder()
        let old = image(1)
        let new = image(2, format: .rgba32)
        _ = encoder.encode(previous: [], next: [placement(9, old)])
        let changed = commands(encoder.encode(previous: [placement(9, old)], next: [placement(9, new)]))
        #expect(changed == [
            "a=d,d=i,i=1,p=9,q=2", "a=t,f=32,s=16,v=32,i=2,q=2,m=0", "a=p,i=2,p=9,c=2,r=2,z=0,C=1,q=2",
            "a=d,d=I,i=1,q=2"
        ])
    }

    @Test("Large data is sent in chunks of 4,096 base64 characters")
    func chunking() {
        var encoder = KittyPlaneEncoder()
        let output = encoder.encode(previous: [], next: [placement(1, image(3, bytes: 7000))])
        let sent = commands(output)
        #expect(sent == ["a=t,f=100,i=1,q=2,m=1", "m=1", "m=0", "a=p,i=1,p=1,c=2,r=2,z=0,C=1,q=2"])
        let payloads = output.components(separatedBy: "\u{1B}\\").compactMap { $0.split(separator: ";").last }
        #expect(payloads.prefix(3).map(\.count) == [4096, 4096, 9336 - 8192])
    }

    @Test("Base64 matches the reference encoding", arguments: 0..<40)
    func base64(length: Int) {
        var generator = SeededGenerator(seed: UInt64(length))
        let bytes = (0..<length).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        #expect(Base64.encode(bytes) == Data(bytes).base64EncodedString())
    }

    @Test("Graphics commands travel inside the synchronized frame of the cells")
    func insideSynchronizedFrame() {
        let picture = image(5)
        var first = CellBuffer(size: cells(8, 3))
        first.writeASCII("text", origin: .zero)
        first.kittyPlacements = [placement(1, picture, x: 2, y: 1)]
        var model = ScreenModel(size: cells(8, 3))
        let frame = ANSIDiffEncoder.encode(previous: nil, next: first)
        model.feed(frame.bytes)
        #expect(model.graphics.count == 2)
        #expect(model.unsynchronizedWrites == 0)
        #expect(frame.text.hasSuffix("\u{1B}\\" + ANSIDiffEncoder.endSynchronizedUpdate))

        var second = first
        second.kittyPlacements = []
        let removal = ANSIDiffEncoder.encode(previous: first, next: second)
        #expect(commands(removal.text) == ["a=d,d=i,i=1,p=1,q=2", "a=d,d=I,i=1,q=2"])
        #expect(removal.dirtyCells == 0)

        let resized = ANSIDiffEncoder.encode(previous: first, next: CellBuffer(size: cells(9, 3)))
        #expect(resized.text.contains(KittyPlaneEncoder.deleteAllPlacements))
    }

    @Test("A KittyImage view is transmitted once, moved by reference, and deleted when it leaves")
    func imageView() async {
        let picture = image(11)
        let renderer = await TestRenderer.start(Gallery(picture: picture), size: cells(20, 5))
        let placements = await renderer.buffer.kittyPlacements
        #expect(placements.count == 1)
        #expect(placements.first?.cellRect == TerminalRect(x: 0, y: 2, width: 2, height: 2))
        #expect(placements.first?.image == picture)

        await renderer.click(x: 0, y: 1)
        #expect(await renderer.buffer.kittyPlacements.first?.cellRect.minX == 3)
        await renderer.click(x: 0, y: 0)
        #expect(await renderer.buffer.kittyPlacements.isEmpty)
        await renderer.click(x: 0, y: 0)

        let graphics = await renderer.screen(size: cells(20, 5)).graphics
        let identifier = placements.first?.id ?? 0
        #expect(graphics.count == 7)
        #expect(graphics.count { $0.hasPrefix("a=t") } == 2)
        #expect(graphics[0] == "a=t,f=100,i=1,q=2,m=0")
        #expect(graphics[1] == "a=p,i=1,p=\(identifier),c=2,r=2,z=0,C=1,q=2")
        #expect(graphics[2] == graphics[1])
        #expect(graphics[3] == "a=d,d=i,i=1,p=\(identifier),q=2")
        #expect(graphics[4] == "a=d,d=I,i=1,q=2")
        #expect(graphics[5] == "a=t,f=100,i=2,q=2,m=0")
        await renderer.shutdown()
    }

    @Test("An image that does not fit entirely in its clip is not placed")
    func clippedImage() async {
        let view = KittyImage(image(4), cellSize: cells(6, 2)).frame(width: 3, height: 2, alignment: .leading).clipped()
        let renderer = await TestRenderer.start(view, size: cells(10, 3))
        #expect(await renderer.buffer.kittyPlacements.isEmpty)
        await renderer.shutdown()
    }
}
