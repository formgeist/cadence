import SwiftUI
import CadenceDesign
import CadenceCore

/// The words of the playing song, from the `.lrc` or `.txt` beside its file,
/// set large beside the artwork in the immersive view. Timed lyrics follow
/// playback: the line being sung is bright, the view keeps it in the middle,
/// and a click on a line jumps to it. Plain lyrics just scroll.
struct NowPlayingLyrics: View {
    @Environment(PlaybackController.self) private var playback
    var track: Track
    var lyrics: Lyrics

    var body: some View {
        let current = lyrics.currentLine(at: playback.progress.elapsed)
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                            row(line, isCurrent: index == current)
                                .id(index)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Room above the first line and below the last, so either
                    // can be scrolled to the middle like every line between.
                    .padding(.vertical, geometry.size.height * 0.4)
                }
                .scrollIndicators(.never)
                .onAppear { scroll(proxy, to: current, animated: false) }
                .onChange(of: current) { _, line in scroll(proxy, to: line, animated: true) }
                .onChange(of: track.id) { proxy.scrollTo(0, anchor: .top) }
            }
            // The lines fade out towards the edges rather than being cut off,
            // and sooner at the bottom, so the last one visible keeps clear
            // of the song's name beneath it.
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.18),
                        .init(color: .black, location: 0.7),
                        .init(color: .clear, location: 0.94),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lyrics for \(track.title)")
    }

    private func scroll(_ proxy: ScrollViewProxy, to line: Int?, animated: Bool) {
        guard let line else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(line, anchor: .center) }
        } else {
            proxy.scrollTo(line, anchor: .center)
        }
    }

    @ViewBuilder
    private func row(_ line: Lyrics.Line, isCurrent: Bool) -> some View {
        if line.text.isEmpty {
            // A gap between verses, or an instrumental stretch.
            Color.clear.frame(height: 12).accessibilityHidden(true)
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
            .font(Tokens.Typography.sans(24, .bold))
            .tracking(-0.4)
            .foregroundStyle(isCurrent ? Color(hex: 0xF5F5F9)
                             : lyrics.isSynced ? Color(hex: 0xF5F5F9).opacity(0.45)
                             : Color(hex: 0xB9B9C2))
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.2), value: isCurrent)
    }
}
