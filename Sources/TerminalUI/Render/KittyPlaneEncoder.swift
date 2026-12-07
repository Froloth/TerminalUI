/// Diffs the image placements of two frames into Kitty graphics protocol commands.
///
/// Image data is transmitted once per content hash and referenced by a numeric image id after that. A
/// placement that is unchanged costs nothing; one that moved is placed again under the same placement id,
/// which moves it; one that is gone is deleted. Image data no placement uses any more is freed.
struct KittyPlaneEncoder: Sendable {
    static let chunkSize = 4096
    static let deleteAllPlacements = "\u{1B}_Ga=d,d=a,q=2\u{1B}\\"

    /// Image id by content hash, for every image the terminal holds.
    private var imageIDs: [UInt64: UInt32] = [:]
    private var nextImageID: UInt32 = 1

    init(transmitted placements: [KittyPlacement] = []) {
        for placement in placements {
            _ = imageID(for: placement.image.contentHash)
        }
    }

    var transmittedImageCount: Int { imageIDs.count }

    mutating func encode(previous: [KittyPlacement], next: [KittyPlacement]) -> String {
        guard !previous.isEmpty || !next.isEmpty else { return "" }
        var output = ""
        let nextByID = Dictionary(next.map { ($0.id, $0) }) { _, last in last }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }) { _, last in last }
        for old in previous where nextByID[old.id]?.image.contentHash != old.image.contentHash {
            guard let image = imageIDs[old.image.contentHash] else { continue }
            output += Self.command("a=d,d=i,i=\(image),p=\(old.id),q=2")
        }
        for placement in next where previousByID[placement.id] != placement {
            let hash = placement.image.contentHash
            if imageIDs[hash] == nil {
                output += Self.transmit(placement.image, id: imageID(for: hash))
            }
            output += Self.place(placement, image: imageID(for: hash))
        }
        let live = Set(next.map(\.image.contentHash))
        for (hash, image) in imageIDs.sorted(by: { $0.value < $1.value }) where !live.contains(hash) {
            output += Self.command("a=d,d=I,i=\(image),q=2")
            imageIDs[hash] = nil
        }
        return output
    }

    private mutating func imageID(for hash: UInt64) -> UInt32 {
        if let existing = imageIDs[hash] { return existing }
        let assigned = nextImageID
        nextImageID += 1
        imageIDs[hash] = assigned
        return assigned
    }

    private static func command(_ control: String, payload: String = "") -> String {
        "\u{1B}_G\(control)\(payload.isEmpty ? "" : ";")\(payload)\u{1B}\\"
    }

    private static func place(_ placement: KittyPlacement, image: UInt32) -> String {
        let rect = placement.cellRect
        let move = "\u{1B}[\(rect.minY + 1);\(rect.minX + 1)H"
        let control = "a=p,i=\(image),p=\(placement.id),c=\(rect.width),r=\(rect.height),z=\(placement.zIndex),C=1,q=2"
        return move + command(control)
    }

    /// Sends the image data in base64 chunks. Every chunk but the last is marked `m=1`.
    private static func transmit(_ image: KittyImageData, id: UInt32) -> String {
        let encoded = Array(Base64.encode(image.bytes).utf8)
        var format = "f=100"
        if image.format == .rgba32 {
            format = "f=32,s=\(image.pixelSize.width),v=\(image.pixelSize.height)"
        }
        var output = ""
        var offset = 0
        repeat {
            let end = min(encoded.count, offset + chunkSize)
            let more = end < encoded.count ? 1 : 0
            let control = offset == 0 ? "a=t,\(format),i=\(id),q=2,m=\(more)" : "m=\(more)"
            let chunk = String(validating: encoded[offset..<end], as: UTF8.self) ?? ""
            output += command(control, payload: chunk)
            offset = end
        } while offset < encoded.count
        return output
    }
}

/// RFC 4648 base64 without line breaks.
enum Base64 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    private static let padding = UInt8(ascii: "=")

    static func encode(_ bytes: [UInt8]) -> String {
        var output: [UInt8] = []
        output.reserveCapacity((bytes.count + 2) / 3 * 4)
        var index = 0
        while index < bytes.count {
            let first = bytes[index]
            let second = index + 1 < bytes.count ? bytes[index + 1] : nil
            let third = index + 2 < bytes.count ? bytes[index + 2] : nil
            let triple = UInt32(first) << 16 | UInt32(second ?? 0) << 8 | UInt32(third ?? 0)
            output.append(alphabet[Int(triple >> 18 & 0x3F)])
            output.append(alphabet[Int(triple >> 12 & 0x3F)])
            output.append(second == nil ? padding : alphabet[Int(triple >> 6 & 0x3F)])
            output.append(third == nil ? padding : alphabet[Int(triple & 0x3F)])
            index += 3
        }
        return String(validating: output, as: UTF8.self) ?? ""
    }
}
