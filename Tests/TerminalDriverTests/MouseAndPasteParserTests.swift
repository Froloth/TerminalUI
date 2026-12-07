import TerminalDriver
import TerminalUI
import Testing

private func mouse(
    _ kind: MouseEvent.Kind, _ button: MouseButton?, x: Int, y: Int, _ modifiers: EventModifiers = []
) -> TerminalEvent {
    .mouse(MouseEvent(kind: kind, button: button, location: TerminalPoint(x: x, y: y), modifiers: modifiers))
}

private func decodeByteByByte(_ input: [UInt8], maxPasteBytes: Int = TerminalInputParser.defaultMaxPasteBytes)
-> [TerminalEvent] {
    var parser = TerminalInputParser(maxPasteBytes: maxPasteBytes)
    return input.flatMap { parser.feed(CollectionOfOne($0)) } + parser.flush()
}

private func decodeWhole(_ input: [UInt8], maxPasteBytes: Int = TerminalInputParser.defaultMaxPasteBytes)
-> [TerminalEvent] {
    var parser = TerminalInputParser(maxPasteBytes: maxPasteBytes)
    return parser.feed(input) + parser.flush()
}

@Suite struct SGRMouseParserTests {
    @Test func pressReleaseDragAndMove() {
        let input = bytes(
            "\u{1B}[<0;11;6M\u{1B}[<0;11;6m\u{1B}[<1;1;1M\u{1B}[<2;3;2M\u{1B}[<32;12;6M\u{1B}[<35;13;7M\u{1B}[<2;3;2m"
        )
        let expected = [
            mouse(.down, .left, x: 10, y: 5), mouse(.up, .left, x: 10, y: 5), mouse(.down, .middle, x: 0, y: 0),
            mouse(.down, .right, x: 2, y: 1), mouse(.drag, .left, x: 11, y: 5), mouse(.move, nil, x: 12, y: 6),
            mouse(.up, .right, x: 2, y: 1)
        ]
        #expect(decodeWhole(input) == expected)
        #expect(decodeByteByByte(input) == expected)
    }

    @Test func wheelAndModifiers() {
        let input = bytes("\u{1B}[<64;3;4M\u{1B}[<65;3;4M\u{1B}[<20;5;5M\u{1B}[<8;1;1M\u{1B}[<36;2;2M\u{1B}[<80;9;9M")
        #expect(decodeByteByByte(input) == [
            mouse(.scroll, .wheelUp, x: 2, y: 3), mouse(.scroll, .wheelDown, x: 2, y: 3),
            mouse(.down, .left, x: 4, y: 4, [.shift, .control]), mouse(.down, .left, x: 0, y: 0, .option),
            mouse(.drag, .left, x: 1, y: 1, .shift), mouse(.scroll, .wheelUp, x: 8, y: 8, .control)
        ])
    }

    @Test func invalidReportsAreDropped() {
        // Zero coordinates, horizontal wheel, extra buttons, wheel release, missing fields, wrong final.
        let input = bytes(
            "\u{1B}[<0;0;5M\u{1B}[<66;1;1M\u{1B}[<128;1;1M\u{1B}[<64;1;1m\u{1B}[<0;1M\u{1B}[<0;1;1Ax"
        )
        #expect(decodeByteByByte(input) == [key(.character("x"))])
    }
}

@Suite struct BracketedPasteParserTests {
    @Test func pasteIsOneAtomicEvent() {
        let input = bytes("a\u{1B}[200~hello wörld 한\u{1B}[201~b")
        let expected = [key(.character("a")), .paste("hello wörld 한"), key(.character("b"))]
        #expect(decodeWhole(input) == expected)
        #expect(decodeByteByByte(input) == expected)
        for cut in 1..<input.count {
            var parser = TerminalInputParser()
            #expect(parser.feed(input[..<cut]) + parser.feed(input[cut...]) == expected, "cut at \(cut)")
        }
    }

    @Test func sequencesInsidePasteAreText() {
        let input = bytes("\u{1B}[200~x\u{1B}[Ay\u{1B}[201z\u{1B}[20\u{1B}[201~\u{1B}[B")
        let expected: [TerminalEvent] = [.paste("x[Ay[201z[20"), key(.downArrow)]
        #expect(decodeWhole(input) == expected)
        #expect(decodeByteByByte(input) == expected)
    }

    @Test func controlCharactersAreStrippedAndNewlinesKept() {
        let payload = "a\u{0}b\u{7}c\td\r\ne\rf\ng\u{7F}h\u{9B}i\u{1B}]52;c;x\u{7}j"
        let input = bytes("\u{1B}[200~\(payload)\u{1B}[201~")
        #expect(decodeByteByByte(input) == [.paste("abc\td\ne\nf\nghi]52;c;xj")])
    }

    @Test func invalidUTF8InPasteBecomesReplacementCharacter() {
        let input = bytes("\u{1B}[200~a") + [0xFF, 0xE3, 0x81] + bytes("\u{1B}[201~")
        #expect(decodeWhole(input) == [.paste("a\u{FFFD}\u{FFFD}")])
    }

    @Test func pasteInProgressIsNotFlushed() {
        var parser = TerminalInputParser()
        #expect(parser.feed(bytes("\u{1B}[200~one\u{1B}[20")).isEmpty)
        #expect(parser.isReceivingPaste)
        #expect(!parser.hasPendingBytes)
        #expect(parser.flush().isEmpty)
        #expect(parser.feed(bytes("1~")) == [.paste("one")])
        #expect(!parser.isReceivingPaste)
    }

    @Test func oversizedPasteIsBounded() {
        let small = bytes("\u{1B}[200~") + Array(repeating: UInt8(ascii: "x"), count: 100) + bytes("\u{1B}[201~q")
        let bounded: [TerminalEvent] = [.paste(String(repeating: "x", count: 16)), key(.character("q"))]
        #expect(decodeWhole(small, maxPasteBytes: 16) == bounded)

        let limit = TerminalInputParser.defaultMaxPasteBytes
        #expect(limit == 1 << 20)
        var parser = TerminalInputParser()
        var events = parser.feed(bytes("\u{1B}[200~"))
        let chunk = Array(repeating: UInt8(ascii: "y"), count: 64 * 1_024)
        for _ in 0..<20 {
            events += parser.feed(chunk)
        }
        events += parser.feed(bytes("\u{1B}[201~z"))
        #expect(events.count == 2)
        guard case .paste(let text) = events.first else {
            Issue.record("expected a paste, got \(String(describing: events.first))")
            return
        }
        #expect(text.utf8.count == limit)
        #expect(events.last == key(.character("z")))
    }
}
