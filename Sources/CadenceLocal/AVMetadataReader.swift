import Foundation
import AVFoundation
import CadenceCore

/// Reads tags, format and cover with AVFoundation, for the formats the iOS
/// app can play: MP3, AAC and ALAC in MP4, WAV and AIFF.
///
/// On the Mac, SFBAudioEngine reads these; iOS ships without it, and FLAC has
/// its own reader on both. Kept to the tags a library shows: title, artists,
/// album, numbers, year, genre, composer, label, compilation, ReplayGain and
/// the cover. Credits beyond the composer are not read, as SFB reads none
/// from ID3 or MP4 either.
///
/// Forgiving in the same ways as the other readers: missing tags fall back
/// to the file name and "Unknown …", `3/12` is a track number and a count,
/// and a date is reduced to a plausible year.
public struct AVMetadataReader: MetadataReader {

    public enum ReadError: Error, Equatable {
        /// AVFoundation opened the file but found no audio in it.
        case noAudio
    }

    /// Extensions this reader is for, lowercased.
    public static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "aac", "alac", "wav", "wave", "aif", "aiff", "aifc",
    ]

    public init() {}

    public func readTrack(at url: URL) async throws -> Track {
        try await read(url, wantsArtwork: false).track
    }

    public func readArtwork(at url: URL) async throws -> Data? {
        try await Tags.load(from: AVURLAsset(url: url).load(.metadata)).artwork
    }

    public func readTrackAndArtwork(at url: URL) async throws -> (track: Track, artwork: Data?) {
        try await read(url, wantsArtwork: true)
    }

    // MARK: - Reading

    private func read(_ url: URL, wantsArtwork: Bool) async throws -> (track: Track, artwork: Data?) {
        let asset = AVURLAsset(url: url)
        let (items, duration, tracks) = try await asset.load(.metadata, .duration, .tracks)
        let tags = try await Tags.load(from: items)
        guard let audio = tracks.first(where: { $0.mediaType == .audio }) else {
            throw ReadError.noAudio
        }
        let (descriptions, dataRate) = try await audio.load(.formatDescriptions, .estimatedDataRate)

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes?[.modificationDate] as? Date) ?? Date()

        let artist = tags.artist ?? "Unknown Artist"
        let track = Track(
            url: url,
            title: tags.title ?? url.deletingPathExtension().lastPathComponent,
            artist: artist,
            albumArtist: tags.albumArtist ?? (tags.isCompilation ? "Various Artists" : artist),
            albumTitle: tags.album ?? "Unknown Album",
            composer: tags.composer,
            genre: tags.genre,
            year: tags.year,
            label: tags.label,
            trackNumber: tags.track.number,
            trackCount: tags.track.count,
            discNumber: tags.disc.number,
            discCount: tags.disc.count,
            duration: duration.seconds.isFinite ? duration.seconds : 0,
            format: Self.format(descriptions.first, dataRate: dataRate, url: url),
            artworkID: nil,
            replayGain: tags.replayGain,
            isCompilation: tags.isCompilation,
            dateAdded: Date(),
            // The same form as the other readers, so a rescan compares alike.
            fingerprint: "\(size)-\(Int(modified.timeIntervalSince1970))")
        return (track, wantsArtwork ? tags.artwork : nil)
    }

    // MARK: - Format

    static func format(_ description: CMFormatDescription?, dataRate: Float, url: URL) -> AudioFormat {
        let codec = Self.codec(description.map(CMFormatDescriptionGetMediaSubType), url: url)
        let basic = description.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let bitDepth: Int? = switch codec {
        case .wav, .aiff: basic.flatMap { $0.mBitsPerChannel > 0 ? Int($0.mBitsPerChannel) : nil }
        case .alac: basic.flatMap { alacBitDepth(flags: $0.mFormatFlags) }
        default: nil
        }
        return AudioFormat(
            codec: codec,
            sampleRate: basic.map { $0.mSampleRate > 0 ? $0.mSampleRate : 44_100 } ?? 44_100,
            bitDepth: bitDepth,
            channelCount: basic.map { $0.mChannelsPerFrame > 0 ? Int($0.mChannelsPerFrame) : 2 } ?? 2,
            // Reported in bits per second; the library keeps kbps. PCM has
            // none, and its rate follows from the rest.
            bitRate: codec.isLossless || dataRate <= 0 ? nil : Int((dataRate / 1000).rounded()))
    }

    static func codec(_ subtype: FourCharCode?, url: URL) -> AudioFormat.Codec {
        switch subtype {
        case kAudioFormatMPEGLayer3: return .mp3
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD:
            return .aac
        case kAudioFormatAppleLossless: return .alac
        case kAudioFormatFLAC: return .flac
        case kAudioFormatOpus: return .opus
        case kAudioFormatLinearPCM:
            switch url.pathExtension.lowercased() {
            case "aif", "aiff", "aifc": return .aiff
            default: return .wav
            }
        default:
            switch url.pathExtension.lowercased() {
            case "mp3": return .mp3
            case "aac", "m4b": return .aac
            case "m4a", "alac": return .alac
            case "aif", "aiff", "aifc": return .aiff
            case "wav", "wave": return .wav
            default: return .other(url.pathExtension.uppercased())
            }
        }
    }

    /// ALAC carries the source's bit depth in its format flags, not in
    /// `mBitsPerChannel`, which is zero for any compressed format.
    static func alacBitDepth(flags: AudioFormatFlags) -> Int? {
        switch flags {
        case kAppleLosslessFormatFlag_16BitSourceData: 16
        case kAppleLosslessFormatFlag_20BitSourceData: 20
        case kAppleLosslessFormatFlag_24BitSourceData: 24
        case kAppleLosslessFormatFlag_32BitSourceData: 32
        default: nil
        }
    }
}

// MARK: - Tags

/// The tags a library uses, gathered from ID3 frames or MP4 atoms. Each
/// field names the places it is read from, first found wins.
struct Tags: Sendable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var composer: String?
    var genre: String?
    var year: Int?
    var label: String?
    var track: (number: Int?, count: Int?) = (nil, nil)
    var disc: (number: Int?, count: Int?) = (nil, nil)
    var isCompilation = false
    var replayGain: ReplayGain?
    var artwork: Data?

    /// One item's value, reduced to what is needed to read it.
    struct Value: Sendable {
        var string: String?
        var number: Int?
        var data: Data?
    }

    static func load(from items: [AVMetadataItem]) async throws -> Tags {
        var values: [String: Value] = [:]
        var artwork: Data?
        for item in items {
            guard let key = try await Self.key(of: item) else { continue }
            if item.commonKey == .commonKeyArtwork {
                if artwork == nil { artwork = try await item.load(.dataValue) }
                continue
            }
            guard values[key] == nil else { continue }
            let (string, number, data) = try await item.load(.stringValue, .numberValue, .dataValue)
            values[key] = Value(string: string, number: number?.intValue, data: data)
        }
        var tags = Tags(values)
        tags.artwork = artwork
        return tags
    }

    /// The identifier, with the description added for an ID3 `TXXX` frame
    /// (`TXXX:REPLAYGAIN_TRACK_GAIN`), and with the name alone, upper-cased,
    /// for an MP4 freeform atom (`----:REPLAYGAIN_TRACK_GAIN`), whose
    /// identifier spells its domain in more than one way.
    private static func key(of item: AVMetadataItem) async throws -> String? {
        guard let identifier = item.identifier?.rawValue else { return nil }
        if identifier == "id3/TXXX" {
            let extra = try await item.load(.extraAttributes)
            guard let info = extra?[AVMetadataExtraAttributeKey(rawValue: "info")] as? String else {
                return nil
            }
            return "TXXX:" + info.uppercased()
        }
        if identifier.hasPrefix("itlk/") || identifier.hasPrefix("itsk/----") {
            let name = identifier.split(separator: ".").last.map(String.init) ?? identifier
            return "----:" + (name.removingPercentEncoding ?? name).uppercased()
        }
        return identifier
    }

    init(_ values: [String: Value]) {
        func text(_ keys: String...) -> String? {
            for key in keys {
                if let value = values[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty { return value }
            }
            return nil
        }
        title = text("id3/TIT2", "itsk/%A9nam")
        artist = text("id3/TPE1", "itsk/%A9ART")
        albumArtist = text("id3/TPE2", "itsk/aART")
        album = text("id3/TALB", "itsk/%A9alb")
        composer = text("id3/TCOM", "itsk/%A9wrt")
        genre = text("id3/TCON", "itsk/%A9gen")
        year = Self.year(text("id3/TDRC", "id3/TYER", "id3/TDOR", "itsk/%A9day"))
        label = text("id3/TPUB", "----:LABEL", "----:PUBLISHER")
        track = Self.pair(text("id3/TRCK")) ?? Self.pair(atom: values["itsk/trkn"]?.data) ?? (nil, nil)
        disc = Self.pair(text("id3/TPOS")) ?? Self.pair(atom: values["itsk/disk"]?.data) ?? (nil, nil)
        // Only iTunes' own `TCMP` frame and `cpil` atom, as SFB reads on the
        // Mac: a `TXXX` spelling read here alone would file the album under
        // "Various Artists" on the phone and the artist on the Mac.
        let compilation = values["itsk/cpil"]?.number ?? text("id3/TCMP").flatMap { Int($0) }
        isCompilation = (compilation ?? 0) != 0
        let gain = ReplayGain(
            trackGain: Self.decibels(text("TXXX:REPLAYGAIN_TRACK_GAIN", "----:REPLAYGAIN_TRACK_GAIN")),
            trackPeak: Self.decibels(text("TXXX:REPLAYGAIN_TRACK_PEAK", "----:REPLAYGAIN_TRACK_PEAK")),
            albumGain: Self.decibels(text("TXXX:REPLAYGAIN_ALBUM_GAIN", "----:REPLAYGAIN_ALBUM_GAIN")),
            albumPeak: Self.decibels(text("TXXX:REPLAYGAIN_ALBUM_PEAK", "----:REPLAYGAIN_ALBUM_PEAK")))
        replayGain = gain.trackGain == nil && gain.albumGain == nil ? nil : gain
    }

    /// `3`, `3/12`, ` 03 / 12 `.
    static func pair(_ text: String?) -> (number: Int?, count: Int?)? {
        guard let text else { return nil }
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            .map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let number = parts.first ?? nil
        let count = parts.count > 1 ? parts[1] : nil
        guard number != nil || count != nil else { return nil }
        return (number.flatMap { $0 > 0 ? $0 : nil }, count.flatMap { $0 > 0 ? $0 : nil })
    }

    /// MP4's `trkn` and `disk`: two reserved bytes, then the number and the
    /// count as 16-bit big-endian integers.
    static func pair(atom data: Data?) -> (number: Int?, count: Int?)? {
        guard let data, data.count >= 6 else { return nil }
        let bytes = [UInt8](data)
        let number = Int(bytes[2]) << 8 | Int(bytes[3])
        let count = Int(bytes[4]) << 8 | Int(bytes[5])
        guard number > 0 || count > 0 else { return nil }
        return (number > 0 ? number : nil, count > 0 ? count : nil)
    }

    /// `1999`, `1999-08-15`, `15 August 1999`.
    static func year(_ text: String?) -> Int? {
        guard let text else { return nil }
        let digits = text.prefix { $0.isNumber }
        if digits.count == 4, let year = PlausibleYear.validated(Int(digits)) { return year }
        guard let match = text.firstMatch(of: /\d{4}/) else { return nil }
        return PlausibleYear.validated(Int(match.output))
    }

    /// `-6.50 dB`, `-6.5`, `0.988`.
    static func decibels(_ text: String?) -> Double? {
        guard let text else { return nil }
        let number = text.lowercased().replacingOccurrences(of: "db", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(number)
    }
}
