/// A stretch of one line that comes from one text segment.
public struct ShapedRun: Sendable, Equatable {
    public var text: String
    public var cols: Int
    /// Index of the `Text` segment the run belongs to.
    public var segment: Int
}

/// One wrapped line and the columns it occupies.
public struct ShapedLine: Sendable, Equatable {
    public var runs: [ShapedRun]
    public var cols: Int

    public var text: String {
        runs.map(\.text).joined()
    }
}

/// Text wrapped for a given width.
public struct ShapedText: Sendable, Equatable {
    public var lines: [ShapedLine]
    /// Columns of the widest line.
    public var usedCols: Int
    /// The width the text was wrapped at. `TextShaper.unbounded` when no line had to be broken, because
    /// such a result is valid at every width from `usedCols` up.
    public var maxWidth: Int
    /// True when a line limit cut the text and a line carries `…`.
    public var isTruncated: Bool

    /// Narrowest width at which wrapping gives exactly these lines. A greedy wrap at any width from
    /// `usedCols` to `maxWidth` fits the same words on every line. A truncated result is reused only at
    /// its own width.
    public var reusableFrom: Int { isTruncated ? maxWidth : usedCols }
}

/// What a text node asks the shaper for.
public struct TextShapeRequest: Sendable, Hashable {
    public var text: String
    /// Characters in each segment of a concatenated text. Empty for a single segment.
    public var segmentLengths: [Int]
    public var maxWidth: Int
    /// Zero means no limit.
    public var lineLimit: Int
    public var truncation: TruncationMode

    public init(
        text: String,
        segmentLengths: [Int] = [],
        maxWidth: Int = TextShaper.unbounded,
        lineLimit: Int = 0,
        truncation: TruncationMode = .tail
    ) {
        self.text = text
        self.segmentLengths = segmentLengths
        self.maxWidth = maxWidth
        self.lineLimit = lineLimit
        self.truncation = truncation
    }
}

/// Wraps text into lines of terminal cells. Pure: the same request always gives the same result.
public enum TextShaper {
    public static let unbounded = LayoutLimits.infinityDimension

    /// Breaks text at spaces where it can and inside a word where it must. Wide graphemes (Hangul, CJK,
    /// emoji) may break between any two of them. Control characters are dropped, so text from outside
    /// cannot carry escape sequences into a frame.
    public static func shape(_ request: TextShapeRequest) -> ShapedText {
        let width = min(max(1, request.maxWidth), unbounded)
        var breaker = LineBreaker(
            maxWidth: width,
            lineLimit: request.lineLimit > 0 ? request.lineLimit : Int.max,
            truncation: request.truncation
        )
        breaker.consume(TextAtom.paragraphs(of: request.text, segmentLengths: request.segmentLengths))
        let lines = breaker.lines.map(TextAtom.line)
        return ShapedText(
            lines: lines,
            usedCols: lines.reduce(0) { max($0, $1.cols) },
            maxWidth: breaker.didWrap || breaker.isTruncated ? width : unbounded,
            isTruncated: breaker.isTruncated
        )
    }

    public static func shape(_ text: String, maxWidth: Int = unbounded, lineLimit: Int = 0) -> ShapedText {
        shape(TextShapeRequest(text: text, maxWidth: maxWidth, lineLimit: lineLimit))
    }
}

/// One visible grapheme with its width and the segment it came from.
struct TextAtom {
    var character: Character
    var width: Int
    var segment: Int

    var isSpace: Bool { character == " " }

    static func ellipsis(segment: Int) -> Self {
        Self(character: "…", width: 1, segment: segment)
    }

    /// Splits text into paragraphs of visible atoms. Tabs become spaces and zero-width graphemes are dropped.
    static func paragraphs(of text: String, segmentLengths: [Int]) -> [[Self]] {
        var result: [[Self]] = [[]]
        var current = 0
        var remaining = segmentLengths.first ?? Int.max
        for grapheme in text {
            while remaining == 0, current + 1 < segmentLengths.count {
                current += 1
                remaining = segmentLengths[current]
            }
            remaining -= 1
            if grapheme.isNewline {
                result.append([])
                continue
            }
            let visible: Character = grapheme == "\t" ? " " : grapheme
            let cols = GraphemeWidth.width(of: visible)
            if cols > 0 {
                result[result.count - 1].append(Self(character: visible, width: cols, segment: current))
            }
        }
        return result
    }

    /// Joins the atoms of one line into runs of equal segment.
    static func line(_ atoms: [Self]) -> ShapedLine {
        var runs: [ShapedRun] = []
        var total = 0
        for atom in atoms {
            total += atom.width
            if let last = runs.indices.last, runs[last].segment == atom.segment {
                runs[last].text.append(atom.character)
                runs[last].cols += atom.width
            } else {
                runs.append(ShapedRun(text: String(atom.character), cols: atom.width, segment: atom.segment))
            }
        }
        return ShapedLine(runs: runs, cols: total)
    }

    static func cols(_ atoms: some Sequence<Self>) -> Int {
        atoms.reduce(0) { $0 + $1.width }
    }
}

/// Where one line ends and the next begins.
private struct LineBreak {
    /// One past the last atom on the line.
    var end: Int
    /// The first atom of the next line. Spaces between `end` and `next` are dropped.
    var next: Int
}

private struct LineBreaker {
    let maxWidth: Int
    let lineLimit: Int
    let truncation: TruncationMode

    private(set) var lines: [[TextAtom]] = []
    private(set) var didWrap = false
    private(set) var isTruncated = false

    mutating func consume(_ paragraphs: [[TextAtom]]) {
        for (offset, paragraph) in paragraphs.enumerated() {
            wrap(paragraph, hasMoreParagraphs: offset < paragraphs.count - 1)
            if isTruncated { return }
        }
    }

    private mutating func wrap(_ paragraph: [TextAtom], hasMoreParagraphs: Bool) {
        var start = 0
        while true {
            if lines.count == lineLimit - 1 {
                appendLastLine(Array(paragraph[start...]), hasMoreParagraphs: hasMoreParagraphs)
                return
            }
            let lineBreak = scan(paragraph, from: start)
            lines.append(Array(paragraph[start..<lineBreak.end]))
            if lineBreak.next >= paragraph.count { return }
            didWrap = true
            start = lineBreak.next
        }
    }

    /// Finds the end of the line that starts at `start` by taking as many atoms as fit.
    private func scan(_ paragraph: [TextAtom], from start: Int) -> LineBreak {
        var cols = 0
        var candidate: LineBreak?
        var position = start
        while position < paragraph.count {
            let atom = paragraph[position]
            if cols + atom.width > maxWidth {
                return overflow(paragraph, at: position, start: start, candidate: candidate)
            }
            if atom.isSpace {
                let extends = candidate?.next == position && position > start && paragraph[position - 1].isSpace
                candidate = LineBreak(end: extends ? candidate?.end ?? position : position, next: position + 1)
            } else if atom.width == 2 {
                candidate = LineBreak(end: position + 1, next: position + 1)
            }
            cols += atom.width
            position += 1
        }
        return LineBreak(end: paragraph.count, next: paragraph.count)
    }

    /// The break to use when the atom at `position` does not fit on the line.
    private func overflow(_ paragraph: [TextAtom], at position: Int, start: Int, candidate: LineBreak?) -> LineBreak {
        let atom = paragraph[position]
        if atom.isSpace {
            var next = position
            while next < paragraph.count, paragraph[next].isSpace { next += 1 }
            return LineBreak(end: position, next: next)
        }
        if atom.width == 2, position > start {
            return LineBreak(end: position, next: position)
        }
        if let candidate { return candidate }
        // A word longer than the line is cut where the line ends. One atom is always taken.
        let end = max(position, start + 1)
        return LineBreak(end: end, next: end)
    }

    /// The last line a limit allows holds the rest of the paragraph, cut with an ellipsis when it is too long.
    private mutating func appendLastLine(_ rest: [TextAtom], hasMoreParagraphs: Bool) {
        if TextAtom.cols(rest) <= maxWidth {
            guard hasMoreParagraphs else {
                lines.append(rest)
                return
            }
            isTruncated = true
            lines.append(Self.tail(rest, maxWidth: maxWidth))
            return
        }
        isTruncated = true
        switch truncation {
        case .tail: lines.append(Self.tail(rest, maxWidth: maxWidth))
        case .head: lines.append(Self.head(rest, maxWidth: maxWidth))
        case .middle: lines.append(Self.middle(rest, maxWidth: maxWidth))
        }
    }

    private static func prefix(_ atoms: [TextAtom], cols: Int) -> [TextAtom] {
        var used = 0
        var result: [TextAtom] = []
        for atom in atoms {
            if used + atom.width > cols { break }
            used += atom.width
            result.append(atom)
        }
        return result
    }

    private static func suffix(_ atoms: [TextAtom], cols: Int) -> [TextAtom] {
        prefix(atoms.reversed(), cols: cols).reversed()
    }

    private static func tail(_ atoms: [TextAtom], maxWidth: Int) -> [TextAtom] {
        var kept = prefix(atoms, cols: maxWidth - 1)
        while kept.last?.isSpace == true { kept.removeLast() }
        let segment = kept.last?.segment ?? atoms.first?.segment ?? 0
        return kept + [.ellipsis(segment: segment)]
    }

    private static func head(_ atoms: [TextAtom], maxWidth: Int) -> [TextAtom] {
        let kept = suffix(atoms, cols: maxWidth - 1)
        let segment = kept.first?.segment ?? atoms.last?.segment ?? 0
        return [.ellipsis(segment: segment)] + kept
    }

    private static func middle(_ atoms: [TextAtom], maxWidth: Int) -> [TextAtom] {
        let available = maxWidth - 1
        let leading = prefix(atoms, cols: (available + 1) / 2)
        let trailing = suffix(Array(atoms[leading.count...]), cols: available / 2)
        let segment = leading.last?.segment ?? atoms.first?.segment ?? 0
        return leading + [.ellipsis(segment: segment)] + trailing
    }
}
