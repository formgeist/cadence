import SwiftUI
import CadenceDesign
import CadenceCore

struct NowPlayingPane: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var playback
    @Environment(\.isSilentPlayback) private var isSilentPlayback
    @State private var isHoveringArt = false
    /// The playing song's lyrics, nil for a song with none.
    @State private var lyrics: Lyrics?

    private struct LyricsLoad: Equatable {
        var track: Track.ID
        var revision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let track = playback.currentTrack {
                Group { content(for: track) }
                    .onChange(of: track.id) { lyrics = nil }
                    // Again for each song, and again when the library changes:
                    // a rescan may have found, changed or lost the file.
                    .task(id: LyricsLoad(track: track.id, revision: model.libraryGeneration)) {
                        let loaded = await model.lyrics(for: track)
                        if loaded != lyrics { lyrics = loaded }
                    }
            } else {
                idle
            }
        }
        .frame(width: Tokens.Layout.nowPlayingWidth)
        .background(Tokens.Palette.panel)
        .overlay(alignment: .leading) {
            Rectangle().fill(Tokens.Palette.border).frame(width: 1)
        }
    }

    // MARK: Playing

    @ViewBuilder
    private func content(for track: Track) -> some View {
        // Grouped and given priority over `upNext` below: on a short window
        // there isn't room for both at full size, and it's the artwork that
        // matters, not how many queued rows are visible without scrolling.
        VStack(alignment: .leading, spacing: 0) {
            Button { model.isImmersive = true } label: {
                ArtworkView(artworkID: track.artworkID,
                            caption: "ARTWORK",
                            stripe: 7,
                            displaySize: 360)
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 9)
                    .overlay(alignment: .topTrailing) {
                        FullScreenBadge()
                            .opacity(isHoveringArt ? 1 : 0)
                            .padding(8)
                    }
            }
            .plainControl()
            .animatedHover($isHoveringArt)
            .animation(.easeOut(duration: 0.12), value: isHoveringArt)
            .accessibilityLabel("Artwork for \(track.albumTitle)")
            .accessibilityHint("Opens full-screen artwork")
            // On a short window the cover shrinks to fit its height; centred,
            // not pinned left, when it is narrower than the pane.
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Tokens.Space.paneInset)
            .padding(.top, Tokens.Space.xl)

            HStack(alignment: .top, spacing: Tokens.Space.s) {
                VStack(alignment: .leading, spacing: 5) {
                    InlineLink(text: track.title, font: Tokens.Typography.paneTitle,
                               color: Color(hex: 0xF1F1F5), lineLimit: 2) {
                        model.show(.album(track.albumKey))
                    }
                    InlineLink(text: track.artist, font: Tokens.Typography.sans(12.5, .semibold),
                               color: Tokens.Palette.textSecondary) {
                        model.show(.artist(track.artist))
                    }
                    InlineLink(text: track.albumTitle, font: Tokens.Typography.caption,
                               color: Color(hex: 0x64646E)) {
                        model.show(.album(track.albumKey))
                    }
                }
                // Three separate stops for one fact; one is enough. `.combine` also
                // swallows the two links' own button semantics, so they come back as
                // named rotor actions rather than disappearing from VoiceOver.
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Now playing: \(track.title), \(track.artist), \(track.albumTitle)")
                .accessibilityAction(named: "Go to artist") { model.show(.artist(track.artist)) }
                .accessibilityAction(named: "Go to album") { model.show(.album(track.albumKey)) }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Always shown here, outline or solid: this is the one place
                // the playing track's heart is the subject, not row clutter.
                LikeButton(track: track, isRowHovered: true, glyphSize: 14)
                    .padding(.top, 1)
            }
            .padding(.horizontal, Tokens.Space.paneInset)
            .padding(.top, 18)

            VStack(spacing: 7) {
                ScrubBar(
                    fraction: playback.progress.fraction,
                    height: 3,
                    accessibilityValue: Self.spokenPosition(playback.progress)
                ) { fraction in
                    playback.seek(toFraction: fraction)
                }
                HStack {
                    Text(playback.progress.elapsedText)
                    Spacer()
                    Text(playback.progress.remainingText)
                }
                .font(Tokens.Typography.mono(10.5))
                .foregroundStyle(Color(hex: 0x5E5E68))
                // The scrubber already announces the position; these would repeat it.
                .accessibilityHidden(true)
                // Times jitter in width as digits change; a fixed-width font plus
                // a monospaced-digit hint keeps the row from twitching.
                .monospacedDigit()
            }
            .padding(.horizontal, Tokens.Space.paneInset)
            .padding(.top, 18)

            TransportControls(size: .compact)
                .padding(.top, 14)
                .frame(maxWidth: .infinity)

            // Same two badges as the album header — a track playing here is
            // always the same format the header would show for its album.
            HStack(spacing: Tokens.Space.s) {
                QualityBadge(text: track.format.codec.name, emphasis: .accent)
                QualityBadge(text: track.format.longDescription,
                             spokenText: Self.spokenFormat(track.format))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Tokens.Space.l)

            PlaybackOptions()
                .padding(.horizontal, Tokens.Space.paneInset)
                .padding(.top, Tokens.Space.l)

            if isSilentPlayback {
                // The transport moves but nothing is decoded. Saying so beats
                // letting it look like broken audio.
                Text("Silent preview — audio engine not built yet")
                    .font(Tokens.Typography.sans(10, .medium))
                    .foregroundStyle(Tokens.Palette.textFaint)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Tokens.Space.s)
            }

            // The song's own memory, if it has one — this is when it means
            // most. After the controls, so the transport never moves for it,
            // and before the queue. Nothing at all for a song without one.
            NowPlayingMemory(track: track)
                .padding(.horizontal, Tokens.Space.paneInset)
                .padding(.top, Tokens.Space.l)
        }
        .layoutPriority(1)

        if model.showsLyrics, let lyrics, let track = playback.currentTrack {
            lyricsSection(lyrics, for: track)
        } else {
            upNext
        }
    }

    /// "Up next" and, for a song with lyrics, "Lyrics": the two things the
    /// lower half of the pane can show.
    private var lowerTabs: some View {
        HStack(spacing: Tokens.Space.m) {
            tab("Up next", isSelected: !(model.showsLyrics && lyrics != nil)) {
                model.showsLyrics = false
            }
            if lyrics != nil {
                tab("Lyrics", isSelected: model.showsLyrics) { model.showsLyrics = true }
            }
        }
    }

    private func tab(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SectionLabel(title, color: isSelected ? Tokens.Palette.textSecondary
                                                  : Tokens.Palette.textFaint)
        }
        .plainControl()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func lyricsSection(_ lyrics: Lyrics, for track: Track) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                lowerTabs
                Spacer()
            }
            .padding(.horizontal, Tokens.Space.paneInset)
            .padding(.bottom, 10)

            NowPlayingLyrics(track: track, lyrics: lyrics)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 14)
        .padding(.top, Tokens.Space.xl)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(hex: 0x1C1C21)).frame(height: 1)
                .padding(.top, Tokens.Space.xl)
        }
    }

    private var upNext: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                lowerTabs
                Spacer()
                if !playback.upNext.isEmpty {
                    HStack(spacing: Tokens.Space.s) {
                        Text("\(playback.upNext.count)")
                            .font(Tokens.Typography.mono(10))
                            .foregroundStyle(Tokens.Palette.textFaint)
                        IconButton(systemImage: "trash", label: "Clear queue",
                                   glyphSize: 10.5, side: 18) {
                            playback.clearUpNext()
                        }
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.paneInset)
            .padding(.bottom, 10)

            if playback.upNext.isEmpty {
                Text("End of queue")
                    .font(Tokens.Typography.caption)
                    .foregroundStyle(Tokens.Palette.textFaint)
                    .padding(.top, 2)
                    .padding(.horizontal, Tokens.Space.paneInset)
            } else {
                QueueList()
                    // The List brings its own inset; the label above keeps the
                    // pane's.
                    .padding(.horizontal, Tokens.Space.paneInset - 5)
            }
            skippedSummary
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 14)
        .padding(.top, Tokens.Space.xl)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(hex: 0x1C1C21)).frame(height: 1)
                .padding(.top, Tokens.Space.xl)
        }
    }

    /// What the queue could not play. The banner that announced each skip is
    /// gone by the next action, and a record that quietly dropped four tracks
    /// is barely better than one that stopped on the first — so the count stays
    /// here, under the queue it happened to, until playback starts again.
    @ViewBuilder
    private var skippedSummary: some View {
        let skipped = playback.skipped

        if !skipped.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    CadenceIcon("exclamationmark.triangle.fill", size: 9)
                        .foregroundStyle(Tokens.Palette.accent)
                        .accessibilityHidden(true)
                    Text(skipped.count == 1
                         ? "1 track skipped"
                         : "\(skipped.count) tracks skipped")
                        .font(Tokens.Typography.sans(11, .semibold))
                        .foregroundStyle(Tokens.Palette.textSecondary)
                    Spacer(minLength: Tokens.Space.s)
                    Button("Clear") { playback.clearSkipped() }
                        .plainControl()
                        .font(Tokens.Typography.sans(10.5, .medium))
                        .foregroundStyle(Tokens.Palette.textMuted)
                }

                // Named, not just counted: "which one did it?" is the question
                // a bare number leaves the user to answer by ear.
                ForEach(skipped.prefix(3)) { skip in
                    Text("\(skip.track.title) — \(skip.reason.reasonPhrase)")
                        .font(Tokens.Typography.sans(10.5, .medium))
                        .foregroundStyle(Tokens.Palette.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if skipped.count > 3 {
                    Text("and \(skipped.count - 3) more")
                        .font(Tokens.Typography.sans(10.5, .medium))
                        .foregroundStyle(Tokens.Palette.textFaint)
                }
            }
            .padding(.horizontal, Tokens.Space.paneInset)
            .padding(.top, Tokens.Space.m)
        }
    }

    /// "1 minute 28 seconds of 5 minutes 38 seconds" — a clock face read aloud
    /// as "one twenty-eight" is ambiguous.
    static func spokenPosition(_ progress: PlaybackProgress) -> String {
        "\(spokenDuration(progress.elapsed)) of \(spokenDuration(progress.duration))"
    }

    static func spokenDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "zero seconds" }
        let total = Int(seconds.rounded())
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = total >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.unitsStyle = .spellOut
        return formatter.string(from: Double(total)) ?? "\(total) seconds"
    }

    /// "FLAC, 24 bit, 96 kilohertz" rather than "FLAC · 24-bit / 96 kHz", which
    /// a screen reader turns into punctuation soup.
    static func spokenFormat(_ format: AudioFormat) -> String {
        var parts = [format.codec.name]
        if let depth = format.bitDepth { parts.append("\(depth) bit") }
        if format.bitDepth == nil, let rate = format.nominalBitRate {
            parts.append("\(rate) kilobits per second")
        }
        parts.append("\(format.kilohertz) kilohertz")
        return parts.joined(separator: ", ")
    }

    // MARK: Nothing playing

    private var idle: some View {
        VStack(spacing: Tokens.Space.m) {
            Spacer()
            CadenceIcon("waveform", size: 28)
                .foregroundStyle(Tokens.Palette.textMuted)
            Text("Nothing playing")
                .font(Tokens.Typography.caption)
                .foregroundStyle(Tokens.Palette.textTertiary)
            Text("Pick a track to start the queue")
                .font(Tokens.Typography.sans(11, .medium))
                .foregroundStyle(Tokens.Palette.textFaint)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Transport

struct TransportControls: View {
    enum Size { case compact, immersive }

    @Environment(PlaybackController.self) private var playback
    var size: Size

    private var buttonSize: CGFloat { size == .compact ? 44 : 56 }
    private var glyphSize: CGFloat { size == .compact ? 14 : 18 }
    private var sideSize: CGFloat { size == .compact ? 15 : 17 }

    var body: some View {
        HStack(spacing: size == .compact ? 20 : 22) {
            ModeButton(
                systemImage: "shuffle",
                isOn: playback.shuffleMode.isOn,
                label: "Shuffle"
            ) { playback.toggleShuffle() }

            TransportButton(systemImage: "backward.fill", size: sideSize,
                            label: "Previous track") {
                playback.previous()
            }

            Button { playback.togglePlayPause() } label: {
                ZStack {
                    Circle().fill(Tokens.Palette.accent)
                    CadenceIcon(playback.isPlaying ? "pause.fill" : "play.fill", size: glyphSize)
                        .foregroundStyle(.white)
                        // The play triangle is optically left-heavy; nudging it
                        // right centres it in the circle.
                        .offset(x: playback.isPlaying ? 0 : 1.5)
                }
                .frame(width: buttonSize, height: buttonSize)
                .shadow(color: Tokens.Palette.accent.opacity(0.32),
                        radius: size == .compact ? 9 : 16,
                        y: size == .compact ? 6 : 12)
            }
            .plainControl()
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

            TransportButton(systemImage: "forward.fill", size: sideSize,
                            label: "Next track") {
                playback.next()
            }

            ModeButton(
                systemImage: playback.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: playback.repeatMode != .off,
                label: "Repeat"
            ) { playback.cycleRepeat() }
        }
    }
}

private struct TransportButton: View {
    var systemImage: String
    var size: CGFloat
    var label: String
    var action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            CadenceIcon(systemImage, size: size)
                .foregroundStyle(isHovering ? .white : Color(hex: 0x9B9BA5))
                .frame(width: 26)
        }
        .plainControl()
        .animatedHover($isHovering)
        .accessibilityLabel(label)
    }
}

private struct ModeButton: View {
    var systemImage: String
    var isOn: Bool
    var label: String
    var action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            CadenceIcon(systemImage, size: 13)
                .foregroundStyle(isOn
                                 ? Tokens.Palette.accent
                                 : (isHovering ? .white : Color(hex: 0x71717B)))
                .frame(width: 26)
        }
        .plainControl()
        .animatedHover($isHovering)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Hover-only affordance on the artwork; the artwork button itself does the work.
private struct FullScreenBadge: View {
    var body: some View {
        CadenceIcon("arrow.up.left.and.arrow.down.right", size: 11)
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(.black.opacity(0.55), in: Circle())
            .accessibilityHidden(true)
    }
}
