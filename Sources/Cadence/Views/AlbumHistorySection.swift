import SwiftUI
import CadenceDesign
import CadenceCore

/// The story of a record, from the `history.md` in its folder. Folded, it
/// shows the overview and a "Read more"; unfolded, the whole document. Only
/// the Markdown the `album-history` skill writes is styled: headings,
/// paragraphs, lists, and inline bold, italics and links.
struct AlbumHistorySection: View {
    var history: AlbumHistory
    @Binding var isExpanded: Bool

    /// A line this long is about as wide as reading stays comfortable.
    private static let measure: CGFloat = 640

    var body: some View {
        let document = history.document
        let shown = isExpanded ? Self.body(of: document) : Self.fold(of: document)
        let hasMore = Self.body(of: document).count > shown.count

        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: 14) {
                SectionLabel("History", size: 10, color: Tokens.Palette.textMuted)
                Rectangle().fill(Tokens.Palette.separator).frame(height: 1)
            }

            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, block in
                    BlockView(block: block, isLede: index == 0)
                }
            }
            .frame(maxWidth: Self.measure, alignment: .leading)
            .textSelection(.enabled)
            .tint(Tokens.Palette.accent)

            HStack(spacing: 14) {
                if hasMore || isExpanded {
                    Button(isExpanded ? "Show Less" : "Read More") {
                        withAnimation(.easeInOut(duration: 0.25)) { isExpanded.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(Tokens.Typography.sans(12.5, .bold))
                    .foregroundStyle(Tokens.Palette.accent)
                    .accessibilityHint(isExpanded ? "Folds the history back to its overview"
                                                  : "Shows the whole history")
                }
                if isExpanded {
                    Text("From history.md · updated \(history.updatedAt.formatted(date: .long, time: .omitted))")
                        .font(Tokens.Typography.captionSmall)
                        .foregroundStyle(Tokens.Palette.textFaint)
                }
            }
        }
        .padding(.horizontal, Tokens.Space.albumInset)
        .padding(.bottom, 44)
    }

    /// The blocks worth drawing. An "Overview" heading first is dropped: the
    /// section is already labelled, and the overview reads as its lede.
    static func body(of document: AlbumHistory.Document) -> [AlbumHistory.Document.Block] {
        var blocks = document.blocks
        if case .heading(_, let text) = blocks.first, text.caseInsensitiveCompare("Overview") == .orderedSame {
            blocks.removeFirst()
        }
        return blocks
    }

    /// What shows folded: everything up to and including the first
    /// paragraph, so a file without an overview still opens on prose.
    static func fold(of document: AlbumHistory.Document) -> [AlbumHistory.Document.Block] {
        let blocks = body(of: document)
        guard let first = blocks.firstIndex(where: {
            if case .paragraph = $0 { return true }
            return false
        }) else { return Array(blocks.prefix(1)) }
        return Array(blocks[...first])
    }
}

// MARK: - Blocks

private struct BlockView: View {
    var block: AlbumHistory.Document.Block
    /// The first paragraph is set larger, as the section's opening.
    var isLede: Bool

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(Tokens.Typography.sans(level <= 2 ? 15 : 13.5, .bold))
                .foregroundStyle(Tokens.Palette.textPrimary)
                .padding(.top, level <= 2 ? 12 : 6)
                .accessibilityAddTraits(.isHeader)

        case .paragraph(let text):
            Text(Self.inline(text))
                .font(Tokens.Typography.sans(isLede ? 16 : 13.5, .medium))
                .foregroundStyle(isLede ? Tokens.Palette.textPrimary : Tokens.Palette.textSecondary)
                .lineSpacing(isLede ? 5 : 4)
                .fixedSize(horizontal: false, vertical: true)

        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("–")
                            .foregroundStyle(Tokens.Palette.textFaint)
                            .accessibilityHidden(true)
                        Text(Self.inline(item))
                            .foregroundStyle(Tokens.Palette.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Tokens.Typography.sans(13.5, .medium))
                }
            }
        }
    }

    /// Bold, italics and links styled; anything that fails to parse shows
    /// as the words it is.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
