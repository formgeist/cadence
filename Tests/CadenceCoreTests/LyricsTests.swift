import Testing
import Foundation
@testable import CadenceCore

@Suite("Lyrics")
struct LyricsTests {

    @Test("Reads timed lines, with one, two or three digits after the dot")
    func stamps() {
        let lyrics = Lyrics(text: """
            [00:01.5]half
            [00:02.50]hundredths
            [01:03.500]millis
            [02:00]whole
            """, synced: true)
        #expect(lyrics.isSynced)
        #expect(lyrics.lines.map(\.start) == [1.5, 2.5, 63.5, 120])
        #expect(lyrics.lines.map(\.text) == ["half", "hundredths", "millis", "whole"])
    }

    @Test("Several stamps before one line repeat it, in time order")
    func repeatedStamps() {
        let lyrics = Lyrics(text: """
            [00:30.00]second
            [00:10.00][01:00.00]chorus
            """, synced: true)
        #expect(lyrics.lines.map(\.start) == [10, 30, 60])
        #expect(lyrics.lines.map(\.text) == ["chorus", "second", "chorus"])
    }

    @Test("Metadata tags are ignored and a positive offset brings lines sooner")
    func offset() {
        let lyrics = Lyrics(text: """
            [ti:Song]
            [ar:Someone]
            [offset:+500]
            [00:10.00]one
            [00:00.20]two
            """, synced: true)
        #expect(lyrics.lines.map(\.start) == [0, 9.5])
        #expect(lyrics.lines.map(\.text) == ["two", "one"])
    }

    @Test("Enhanced LRC word stamps are dropped, empty lines are kept")
    func enhanced() {
        let lyrics = Lyrics(text: "\u{FEFF}[00:05.00]<00:05.00>Hello <00:05.60>world\r\n[00:09.00]\r\n", synced: true)
        #expect(lyrics.lines == [.init(start: 5, text: "Hello world"), .init(start: 9, text: "")])
    }

    @Test("Untimed lines in a synced file are dropped; a file with no stamps reads as plain")
    func untimed() {
        let mixed = Lyrics(text: "Written by Someone\n[00:01.00]line", synced: true)
        #expect(mixed.lines == [.init(start: 1, text: "line")])

        let plain = Lyrics(text: "one\ntwo", synced: true)
        #expect(!plain.isSynced)
        #expect(plain.lines.map(\.text) == ["one", "two"])
    }

    @Test("Plain lyrics keep stanza breaks and lose blank edges")
    func plain() {
        let lyrics = Lyrics(text: "\n\nfirst  \nsecond\n\nthird\n\n", synced: false)
        #expect(!lyrics.isSynced)
        #expect(lyrics.lines.map(\.text) == ["first", "second", "", "third"])
    }

    @Test("Tags that only look like stamps are not read as times")
    func lookalikes() {
        #expect(Lyrics(text: "[1:2]x\n[00:75.00]y\n[ab:cd]z", synced: true).lines.map(\.text) == ["[1:2]x", "[00:75.00]y", "[ab:cd]z"])
    }

    @Test("The current line is the last one that has started")
    func currentLine() {
        let lyrics = Lyrics(lines: [.init(start: 5, text: "a"), .init(start: 10, text: "b"), .init(start: 10, text: "c")])
        #expect(lyrics.currentLine(at: 0) == nil)
        #expect(lyrics.currentLine(at: 5) == 0)
        #expect(lyrics.currentLine(at: 9.99) == 0)
        #expect(lyrics.currentLine(at: 10) == 2)
        #expect(lyrics.currentLine(at: 999) == 2)
        #expect(Lyrics(lines: [.init(text: "a")]).currentLine(at: 5) == nil)
    }
}
