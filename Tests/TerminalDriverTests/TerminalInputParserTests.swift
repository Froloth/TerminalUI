import TerminalDriver
import TerminalUI
import Testing

/// Decodes `input` whole, cut once at every position, and byte by byte, and expects the same events.
private func expectDecodes(
    _ input: [UInt8], as expected: [TerminalEvent], sourceLocation: SourceLocation = #_sourceLocation
) {
    var whole = TerminalInputParser()
    #expect(whole.feed(input) + whole.flush() == expected, "whole", sourceLocation: sourceLocation)
    for cut in 1..<max(1, input.count) {
        var parser = TerminalInputParser()
        let decoded = parser.feed(input[..<cut]) + parser.feed(input[cut...]) + parser.flush()
        #expect(decoded == expected, "cut at \(cut)", sourceLocation: sourceLocation)
    }
    var parser = TerminalInputParser()
    let decoded = input.flatMap { parser.feed(CollectionOfOne($0)) } + parser.flush()
    #expect(decoded == expected, "byte by byte", sourceLocation: sourceLocation)
    #expect(!parser.hasPendingBytes, sourceLocation: sourceLocation)
}

@Suite struct TerminalInputParserTests {
    @Test func multiByteUTF8AcrossEveryBoundary() {
        expectDecodes(bytes("aé 한🙂"), as: characters("aé 한🙂"))
    }

    @Test func invalidAndCutShortUTF8BecomeReplacementCharacters() {
        var parser = TerminalInputParser()
        #expect(parser.feed([0x61, 0xFF, 0x62, 0xE3, 0x41]) == characters("a\u{FFFD}b\u{FFFD}A"))
        #expect(parser.feed([0xED, 0x95]).isEmpty)
        #expect(parser.hasPendingBytes)
        #expect(parser.flush() == characters("\u{FFFD}"))
        #expect(!parser.hasPendingBytes)
    }

    @Test func controlKeys() {
        let input: [UInt8] = [0x01, 0x1A, 0x03, 0x09, 0x0D, 0x0A, 0x7F, 0x08, 0x00, 0x1C, 0x1F, 0x20]
        expectDecodes(input, as: [
            key(.character("a"), .control), key(.character("z"), .control), key(.character("c"), .control),
            key(.tab), key(.return), key(.return), key(.delete), key(.delete), key(.space, .control),
            key(.character("\\"), .control), key(.character("_"), .control), key(.space)
        ])
    }

    @Test func standaloneEscapeWaitsForFlush() {
        var parser = TerminalInputParser()
        #expect(parser.feed([0x1B]).isEmpty)
        #expect(parser.hasPendingBytes)
        #expect(parser.flush() == [key(.escape)])
        #expect(!parser.hasPendingBytes)
        #expect(parser.flush().isEmpty)
        #expect(parser.feed([0x1B, 0x1B]) == [key(.escape)])
        #expect(parser.flush() == [key(.escape)])
    }

    @Test func flushResolvesUnfinishedSequences() {
        var parser = TerminalInputParser()
        #expect(parser.feed(bytes("\u{1B}[1;")).isEmpty)
        #expect(parser.flush() == [key(.escape)] + characters("[1;"))
        #expect(parser.feed(bytes("\u{1B}O")).isEmpty)
        #expect(parser.flush() == [key(.escape), key(.character("O"))])
    }

    @Test func optionPrefixedKeys() {
        expectDecodes(bytes("\u{1B}x\u{1B} \u{1B}\u{7F}"), as: [
            key(.character("x"), .option), key(.space, .option), key(.delete, .option)
        ])
    }

    @Test func navigationAndEditingKeys() {
        let input = "\u{1B}[A\u{1B}[B\u{1B}[C\u{1B}[D\u{1B}[H\u{1B}[F\u{1B}[1~\u{1B}[4~\u{1B}[7~\u{1B}[8~"
            + "\u{1B}[5~\u{1B}[6~\u{1B}[3~\u{1B}[2~\u{1B}[Z"
        expectDecodes(bytes(input), as: [
            key(.upArrow), key(.downArrow), key(.rightArrow), key(.leftArrow), key(.home), key(.end),
            key(.home), key(.end), key(.home), key(.end), key(.pageUp), key(.pageDown), key(.deleteForward),
            key(.character(TerminalInputParser.insertKeyCharacter)), key(.backtab)
        ])
    }

    @Test func functionKeys() {
        let csi = [11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 23, 24].map { "\u{1B}[\($0)~" }.joined()
        let ss3 = "\u{1B}OP\u{1B}OQ\u{1B}OR\u{1B}OS"
        expectDecodes(bytes(csi + ss3), as: (1...12).map { key(.function($0)) } + (1...4).map { key(.function($0)) })
    }

    @Test func applicationCursorAndKeypadKeys() {
        expectDecodes(bytes("\u{1B}OA\u{1B}OD\u{1B}OH\u{1B}OF\u{1B}Op\u{1B}Oy\u{1B}Ok\u{1B}OM"), as: [
            key(.upArrow), key(.leftArrow), key(.home), key(.end),
            key(.character("0")), key(.character("9")), key(.character("+")), key(.return)
        ])
    }

    @Test func xtermModifiers() {
        let input = "\u{1B}[1;2A\u{1B}[1;3A\u{1B}[1;5A\u{1B}[1;6C\u{1B}[1;9D"
            + "\u{1B}[3;5~\u{1B}[5;3~\u{1B}[1;2P\u{1B}[15;8~"
        expectDecodes(bytes(input), as: [
            key(.upArrow, .shift), key(.upArrow, .option), key(.upArrow, .control),
            key(.rightArrow, [.shift, .control]), key(.leftArrow, .command), key(.deleteForward, .control),
            key(.pageUp, .option), key(.function(1), .shift), key(.function(5), [.shift, .option, .control])
        ])
    }

    @Test func focusEvents() {
        expectDecodes(
            bytes("\u{1B}[I\u{1B}[Ox\u{1B}[O"), as: [.focusGained, .focusLost, key(.character("x")), .focusLost]
        )
    }

    @Test func unknownAndMalformedSequencesAreDropped() {
        // Unknown final, unknown number, stray paste end, and a sequence cut off by a new ESC.
        expectDecodes(bytes("\u{1B}[?1u\u{1B}[99~\u{1B}[201~\u{1B}[1;\u{1B}[Ax"), as: [
            key(.upArrow), key(.character("x"))
        ])
    }

    @Test func overlongControlSequenceIsBounded() {
        var parser = TerminalInputParser()
        let input = bytes("\u{1B}[") + Array(repeating: UInt8(ascii: "1"), count: 10_000)
        #expect(parser.feed(input).isEmpty)
        #expect(!parser.hasPendingBytes)
    }

    @Test func mixedStreamAcrossEveryBoundary() {
        let input = bytes("a\u{1B}[<64;120;45M한\u{1B}[5~\u{1B}OA🙂\u{1B}[Z\u{1B}[I") + [0x03]
        expectDecodes(input, as: [
            key(.character("a")),
            .mouse(MouseEvent(kind: .scroll, button: .wheelUp, location: TerminalPoint(x: 119, y: 44))),
            key(.character("한")), key(.pageUp), key(.upArrow), key(.character("🙂")), key(.backtab),
            .focusGained, key(.character("c"), .control)
        ])
    }
}
