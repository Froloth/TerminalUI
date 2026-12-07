/// Why a compressed stream was rejected. Callers of `Inflate` only see `nil`.
enum InflateError: Error {
    case truncated
    case malformed
    case tooLarge
}

/// Reads bits least significant first, the order DEFLATE packs them in.
struct BitReader {
    private let bytes: [UInt8]
    private var position: Int
    private var buffer: UInt64 = 0
    private var count = 0

    init(_ bytes: [UInt8], position: Int) {
        self.bytes = bytes
        self.position = position
    }

    /// The index of the first byte no bit has been read from.
    var bytePosition: Int { position - count / 8 }

    /// Reads `needed` bits, at most 32, as an unsigned number.
    mutating func bits(_ needed: Int) throws(InflateError) -> Int {
        while count < needed {
            guard position < bytes.count else { throw .truncated }
            buffer |= UInt64(bytes[position]) << UInt64(count)
            position += 1
            count += 8
        }
        let value = Int(buffer & ((1 << UInt64(needed)) - 1))
        buffer >>= UInt64(needed)
        count -= needed
        return value
    }

    /// Drops the bits left in the current byte.
    mutating func alignToByte() {
        let drop = count % 8
        buffer >>= UInt64(drop)
        count -= drop
    }
}

/// A canonical Huffman code, decoded one bit at a time as in RFC 1951 section 3.2.2.
struct HuffmanTable {
    static let maxBits = 15

    /// How many codes have each length, index 0 unused.
    private let counts: [Int]
    /// Symbols ordered by code.
    private let symbols: [Int]
    /// True when the lengths describe more codes than the bit space holds.
    let isOverSubscribed: Bool

    /// Builds the code from one length per symbol. Each length is in `0...maxBits`; `0` means unused.
    init(lengths: [Int]) {
        var lengthCounts = Array(repeating: 0, count: Self.maxBits + 1)
        for length in lengths { lengthCounts[length] += 1 }
        var left = 1
        var overSubscribed = false
        for bits in 1...Self.maxBits {
            left = (left << 1) - lengthCounts[bits]
            if left < 0 { overSubscribed = true }
        }
        var offsets = Array(repeating: 0, count: Self.maxBits + 1)
        for bits in 1..<Self.maxBits {
            offsets[bits + 1] = offsets[bits] + lengthCounts[bits]
        }
        var ordered = Array(repeating: 0, count: lengths.count)
        if !overSubscribed {
            for (symbol, length) in lengths.enumerated() where length != 0 {
                ordered[offsets[length]] = symbol
                offsets[length] += 1
            }
        }
        self.counts = lengthCounts
        self.symbols = ordered
        self.isOverSubscribed = overSubscribed
    }

    /// Reads one symbol. A bit pattern no symbol uses is malformed.
    func decode(_ reader: inout BitReader) throws(InflateError) -> Int {
        var code = 0
        var first = 0
        var index = 0
        for bits in 1...Self.maxBits {
            code |= try reader.bits(1)
            let count = counts[bits]
            if code - first < count { return symbols[index + code - first] }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        throw .malformed
    }
}

/// Pure Swift zlib (RFC 1950) and DEFLATE (RFC 1951) decompression, with a hard output limit so a corrupt
/// or hostile stream fails fast instead of exhausting memory.
enum Inflate {
    /// Decompresses a zlib stream: header check, DEFLATE data, then the Adler-32 of the output.
    /// Returns `nil` for a malformed or truncated stream, or one that inflates past `maxOutputBytes`.
    static func zlib(_ data: [UInt8], maxOutputBytes: Int) -> [UInt8]? {
        guard data.count >= 6 else { return nil }
        let method = Int(data[0])
        let flags = Int(data[1])
        guard (method << 8 | flags).isMultiple(of: 31), method & 0x0F == 8, method >> 4 <= 7, flags & 0x20 == 0 else {
            return nil
        }
        var inflater = Inflater(reader: BitReader(data, position: 2), limit: maxOutputBytes)
        guard (try? inflater.run()) != nil else { return nil }
        let checksumStart = inflater.reader.bytePosition
        guard checksumStart + 4 <= data.count else { return nil }
        let expected = data[checksumStart..<checksumStart + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return adler32(inflater.output) == expected ? inflater.output : nil
    }

    /// Decompresses raw DEFLATE data with no zlib wrapper.
    static func deflate(_ data: [UInt8], maxOutputBytes: Int) -> [UInt8]? {
        var inflater = Inflater(reader: BitReader(data, position: 0), limit: maxOutputBytes)
        guard (try? inflater.run()) != nil else { return nil }
        return inflater.output
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        let modulus: UInt32 = 65_521
        var low: UInt32 = 1
        var high: UInt32 = 0
        var index = 0
        while index < bytes.count {
            // 5552 bytes is the longest run whose sums cannot overflow 32 bits before the reduction.
            let end = min(bytes.count, index + 5_552)
            for byte in bytes[index..<end] {
                low += UInt32(byte)
                high += low
            }
            low %= modulus
            high %= modulus
            index = end
        }
        return high << 16 | low
    }
}

/// The state of one DEFLATE decompression.
struct Inflater {
    private static let lengthBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227,
        258
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    ]
    private static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1_025, 1_537, 2_049, 3_073,
        4_097, 6_145, 8_193, 12_289, 16_385, 24_577
    ]
    private static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    ]
    /// The order code length code lengths are stored in.
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static let fixedLiterals = HuffmanTable(
        lengths: Array(repeating: 8, count: 144) + Array(repeating: 9, count: 112)
            + Array(repeating: 7, count: 24) + Array(repeating: 8, count: 8)
    )
    private static let fixedDistances = HuffmanTable(lengths: Array(repeating: 5, count: 30))

    var reader: BitReader
    let limit: Int
    private(set) var output: [UInt8] = []

    init(reader: BitReader, limit: Int) {
        self.reader = reader
        self.limit = max(0, limit)
    }

    /// Inflates blocks until the final one, then aligns the reader to the next byte.
    mutating func run() throws(InflateError) {
        var isFinal = false
        while !isFinal {
            isFinal = try reader.bits(1) == 1
            switch try reader.bits(2) {
            case 0: try copyStored()
            case 1: try decodeBlock(literals: Self.fixedLiterals, distances: Self.fixedDistances)
            case 2:
                let tables = try readDynamicTables()
                try decodeBlock(literals: tables.literals, distances: tables.distances)
            default: throw .malformed
            }
        }
        reader.alignToByte()
    }

    private mutating func copyStored() throws(InflateError) {
        reader.alignToByte()
        let length = try reader.bits(16)
        let complement = try reader.bits(16)
        guard length == ~complement & 0xFFFF else { throw .malformed }
        guard output.count + length <= limit else { throw .tooLarge }
        for _ in 0..<length {
            let byte = try reader.bits(8)
            output.append(UInt8(byte))
        }
    }

    private mutating func decodeBlock(literals: HuffmanTable, distances: HuffmanTable) throws(InflateError) {
        while true {
            let symbol = try literals.decode(&reader)
            if symbol < 256 {
                guard output.count < limit else { throw .tooLarge }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                try copyMatch(lengthSymbol: symbol - 257, distances: distances)
            }
        }
    }

    private mutating func copyMatch(lengthSymbol: Int, distances: HuffmanTable) throws(InflateError) {
        guard lengthSymbol < Self.lengthBase.count else { throw .malformed }
        let length = try Self.lengthBase[lengthSymbol] + reader.bits(Self.lengthExtra[lengthSymbol])
        let distanceSymbol = try distances.decode(&reader)
        guard distanceSymbol < Self.distanceBase.count else { throw .malformed }
        let distance = try Self.distanceBase[distanceSymbol] + reader.bits(Self.distanceExtra[distanceSymbol])
        guard distance <= output.count else { throw .malformed }
        guard output.count + length <= limit else { throw .tooLarge }
        let start = output.count - distance
        for offset in 0..<length {
            output.append(output[start + offset])
        }
    }

    private mutating func readDynamicTables() throws(InflateError) -> DynamicTables {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw .malformed }
        var codeLengthLengths = Array(repeating: 0, count: Self.codeLengthOrder.count)
        for index in 0..<codeLengthCount {
            codeLengthLengths[Self.codeLengthOrder[index]] = try reader.bits(3)
        }
        let codeLengthTable = HuffmanTable(lengths: codeLengthLengths)
        guard !codeLengthTable.isOverSubscribed else { throw .malformed }
        let lengths = try readCodeLengths(count: literalCount + distanceCount, using: codeLengthTable)
        guard lengths[256] != 0 else { throw .malformed }
        let literals = HuffmanTable(lengths: Array(lengths[..<literalCount]))
        let distances = HuffmanTable(lengths: Array(lengths[literalCount...]))
        guard !literals.isOverSubscribed, !distances.isOverSubscribed else { throw .malformed }
        return DynamicTables(literals: literals, distances: distances)
    }

    private mutating func readCodeLengths(count: Int, using table: HuffmanTable) throws(InflateError) -> [Int] {
        var lengths: [Int] = []
        lengths.reserveCapacity(count)
        while lengths.count < count {
            let symbol = try table.decode(&reader)
            let run: (value: Int, times: Int)
            switch symbol {
            case 0...15: run = (symbol, 1)
            case 16:
                guard let previous = lengths.last else { throw .malformed }
                run = try (previous, 3 + reader.bits(2))
            case 17: run = try (0, 3 + reader.bits(3))
            case 18: run = try (0, 11 + reader.bits(7))
            default: throw .malformed
            }
            guard lengths.count + run.times <= count else { throw .malformed }
            lengths += repeatElement(run.value, count: run.times)
        }
        return lengths
    }
}

/// The two codes a dynamic Huffman block declares.
struct DynamicTables {
    let literals: HuffmanTable
    let distances: HuffmanTable
}
