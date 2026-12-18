import SwiftUI
import CadenceDesign
import CadenceCore

/// The words of the playing song, from the `.lrc` or `.txt` beside its file.
/// Timed lyrics follow playback: the line being sung is bright, the view
/// keeps it in the middle, and a click on a line jumps to it. Plain lyrics
/// just scroll.
struct NowPlayingLyrics: View {
    @Environment(PlaybackController.self) private var playback
    var track: Track
    var lyrics: Lyrics

    var body: some View {
        let current = lyrics.currentLine(at: playback.progress.elapsed)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        row(line, isCurrent: index == current)
                            .id(index)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tokens.Space.paneInset)
                .padding(.bottom, Tokens.Space.xl)
            }
            .scrollIndicators(.never)
            .onChange(of: current) { _, line in
                guard let line else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(line, anchor: .center)
                }
            }
            .onChange(of: track.id) { proxy.scrollTo(0, anchor: .top) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lyrics for \(track.title)")
    }

    @ViewBuilder
    private func row(_ line: Lyrics.Line, isCurrent: Bool) -> some View {
        if line.text.isEmpty {
            // A gap between verses, or an instrumental stretch.
            Color.clear.frame(height: 8).accessibilityHidden(true)
        } else if let start = line.start {
            Button { playback.seek(to: start) } label: {
                text(line.text, isCurrent: isCurrent)
            }
            .plainControl()
            .accessibilityHint("Plays from this line")
        } else {
            text(line.text, isCurrent: false)
        }
    }

    private func text(_ text: String, isCurrent: Bool) -> some View {
        Text(text)
            .font(Tokens.Typography.sans(13, isCurrent ? .semibold : .medium))
            .foregroundStyle(isCurrent ? Color(hex: 0xF1F1F5)
                             : lyrics.isSynced ? Tokens.Palette.textFaint
                             : Tokens.Palette.textSecondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.2), value: isCurrent)
    }
}
