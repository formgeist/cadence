import SwiftUI
import CadenceDesign
import CadenceCore

/// The Albums tab as a record shelf: the library on a turning drum, spines
/// out, flipped through with the trackpad or the arrow keys. The drawing is
/// `RecordShelf`'s; this supplies the covers, the spines and the labels.
@available(macOS 15, *)
struct AlbumShelf: View {
    @Environment(AppModel.self) private var model
    @Environment(ArtworkLoader.self) private var loader
    @Environment(PlaybackController.self) private var playback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var albums: [Album]
    var sort: AppModel.LibrarySort

    @State private var target: Album.Key?
    /// How far the records fan open, pinched on the trackpad.
    @AppStorage("albumShelf.spread") private var spread = RecordShelfGeometry.defaultSpread

    var body: some View {
        RecordShelf(
            items: albums,
            target: $target,
            position: Bindable(model).libraryAlbumShelfPosition,
            spine: { album in
                RecordSpine(title: album.title,
                            subtitle: album.albumArtist,
                            footer: album.year.map(String.init),
                            color: loader.bloomColors(for: album.artworkID)?.0)
            },
            section: section,
            accessibilityLabel: { "\($0.title), \($0.albumArtist)" },
            open: { model.show(.album($0.key)) },
            play: { playback.play($0) },
            spread: $spread
        ) { album in
            ArtworkView(artworkID: album.artworkID,
                        caption: album.artworkID == nil ? "NO COVER ART" : nil,
                        displaySize: 320)
        }
        .background(Color(hex: 0x0E0E10))
        .overlay(alignment: .topTrailing) {
            CircleIconButton(systemImage: "die.face.5", label: "Pick a random album") {
                target = model.randomAlbum()?.key
            }
            .padding(Tokens.Space.l)
        }
    }

    /// The month a record came in when the shelf runs by date added, and the
    /// title's first letter when it runs A–Z.
    private func section(_ album: Album) -> String? {
        switch sort {
        case .recentlyAdded:
            guard album.dateAdded != .distantPast else { return nil }
            // The year only when it isn't this one.
            let thisYear = Calendar.current.isDate(album.dateAdded, equalTo: .now, toGranularity: .year)
            return (thisYear ? Self.month : Self.monthAndYear).string(from: album.dateAdded)
        case .alphabetical:
            // Á under A, as the iPhone files it.
            guard let first = album.title.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                                  locale: nil).first else { return nil }
            return first.isLetter ? String(first).uppercased() : "#"
        }
    }

    private static let month: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM"
        return formatter
    }()
    private static let monthAndYear: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM yy"
        return formatter
    }()
}

/// A round, dark button floating over the shelf.
private struct CircleIconButton: View {
    var systemImage: String
    var label: String
    var action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            CadenceIcon(systemImage, size: 17)
                .foregroundStyle(Tokens.Palette.textPrimary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(isHovering ? 0.16 : 0.09)))
                .contentShape(Circle())
        }
        .plainControl()
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
