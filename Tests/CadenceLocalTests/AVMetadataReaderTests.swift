import Testing
import Foundation
import CadenceCore
@testable import CadenceLocal

private func fixture(_ name: String) throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
}

private func cover() throws -> Data {
    try Data(contentsOf: fixture("cover.png"))
}

@Suite("AVFoundation tag reader")
struct AVMetadataReaderTests {

    let reader = AVMetadataReader()

    @Test("MP3: ID3 frames, numbers with counts, a full date and ReplayGain")
    func mp3() async throws {
        let (track, artwork) = try await reader.readTrackAndArtwork(at: fixture("tagged.mp3"))
        #expect(track.title == "Morning Static")
        #expect(track.artist == "Vera Lindqvist")
        #expect(track.albumArtist == "Lindqvist Ensemble")
        #expect(track.albumTitle == "Sound of the Slow Hours")
        #expect(track.genre == "Ambient")
        #expect(track.composer == "Vera Lindqvist")
        #expect(track.label == "Quiet Room Records")
        #expect(track.year == 1999)
        #expect(track.trackNumber == 3 && track.trackCount == 12)
        #expect(track.discNumber == 1 && track.discCount == 2)
        // ffmpeg writes the flag as `TXXX:TCMP`, which the Mac's reader
        // ignores, so this one must too.
        #expect(!track.isCompilation)
        #expect(track.replayGain?.trackGain == -6.5)
        #expect(track.replayGain?.albumGain == -7.25)
        #expect(track.format.codec == .mp3)
        #expect(track.format.sampleRate == 44_100)
        #expect(track.format.channelCount == 1)
        #expect(track.format.bitDepth == nil)
        #expect((120...136).contains(track.format.bitRate ?? 0))
        #expect(track.duration > 0.15 && track.duration < 0.3)
        #expect(artwork == (try cover()))
    }

    @Test("AAC in MP4: atoms, packed track and disc numbers, compilation flag")
    func aac() async throws {
        let (track, artwork) = try await reader.readTrackAndArtwork(at: fixture("tagged-aac.m4a"))
        #expect(track.title == "Morning Static")
        #expect(track.artist == "Vera Lindqvist")
        #expect(track.albumArtist == "Lindqvist Ensemble")
        #expect(track.albumTitle == "Sound of the Slow Hours")
        #expect(track.genre == "Ambient")
        #expect(track.composer == "Vera Lindqvist")
        #expect(track.year == 1999)
        #expect(track.trackNumber == 3 && track.trackCount == 12)
        #expect(track.discNumber == 1 && track.discCount == 2)
        #expect(track.isCompilation)
        #expect(track.replayGain == nil)
        #expect(track.format.codec == .aac)
        #expect(track.format.sampleRate == 48_000)
        #expect(track.format.bitRate != nil)
        #expect(artwork == (try cover()))
    }

    @Test("ALAC in MP4: lossless, its bit depth from the format flags")
    func alac() async throws {
        let track = try await reader.readTrack(at: fixture("tagged-alac.m4a"))
        #expect(track.title == "Morning Static")
        #expect(!track.isCompilation)
        #expect(track.format.codec == .alac)
        #expect(track.format.isLossless)
        #expect(track.format.sampleRate == 96_000)
        #expect(track.format.bitDepth == 24)
        #expect(track.format.bitRate == nil)
    }

    @Test("AIFF: an ID3 chunk and 24-bit PCM")
    func aiff() async throws {
        let (track, artwork) = try await reader.readTrackAndArtwork(at: fixture("tagged.aiff"))
        #expect(track.title == "Morning Static")
        #expect(track.albumArtist == "Lindqvist Ensemble")
        #expect(track.trackNumber == 3 && track.trackCount == 12)
        #expect(track.discNumber == nil)
        #expect(track.format.codec == .aiff)
        #expect(track.format.sampleRate == 48_000)
        #expect(track.format.bitDepth == 24)
        #expect(artwork == nil)
    }

    @Test("WAV without tags falls back to the file name and Unknown")
    func untagged() async throws {
        let url = try fixture("plain.wav")
        let (track, artwork) = try await reader.readTrackAndArtwork(at: url)
        #expect(track.title == "plain")
        #expect(track.artist == "Unknown Artist")
        #expect(track.albumArtist == "Unknown Artist")
        #expect(track.albumTitle == "Unknown Album")
        #expect(track.year == nil && track.trackNumber == nil)
        #expect(track.format.codec == .wav)
        #expect(track.format.bitDepth == 16)
        #expect(track.format.sampleRate == 44_100)
        #expect(abs(track.duration - 0.2) < 0.01)
        #expect(track.url == url)
        #expect(track.fingerprint?.contains("-") == true)
        #expect(artwork == nil)
    }

    @Test("Reading only the cover gives the same bytes")
    func artworkAlone() async throws {
        #expect(try await reader.readArtwork(at: fixture("tagged.mp3")) == (try cover()))
        #expect(try await reader.readArtwork(at: fixture("plain.wav")) == nil)
    }

    @Test("A file that is not audio is an error, not an empty track")
    func notAudio() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cadence-not-audio-\(UUID().uuidString).mp3")
        try Data("this is not an mp3".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        await #expect(throws: (any Error).self) { try await reader.readTrack(at: url) }
    }

    @Test("Track and disc numbers in the forms taggers write")
    func numbers() {
        #expect(Tags.pair("3")! == (3, nil))
        #expect(Tags.pair(" 03 / 12 ")! == (3, 12))
        #expect(Tags.pair("/12")! == (nil, 12))
        #expect(Tags.pair("0/0")! == (nil, nil))
        #expect(Tags.pair("side A") == nil)
        #expect(Tags.pair(atom: Data([0, 0, 0, 7, 0, 9, 0, 0]))! == (7, 9))
        #expect(Tags.pair(atom: Data([0, 0, 0, 0, 0, 0, 0, 0])) == nil)
        #expect(Tags.pair(atom: Data([0, 1])) == nil)
    }

    @Test("Years and decibels in the forms taggers write")
    func values() {
        #expect(Tags.year("1999-08-15") == 1999)
        #expect(Tags.year("15 August 1999") == 1999)
        #expect(Tags.year("someday") == nil)
        #expect(Tags.decibels("-6.50 dB") == -6.5)
        #expect(Tags.decibels("+1.2 DB") == 1.2)
        #expect(Tags.decibels("0.988") == 0.988)
        #expect(Tags.decibels("loud") == nil)
    }
}

#if os(macOS)
import CadenceAudio

/// The phone and the Mac must file the same song the same way, or an album
/// split on one and whole on the other. So the AVFoundation reader is checked
/// against SFB, the Mac's reader, on every fixture.
@Suite("AVFoundation and SFB read the same files alike")
struct ReadersAgreeTests {

    @Test("Same tags and format", arguments: [
        "tagged.mp3", "tagged-aac.m4a", "tagged-alac.m4a", "tagged.aiff", "plain.wav",
    ])
    func agree(_ name: String) async throws {
        let url = try fixture(name)
        let (phone, phoneCover) = try await AVMetadataReader().readTrackAndArtwork(at: url)
        let (mac, macCover) = try await SFBMetadataReader().readTrackAndArtwork(at: url)
        #expect(phone.title == mac.title)
        #expect(phone.artist == mac.artist)
        #expect(phone.albumArtist == mac.albumArtist)
        #expect(phone.albumTitle == mac.albumTitle)
        #expect(phone.genre == mac.genre)
        #expect(phone.composer == mac.composer)
        #expect(phone.year == mac.year)
        #expect(phone.trackNumber == mac.trackNumber)
        #expect(phone.trackCount == mac.trackCount)
        #expect(phone.discNumber == mac.discNumber)
        #expect(phone.discCount == mac.discCount)
        #expect(phone.isCompilation == mac.isCompilation)
        #expect(phone.format.codec == mac.format.codec)
        #expect(phone.format.sampleRate == mac.format.sampleRate)
        // SFB gives a lossy file the depth it decodes to, which says nothing
        // about the file; this reader leaves it out.
        if phone.format.isLossless {
            #expect(phone.format.bitDepth == mac.format.bitDepth)
        } else {
            #expect(phone.format.bitDepth == nil)
        }
        #expect(phone.format.channelCount == mac.format.channelCount)
        #expect(abs(phone.duration - mac.duration) < 0.05)
        #expect(phone.fingerprint == mac.fingerprint)
        #expect(phoneCover == macCover)
    }
}
#endif
