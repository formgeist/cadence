import Testing
import Foundation
@testable import CadenceCore

@Suite("Album history documents")
struct AlbumHistoryTests {

    private let sample = """
        ---
        artist: Vera Lindqvist
        album: "Sound of the Slow Hours"
        year: 2019
        sources:
          - https://example.org/one
          - https://example.org/two
        ---

        ## Overview

        The **second** record, made in
        a *cold* winter.

        Another paragraph with a [link](https://example.org).

        ## Personnel

        - **Vera Lindqvist**: vocals
        - **Ola Berg**: drums,
          percussion
        ### Notes
        Closing words.
        """

    @Test("Front matter is read, and kept out of the body")
    func frontMatter() {
        let document = AlbumHistory.Document(parsing: sample)
        #expect(document.fields["artist"] == "Vera Lindqvist")
        #expect(document.fields["album"] == "Sound of the Slow Hours")
        #expect(document.fields["year"] == "2019")
        #expect(document.sources == ["https://example.org/one", "https://example.org/two"])
        #expect(document.blocks.first == .heading(level: 2, text: "Overview"))
    }

    @Test("Blocks come out as headings, joined paragraphs and lists")
    func blocks() {
        let document = AlbumHistory.Document(parsing: sample)
        #expect(document.blocks == [
            .heading(level: 2, text: "Overview"),
            .paragraph("The **second** record, made in a *cold* winter."),
            .paragraph("Another paragraph with a [link](https://example.org)."),
            .heading(level: 2, text: "Personnel"),
            .list(["**Vera Lindqvist**: vocals", "**Ola Berg**: drums, percussion"]),
            .heading(level: 3, text: "Notes"),
            .paragraph("Closing words."),
        ])
        #expect(document.overview == "The **second** record, made in a *cold* winter.")
        #expect(document.headings == ["Overview", "Personnel", "Notes"])
    }

    @Test("A file with no front matter is all body")
    func noFrontMatter() {
        let document = AlbumHistory.Document(parsing: "Just words.\r\n\r\n- one\n- two")
        #expect(document.fields.isEmpty)
        #expect(document.blocks == [.paragraph("Just words."), .list(["one", "two"])])
    }

    @Test("An unclosed front matter fence is body text, not swallowed")
    func unclosedFence() {
        let document = AlbumHistory.Document(parsing: "---\nartist: X\n\nWords.")
        #expect(document.fields.isEmpty)
        #expect(document.blocks.contains(.paragraph("Words.")))
    }

    @Test("Disc folders are recognised, album folders are not",
          arguments: [("CD1", true), ("CD 2", true), ("Disc 1", true), ("disk2", true),
                      ("Side A", true), ("CD", false), ("Discography", false),
                      ("Spirit of Eden", false), ("Disc 1000", false)])
    func discFolders(name: String, expected: Bool) {
        #expect(AlbumHistory.isDiscFolder(named: name) == expected)
    }
}
