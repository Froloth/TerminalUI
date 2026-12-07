@testable import TerminalUI
import Testing

/// Builds PNG and zlib fixtures with stored (uncompressed) DEFLATE blocks.
private enum Fixture {
    /// `zlib.compress(b"hello hello hello hello", 9)`: one final fixed Huffman block.
    static let fixedStream: [UInt8] = [
        0x78, 0xDA, 0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x57, 0xC8, 0x40, 0x27, 0x01, 0x68, 0x03, 0x08, 0xB1
    ]
    static let dynamicText = String(
        repeating: "Terminal UI renders half block images with pure Swift inflate. ", count: 4
    )
    /// `zlib.compress(dynamicText, 9)`: one final dynamic Huffman block.
    static let dynamicStream: [UInt8] = [
        0x78, 0xDA, 0xD5, 0xCB, 0xC1, 0x11, 0x80, 0x30, 0x08, 0x04, 0xC0, 0x56, 0xAE, 0x02, 0xFB, 0xF0, 0x6D, 0x2C,
        0x00, 0x15, 0x0C, 0x23, 0x41, 0x87, 0xE0, 0xA4, 0x7D, 0xEB, 0x70, 0xFF, 0x5B, 0x38, 0x9A, 0x3A, 0x19, 0xD6,
        0x19, 0xC1, 0x7E, 0x70, 0x74, 0x54, 0x32, 0xC1, 0x66, 0xF7, 0x7E, 0x41, 0x1B, 0x9D, 0xDC, 0x31, 0x34, 0x2B,
        0x9E, 0x37, 0x18, 0xCB, 0x50, 0x49, 0xA8, 0x8B, 0x51, 0xF2, 0x84, 0xF2, 0xE7, 0xFE, 0x01, 0x10, 0x41, 0x5A,
        0xFD
    ]
    /// A 3x2 RGBA PNG written by Python's `zlib` at level 9.
    static let pythonPNG: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00,
        0x00, 0x03, 0x00, 0x00, 0x00, 0x02, 0x08, 0x06, 0x00, 0x00, 0x00, 0x9D, 0x74, 0x66, 0x1A, 0x00, 0x00, 0x00,
        0x1C, 0x49, 0x44, 0x41, 0x54, 0x78, 0xDA, 0x63, 0xF8, 0xCF, 0xC0, 0xF0, 0x1F, 0x08, 0x1B, 0x40, 0x14, 0x03,
        0x97, 0x88, 0xDC, 0xFF, 0x13, 0x29, 0x46, 0xFF, 0x41, 0x00, 0x00, 0x7F, 0x58, 0x0C, 0x11, 0x3A, 0x48, 0xE0,
        0xDF, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
    ]
    static let pythonPixels: [UInt8] = [
        255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0,
        10, 20, 30, 255, 200, 100, 50, 255, 255, 255, 255, 255
    ]

    static func bigEndian(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// A zlib stream of stored blocks holding at most `blockSize` bytes each.
    static func storedZlib(_ data: [UInt8], blockSize: Int = 65_535) -> [UInt8] {
        var stream: [UInt8] = [0x78, 0x01]
        var start = 0
        repeat {
            let end = min(data.count, start + blockSize)
            let length = end - start
            stream.append(end == data.count ? 1 : 0)
            stream += [UInt8(length & 0xFF), UInt8(length >> 8), UInt8(~length & 0xFF), UInt8((~length >> 8) & 0xFF)]
            stream += data[start..<end]
            start = end
        } while start < data.count
        return stream + bigEndian(Int(Inflate.adler32(data)))
    }

    static func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let typed = Array(type.utf8) + body
        return bigEndian(body.count) + typed + bigEndian(Int(PNGFile.crc32(typed[...])))
    }

    static func header(width: Int, height: Int, colorType: UInt8, depth: UInt8 = 8, interlace: UInt8 = 0) -> [UInt8] {
        chunk("IHDR", bigEndian(width) + bigEndian(height) + [depth, colorType, 0, 0, interlace])
    }

    static func png(_ chunks: [UInt8]...) -> [UInt8] {
        PNGDecoder.signature + Array(chunks.joined()) + chunk("IEND", [])
    }

    /// Scanlines of `rows`, each filtered with `filter`.
    static func filtered(_ rows: [[UInt8]], filter: UInt8, bytesPerPixel: Int) -> [UInt8] {
        var output: [UInt8] = []
        for (index, row) in rows.enumerated() {
            output.append(filter)
            let previous = index > 0 ? rows[index - 1] : Array(repeating: 0, count: row.count)
            for column in row.indices {
                let left = column >= bytesPerPixel ? Int(row[column - bytesPerPixel]) : 0
                let upLeft = column >= bytesPerPixel ? Int(previous[column - bytesPerPixel]) : 0
                let prediction = predict(filter, left: left, up: Int(previous[column]), upLeft: upLeft)
                output.append(row[column] &- UInt8(prediction))
            }
        }
        return output
    }

    private static func predict(_ filter: UInt8, left: Int, up: Int, upLeft: Int) -> Int {
        let estimate = left + up - upLeft
        let distances = [abs(estimate - left), abs(estimate - up), abs(estimate - upLeft)]
        switch filter {
        case 1: return left
        case 2: return up
        case 3: return (left + up) / 2
        case 4:
            if distances[0] <= distances[1], distances[0] <= distances[2] { return left }
            return distances[1] <= distances[2] ? up : upLeft
        default: return 0
        }
    }

    /// A PNG of `rows` with one filter on every scanline.
    static func image(
        _ rows: [[UInt8]], colorType: UInt8, channels: Int, filter: UInt8 = 0, extra: [UInt8] = []
    ) -> [UInt8] {
        let ihdr = header(width: rows[0].count / channels, height: rows.count, colorType: colorType)
        let data = storedZlib(filtered(rows, filter: filter, bytesPerPixel: channels))
        return png(ihdr, extra, chunk("IDAT", data))
    }
}

@Suite struct InflateTests {
    @Test func checksumsMatchKnownVectors() {
        #expect(Inflate.adler32(Array("Wikipedia".utf8)) == 0x11E6_0398)
        #expect(PNGFile.crc32(Array("IEND".utf8)[...]) == 0xAE42_6082)
    }

    @Test func storedBlocksAcrossSeveralBlocks() {
        let data = (0..<700).map { UInt8($0 % 251) }
        #expect(Inflate.zlib(Fixture.storedZlib(data, blockSize: 256), maxOutputBytes: 700) == data)
        #expect(Inflate.zlib(Fixture.storedZlib([]), maxOutputBytes: 0)?.isEmpty == true)
    }

    @Test func fixedHuffmanBlock() {
        #expect(Fixture.fixedStream[2] & 0b110 == 0b010)
        let output = Inflate.zlib(Fixture.fixedStream, maxOutputBytes: 1_000)
        #expect(output == Array("hello hello hello hello".utf8))
    }

    @Test func dynamicHuffmanBlock() {
        #expect(Fixture.dynamicStream[2] & 0b110 == 0b100)
        let expected = Array(Fixture.dynamicText.utf8)
        #expect(Inflate.zlib(Fixture.dynamicStream, maxOutputBytes: expected.count) == expected)
        #expect(Inflate.zlib(Fixture.dynamicStream, maxOutputBytes: expected.count - 1) == nil)
    }

    @Test func malformedStreamsFail() {
        var badCheck = Fixture.fixedStream
        badCheck[1] ^= 1
        var badAdler = Fixture.fixedStream
        badAdler[badAdler.count - 1] ^= 0xFF
        var badMethod = Fixture.fixedStream
        badMethod[0] = 0x79
        let presetDictionary: [UInt8] = [0x78, 0xBB, 0, 0, 0, 0]
        for stream in [badCheck, badAdler, badMethod, presetDictionary] {
            #expect(Inflate.zlib(stream, maxOutputBytes: 1_000) == nil)
        }
        for length in 0..<Fixture.dynamicStream.count {
            #expect(Inflate.zlib(Array(Fixture.dynamicStream.prefix(length)), maxOutputBytes: 1_000) == nil)
        }
        // BTYPE 3 is reserved; a stored block whose NLEN is not the complement of LEN is corrupt.
        #expect(Inflate.deflate([0x07], maxOutputBytes: 10) == nil)
        #expect(Inflate.deflate([0x01, 0x01, 0x00, 0x00, 0x00, 0x41], maxOutputBytes: 10) == nil)
        #expect(Inflate.deflate([0x01, 0x01, 0x00, 0xFE, 0xFF, 0x41], maxOutputBytes: 10) == [0x41])
        #expect(Inflate.deflate([0x01, 0x01, 0x00, 0xFE, 0xFF, 0x41], maxOutputBytes: 0) == nil)
    }
}

@Suite struct PNGDecoderTests {
    private static let rgbRows: [[UInt8]] = [
        [10, 20, 30, 200, 100, 50, 0, 255, 128],
        [12, 22, 33, 190, 120, 40, 1, 250, 130],
        [255, 0, 7, 9, 99, 199, 66, 77, 88]
    ]

    @Test func decodesCompressedRGBA() {
        let image = PNGDecoder.decodeRGBA(Fixture.pythonPNG)
        #expect(image?.pixelSize == TerminalSize(width: 3, height: 2))
        #expect(image?.rgba == Fixture.pythonPixels)
    }

    @Test(arguments: [UInt8(0), 1, 2, 3, 4])
    func undoesEveryFilterType(filter: UInt8) {
        let image = PNGDecoder.decodeRGBA(Fixture.image(Self.rgbRows, colorType: 2, channels: 3, filter: filter))
        var expected: [UInt8] = []
        for row in Self.rgbRows {
            for start in stride(from: 0, to: row.count, by: 3) {
                expected += row[start..<start + 3] + [255]
            }
        }
        #expect(image?.rgba == expected)
    }

    @Test func expandsGrayscaleWithTransparentKey() {
        let trns = Fixture.chunk("tRNS", [0, 50])
        let bytes = Fixture.image([[0, 50, 255]], colorType: 0, channels: 1, filter: 1, extra: trns)
        let image = PNGDecoder.decodeRGBA(bytes)
        #expect(image?.rgba == [0, 0, 0, 255, 50, 50, 50, 0, 255, 255, 255, 255])
    }

    @Test func expandsRGBWithTransparentKey() {
        let trns = Fixture.chunk("tRNS", [0, 1, 0, 2, 0, 3])
        let image = PNGDecoder.decodeRGBA(Fixture.image([[1, 2, 3, 1, 2, 4]], colorType: 2, channels: 3, extra: trns))
        #expect(image?.rgba == [1, 2, 3, 0, 1, 2, 4, 255])
    }

    @Test func expandsIndexedColorWithPartialTransparency() {
        let palette = Fixture.chunk("PLTE", [255, 0, 0, 0, 255, 0, 0, 0, 255])
        let extra = palette + Fixture.chunk("tRNS", [64])
        let bytes = Fixture.image([[2, 0], [1, 1]], colorType: 3, channels: 1, filter: 2, extra: extra)
        let image = PNGDecoder.decodeRGBA(bytes)
        #expect(image?.rgba == [0, 0, 255, 255, 255, 0, 0, 64, 0, 255, 0, 255, 0, 255, 0, 255])
    }

    @Test func expandsGrayAlphaAndRGBA() {
        let grayAlpha = PNGDecoder.decodeRGBA(Fixture.image([[9, 100, 200, 0]], colorType: 4, channels: 2, filter: 3))
        #expect(grayAlpha?.rgba == [9, 9, 9, 100, 200, 200, 200, 0])
        let rows: [[UInt8]] = [[1, 2, 3, 4, 5, 6, 7, 8], [9, 10, 11, 12, 13, 14, 15, 16]]
        let rgba = PNGDecoder.decodeRGBA(Fixture.image(rows, colorType: 6, channels: 4, filter: 4))
        #expect(rgba?.rgba == rows.flatMap(\.self))
    }

    @Test func skipsAncillaryChunks() {
        let text = Fixture.chunk("tEXt", Array("Comment\u{0}hi".utf8))
        #expect(PNGDecoder.decodeRGBA(Fixture.image([[7]], colorType: 0, channels: 1, extra: text)) != nil)
    }

    @Test func rejectsMalformedFiles() {
        let valid = Fixture.image([[1, 2]], colorType: 0, channels: 1)
        let idat = Fixture.chunk("IDAT", Fixture.storedZlib([0, 1, 2]))
        let gray = Fixture.header(width: 2, height: 1, colorType: 0)
        var badSignature = valid
        badSignature[1] = 0
        var badCRC = valid
        badCRC[30] ^= 1
        let candidates: [[UInt8]] = [
            [], badSignature, badCRC, Array(valid.dropLast(12)),
            PNGDecoder.signature + idat + Fixture.header(width: 2, height: 1, colorType: 0) + Fixture.chunk("IEND", []),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 0, depth: 16), idat),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 0, interlace: 1), idat),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 1), idat),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 0)),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 3), idat),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 3), Fixture.chunk("PLTE", [1, 2, 3]), idat),
            Fixture.png(gray, Fixture.chunk("IDAT", Fixture.storedZlib([5, 1, 2]))),
            Fixture.png(gray, Fixture.chunk("IDAT", Fixture.storedZlib([0, 1]))),
            Fixture.png(Fixture.header(width: 2, height: 1, colorType: 0), Fixture.chunk("ZZZZ", []), idat)
        ]
        for (index, bytes) in candidates.enumerated() {
            #expect(PNGDecoder.decodeRGBA(bytes) == nil, "candidate \(index)")
        }
    }

    @Test func rejectsTruncationAtEveryLength() {
        for length in 0..<Fixture.pythonPNG.count {
            #expect(PNGDecoder.decodeRGBA(Array(Fixture.pythonPNG.prefix(length))) == nil)
        }
    }

    @Test func rejectsOversizedAndDecompressionBombs() {
        let idat = Fixture.chunk("IDAT", Fixture.storedZlib([0, 0]))
        #expect(PNGDecoder.decodeRGBA(Fixture.png(Fixture.header(width: 4_097, height: 1, colorType: 0), idat)) == nil)
        let tooManyPixels = Fixture.header(width: 4_096, height: 4_096, colorType: 0)
        #expect(PNGDecoder.decodeRGBA(Fixture.png(tooManyPixels, idat)) == nil)
        #expect(PNGDecoder.decodeRGBA(Fixture.png(Fixture.header(width: 0, height: 1, colorType: 0), idat)) == nil)
        // A 1x1 grayscale image needs 2 inflated bytes; this stream inflates to 252.
        let onePixel = Fixture.header(width: 1, height: 1, colorType: 0)
        let bomb = Fixture.png(onePixel, Fixture.chunk("IDAT", Fixture.dynamicStream))
        #expect(PNGDecoder.decodeRGBA(bomb) == nil)
    }
}

@Suite struct HalfBlockImageTests {
    private static let red: [UInt8] = [255, 0, 0, 255]
    private static let blue: [UInt8] = [0, 0, 255, 255]

    private static func image(_ width: Int, _ height: Int, _ pixels: [[UInt8]]) -> RGBAImage? {
        RGBAImage(pixelSize: TerminalSize(width: width, height: height), rgba: pixels.flatMap(\.self))
    }

    @Test func imageRejectsInconsistentSizes() {
        #expect(RGBAImage(pixelSize: TerminalSize(width: 0, height: 1), rgba: []) == nil)
        #expect(RGBAImage(pixelSize: TerminalSize(width: 1, height: 1), rgba: [1, 2, 3]) == nil)
        #expect(Self.image(1, 1, [Self.red]) != nil)
    }

    @Test func samplingAveragesDownAndPicksNearestUp() throws {
        let quad: [[UInt8]] = [[0, 0, 0, 255], [100, 0, 0, 255], [0, 200, 0, 255], [0, 0, 40, 255]]
        let image = try #require(Self.image(2, 2, quad))
        #expect(image.sampled(width: 1, height: 1).rgba == [25, 50, 10, 255])
        #expect(image.sampled(width: 2, height: 2) == image)
        #expect(image.sampled(width: 0, height: -3).pixelSize == TerminalSize(width: 1, height: 1))
        let line = try #require(Self.image(2, 1, [Self.red, Self.blue]))
        let doubledRow = [Self.red, Self.red, Self.blue, Self.blue].flatMap(\.self)
        #expect(line.sampled(width: 4, height: 2).rgba == doubledRow + doubledRow)
        let halfClear = try #require(Self.image(2, 1, [Self.red, [0, 0, 0, 0]]))
        #expect(halfClear.sampled(width: 1, height: 1).rgba == [255, 0, 0, 127])
    }

    @Test func paintsUpperHalfBlocksAndSolidCells() async throws {
        let pixels = [Self.red, Self.blue, Self.red, Self.red, [255, 0, 0, 128], Self.blue, [0, 0, 0, 0], Self.blue]
        let view = HalfBlockImage(try #require(Self.image(2, 4, pixels)))
        let renderer = await TestRenderer.start(view, size: TerminalSize(width: 4, height: 3))
        let buffer = await renderer.buffer
        let solidRed = Color.rgb(red: 255, green: 0, blue: 0)
        let solidBlue = Color.rgb(red: 0, green: 0, blue: 255)
        let black = Color.rgb(red: 0, green: 0, blue: 0)
        #expect(buffer[0, 0] == Cell(grapheme: " ", background: solidRed))
        #expect(buffer[1, 0] == Cell(grapheme: "▀", foreground: solidBlue, background: solidRed))
        #expect(buffer[0, 1] == Cell(grapheme: "▀", foreground: .rgb(red: 128, green: 0, blue: 0), background: black))
        #expect(buffer[1, 1] == Cell(grapheme: " ", background: solidBlue))
        #expect(buffer[2, 0] == .blank)
        #expect(buffer[0, 2] == .blank)
        await renderer.shutdown()
    }

    @Test func defaultAndExplicitCellSizes() async throws {
        let odd = try #require(Self.image(3, 3, Array(repeating: Self.blue, count: 9)))
        #expect(HalfBlockImage(odd).cellSize == TerminalSize(width: 3, height: 2))
        let explicit = HalfBlockImage(odd, cellSize: TerminalSize(width: 1, height: 1))
        let renderer = await TestRenderer.start(explicit, size: TerminalSize(width: 5, height: 2))
        let buffer = await renderer.buffer
        #expect(buffer[0, 0] == Cell(grapheme: " ", background: .rgb(red: 0, green: 0, blue: 255)))
        #expect(buffer[1, 0] == .blank)
        await renderer.shutdown()
    }

    @Test func graphicsProtocolDefaultsToKitty() {
        var environment = EnvironmentValues()
        #expect(environment.terminalGraphics == .kitty)
        environment.terminalGraphics = .halfBlock
        #expect(environment.terminalGraphics == .halfBlock)
        #expect(TerminalGraphicsProtocol.allCases.map(\.rawValue) == ["kitty", "halfBlock"])
    }
}
