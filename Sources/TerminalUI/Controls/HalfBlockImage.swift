/// An image as 8-bit RGBA pixels, row by row from the top-left corner, with straight (not premultiplied) alpha.
public struct RGBAImage: Sendable, Hashable {
    public let pixelSize: TerminalSize
    public let rgba: [UInt8]

    /// Creates an image, or returns `nil` when the size is empty or `rgba` is not four bytes per pixel.
    public init?(pixelSize: TerminalSize, rgba: [UInt8]) {
        guard pixelSize.width > 0, pixelSize.height > 0, rgba.count == pixelSize.width * pixelSize.height * 4 else {
            return nil
        }
        self.pixelSize = pixelSize
        self.rgba = rgba
    }

    private init(trusted pixelSize: TerminalSize, rgba: [UInt8]) {
        self.pixelSize = pixelSize
        self.rgba = rgba
    }

    /// The image resampled to `targetWidth` by `targetHeight` pixels, each at least 1.
    ///
    /// Along an axis that shrinks, each output pixel is the alpha-weighted average of the source pixels it
    /// covers. Along an axis that grows, it is the source pixel under its center.
    public func sampled(width targetWidth: Int, height targetHeight: Int) -> Self {
        let size = TerminalSize(width: max(1, targetWidth), height: max(1, targetHeight))
        guard size != pixelSize else { return self }
        var output: [UInt8] = []
        output.reserveCapacity(size.area * 4)
        for row in 0..<size.height {
            let rows = Self.span(row, target: size.height, source: pixelSize.height)
            for column in 0..<size.width {
                let columns = Self.span(column, target: size.width, source: pixelSize.width)
                appendAverage(rows: rows, columns: columns, to: &output)
            }
        }
        return Self(trusted: size, rgba: output)
    }

    /// The source pixels behind output pixel `index` along one axis.
    private static func span(_ index: Int, target: Int, source: Int) -> Range<Int> {
        if target >= source {
            let center = (2 * index + 1) * source / (2 * target)
            return center..<center + 1
        }
        let start = index * source / target
        return start..<max(start + 1, (index + 1) * source / target)
    }

    /// Averages color weighted by alpha, so transparent pixels do not darken the result.
    private func appendAverage(rows: Range<Int>, columns: Range<Int>, to output: inout [UInt8]) {
        var sums = [0, 0, 0, 0]
        for row in rows {
            for column in columns {
                let base = (row * pixelSize.width + column) * 4
                let alpha = Int(rgba[base + 3])
                sums[0] += Int(rgba[base]) * alpha
                sums[1] += Int(rgba[base + 1]) * alpha
                sums[2] += Int(rgba[base + 2]) * alpha
                sums[3] += alpha
            }
        }
        let count = rows.count * columns.count
        for channel in 0..<3 {
            output.append(sums[3] > 0 ? UInt8(sums[channel] / sums[3]) : 0)
        }
        output.append(UInt8(sums[3] / count))
    }

    /// The pixel at `x`, `y` composited over black.
    func colorOverBlack(x: Int, y: Int) -> Color {
        let base = (y * pixelSize.width + x) * 4
        let alpha = Int(rgba[base + 3])
        func channel(_ offset: Int) -> UInt8 {
            UInt8((Int(rgba[base + offset]) * alpha + 127) / 255)
        }
        return .rgb(red: channel(0), green: channel(1), blue: channel(2))
    }
}

/// An image drawn with text cells: each cell shows two pixels stacked, as an upper half block (`▀`) whose
/// foreground is the top pixel and background the bottom one. It works in any truecolor terminal.
///
/// Transparent pixels are composited over black. The view is exactly `cellSize` cells large; the image is
/// resampled to `cellSize.width` by `2 * cellSize.height` pixels.
public struct HalfBlockImage: View, PrimitiveView {
    public typealias Body = Never

    let image: RGBAImage
    let cellSize: TerminalSize

    /// Shows `image`. Without a `cellSize`, one cell is one pixel wide and two pixels tall.
    public init(_ image: RGBAImage, cellSize: TerminalSize? = nil) {
        self.image = image
        self.cellSize = cellSize ?? TerminalSize(
            width: image.pixelSize.width,
            height: max(1, (image.pixelSize.height + 1) / 2)
        )
    }

    func resolve(_ node: ViewNode, in _: ViewGraph) -> [ChildSpec] {
        node.element = HalfBlockImageElement(image: image, cellSize: cellSize)
        return []
    }
}

struct HalfBlockImageElement: NodeElement {
    /// The resampled image kept in the node, so an unchanged image is not resampled on every frame.
    private struct Cache {
        let source: RGBAImage
        let sampled: RGBAImage
    }

    let image: RGBAImage
    let cellSize: TerminalSize

    func sizeThatFits(_: ProposedViewSize, node _: ViewNode, graph _: ViewGraph) -> TerminalSize {
        cellSize
    }

    func paint(node: ViewNode, graph _: ViewGraph, in painter: inout Painter) {
        guard cellSize.area > 0 else { return }
        let pixels = sampledImage(in: node)
        for row in 0..<cellSize.height {
            for column in 0..<cellSize.width {
                let top = pixels.colorOverBlack(x: column, y: row * 2)
                let bottom = pixels.colorOverBlack(x: column, y: row * 2 + 1)
                if top == bottom {
                    painter.put(" ", width: 1, x: column, y: row, style: CellStyle(background: top))
                } else {
                    painter.put("▀", width: 1, x: column, y: row, style: CellStyle(foreground: top, background: bottom))
                }
            }
        }
    }

    func debugSummary(node _: ViewNode) -> String? {
        "halfBlock \(image.pixelSize.width)x\(image.pixelSize.height)"
    }

    private func sampledImage(in node: ViewNode) -> RGBAImage {
        let width = cellSize.width
        let height = cellSize.height * 2
        if let cache = node.storage as? Cache, cache.sampled.pixelSize == TerminalSize(width: width, height: height),
           cache.source == image {
            return cache.sampled
        }
        let sampled = image.sampled(width: width, height: height)
        node.storage = Cache(source: image, sampled: sampled)
        return sampled
    }
}
