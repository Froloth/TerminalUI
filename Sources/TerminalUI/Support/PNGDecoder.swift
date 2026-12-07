/// Decodes non-interlaced 8-bit PNG files into RGBA pixels, in pure Swift.
///
/// Supported color types are grayscale (0), RGB (2), indexed (3), grayscale with alpha (4), and RGBA (6),
/// with `tRNS` transparency for types 0, 2, and 3. Anything else, and any malformed, truncated, or oversized
/// file, decodes to `nil`.
public enum PNGDecoder {
    /// The largest width or height accepted.
    public static let maxDimension = 4_096
    /// The largest pixel count accepted.
    public static let maxPixels = 8_388_608

    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Decodes PNG file bytes, or returns `nil` when they are not a supported, well-formed PNG.
    public static func decodeRGBA(_ bytes: [UInt8]) -> RGBAImage? {
        guard let file = PNGFile(bytes) else { return nil }
        let header = file.header
        let stride = header.width * header.channels
        let expected = header.height * (stride + 1)
        guard let raw = Inflate.zlib(file.data, maxOutputBytes: expected), raw.count == expected,
              let samples = PNGFilter.unfilter(raw, header: header),
              let rgba = PNGColor.expand(samples, file: file)
        else { return nil }
        return RGBAImage(pixelSize: TerminalSize(width: header.width, height: header.height), rgba: rgba)
    }
}

/// The fields of an `IHDR` chunk this decoder accepts.
struct PNGHeader {
    let width: Int
    let height: Int
    let colorType: Int

    /// Samples per pixel.
    var channels: Int {
        switch colorType {
        case 2: 3
        case 4: 2
        case 6: 4
        default: 1
        }
    }

    init?(_ body: [UInt8]) {
        guard body.count == 13 else { return nil }
        let columns = PNGFile.uint32(body, at: 0)
        let rows = PNGFile.uint32(body, at: 4)
        let range = 1...PNGDecoder.maxDimension
        guard range.contains(columns), range.contains(rows), columns * rows <= PNGDecoder.maxPixels else {
            return nil
        }
        // Bit depth 8, compression 0, filter method 0, no interlace.
        guard body[8] == 8, body[10] == 0, body[11] == 0, body[12] == 0 else { return nil }
        guard [0, 2, 3, 4, 6].contains(Int(body[9])) else { return nil }
        self.width = columns
        self.height = rows
        self.colorType = Int(body[9])
    }
}

/// The chunks of a PNG file that decoding needs, checked for order and integrity.
struct PNGFile {
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    let header: PNGHeader
    private(set) var palette: [UInt8]?
    private(set) var transparency: [UInt8]?
    private(set) var data: [UInt8] = []

    init?(_ bytes: [UInt8]) {
        guard bytes.starts(with: PNGDecoder.signature),
              let first = Self.chunk(in: bytes, at: PNGDecoder.signature.count), first.type == "IHDR",
              let parsed = PNGHeader(first.body)
        else { return nil }
        self.header = parsed
        var offset = first.next
        while let chunk = Self.chunk(in: bytes, at: offset) {
            offset = chunk.next
            if chunk.type == "IEND" {
                guard header.colorType != 3 || palette != nil, !data.isEmpty else { return nil }
                return
            }
            guard accept(chunk) else { return nil }
        }
        return nil
    }

    static func uint32(_ bytes: [UInt8], at offset: Int) -> Int {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }

    static func crc32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// Reads the chunk at `offset`, or returns `nil` when it is truncated or its CRC does not match.
    private static func chunk(in bytes: [UInt8], at offset: Int) -> PNGChunk? {
        guard offset + 12 <= bytes.count else { return nil }
        let length = uint32(bytes, at: offset)
        guard length <= bytes.count - offset - 12 else { return nil }
        let bodyStart = offset + 8
        let bodyEnd = bodyStart + length
        guard crc32(bytes[offset + 4..<bodyEnd]) == UInt32(uint32(bytes, at: bodyEnd)) else { return nil }
        let type = bytes[offset + 4..<bodyStart].reduce(into: "") { $0.append(Character(Unicode.Scalar($1))) }
        return PNGChunk(type: type, body: Array(bytes[bodyStart..<bodyEnd]), next: bodyEnd + 4)
    }

    /// Takes in one chunk after `IHDR`. Returns `false` for a chunk that makes the file invalid.
    private mutating func accept(_ chunk: PNGChunk) -> Bool {
        switch chunk.type {
        case "IHDR":
            return false
        case "PLTE":
            let count = chunk.body.count
            guard palette == nil, data.isEmpty, count.isMultiple(of: 3), (3...768).contains(count) else { return false }
            palette = chunk.body
        case "tRNS":
            guard transparency == nil, data.isEmpty else { return false }
            transparency = chunk.body
        case "IDAT":
            data += chunk.body
        default:
            // An unknown critical chunk, one whose type starts with an uppercase letter, cannot be skipped.
            return chunk.type.first?.isLowercase ?? false
        }
        return true
    }
}

struct PNGChunk {
    let type: String
    let body: [UInt8]
    let next: Int
}

/// Reverses the per-scanline PNG filters: None, Sub, Up, Average, and Paeth.
enum PNGFilter {
    /// Turns inflated scanlines, each led by its filter type byte, into raw samples.
    static func unfilter(_ raw: [UInt8], header: PNGHeader) -> [UInt8]? {
        let bytesPerPixel = header.channels
        let stride = header.width * bytesPerPixel
        var samples = Array(repeating: UInt8(0), count: stride * header.height)
        for row in 0..<header.height {
            let filter = raw[row * (stride + 1)]
            guard filter <= 4 else { return nil }
            let source = row * (stride + 1) + 1
            let target = row * stride
            for column in 0..<stride {
                let hasLeft = column >= bytesPerPixel
                let left = hasLeft ? samples[target + column - bytesPerPixel] : 0
                let up = row > 0 ? samples[target - stride + column] : 0
                let upLeft = hasLeft && row > 0 ? samples[target - stride + column - bytesPerPixel] : 0
                let prediction = predict(filter, left: left, up: up, upLeft: upLeft)
                samples[target + column] = raw[source + column] &+ prediction
            }
        }
        return samples
    }

    static func predict(_ filter: UInt8, left: UInt8, up: UInt8, upLeft: UInt8) -> UInt8 {
        switch filter {
        case 1: left
        case 2: up
        case 3: UInt8((Int(left) + Int(up)) / 2)
        case 4: paeth(left: Int(left), up: Int(up), upLeft: Int(upLeft))
        default: 0
        }
    }

    static func paeth(left: Int, up: Int, upLeft: Int) -> UInt8 {
        let estimate = left + up - upLeft
        let toLeft = abs(estimate - left)
        let toUp = abs(estimate - up)
        let toUpLeft = abs(estimate - upLeft)
        if toLeft <= toUp, toLeft <= toUpLeft { return UInt8(left) }
        return toUp <= toUpLeft ? UInt8(up) : UInt8(upLeft)
    }
}

/// Expands unfiltered samples of any supported color type into RGBA.
enum PNGColor {
    static func expand(_ samples: [UInt8], file: PNGFile) -> [UInt8]? {
        let transparency = file.transparency
        switch file.header.colorType {
        case 0: return gray(samples, transparency: transparency)
        case 2: return rgb(samples, transparency: transparency)
        case 3: return indexed(samples, palette: file.palette ?? [], transparency: transparency ?? [])
        case 4: return grayAlpha(samples)
        default: return samples
        }
    }

    /// `tRNS` for grayscale is one 16-bit sample; with 8-bit depth only its low byte can match.
    private static func gray(_ samples: [UInt8], transparency: [UInt8]?) -> [UInt8]? {
        let key = transparency.flatMap { $0.count == 2 ? PNGFile.uint16($0, at: 0) : nil }
        var rgba: [UInt8] = []
        rgba.reserveCapacity(samples.count * 4)
        for value in samples {
            appendPixel(&rgba, red: value, green: value, blue: value, alpha: Int(value) == key ? 0 : 255)
        }
        return rgba
    }

    /// `tRNS` for RGB is three 16-bit samples naming one fully transparent color.
    private static func rgb(_ samples: [UInt8], transparency: [UInt8]?) -> [UInt8]? {
        // The key packs the three 16-bit samples into one number.
        let key = transparency.flatMap { trns in
            trns.count == 6 ? [0, 2, 4].reduce(0) { $0 << 16 | PNGFile.uint16(trns, at: $1) } : nil
        }
        var rgba: [UInt8] = []
        rgba.reserveCapacity(samples.count / 3 * 4)
        for start in stride(from: 0, to: samples.count, by: 3) {
            let red = samples[start]
            let green = samples[start + 1]
            let blue = samples[start + 2]
            let isKey = key == Int(red) << 32 | Int(green) << 16 | Int(blue)
            appendPixel(&rgba, red: red, green: green, blue: blue, alpha: isKey ? 0 : 255)
        }
        return rgba
    }

    /// `tRNS` for indexed color is one alpha per palette entry; entries past its end are opaque.
    private static func indexed(_ samples: [UInt8], palette: [UInt8], transparency: [UInt8]) -> [UInt8]? {
        let entries = palette.count / 3
        guard transparency.count <= entries else { return nil }
        var rgba: [UInt8] = []
        rgba.reserveCapacity(samples.count * 4)
        for sample in samples {
            let index = Int(sample)
            guard index < entries else { return nil }
            let alpha = index < transparency.count ? transparency[index] : 255
            let base = index * 3
            appendPixel(&rgba, red: palette[base], green: palette[base + 1], blue: palette[base + 2], alpha: alpha)
        }
        return rgba
    }

    private static func grayAlpha(_ samples: [UInt8]) -> [UInt8] {
        var rgba: [UInt8] = []
        rgba.reserveCapacity(samples.count * 2)
        for start in stride(from: 0, to: samples.count, by: 2) {
            let value = samples[start]
            appendPixel(&rgba, red: value, green: value, blue: value, alpha: samples[start + 1])
        }
        return rgba
    }

    private static func appendPixel(_ rgba: inout [UInt8], red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        rgba.append(red)
        rgba.append(green)
        rgba.append(blue)
        rgba.append(alpha)
    }
}

extension PNGFile {
    static func uint16(_ bytes: [UInt8], at offset: Int) -> Int {
        Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }
}
