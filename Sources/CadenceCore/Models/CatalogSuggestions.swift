import Foundation

extension Catalog {

    /// Values a catalog editor suggests for each field: labels, artists and
    /// genres as the library spells them, and the decades and codecs it has.
    /// Distinct and A–Z. Labels fold like genres do — `ECM` and `ecm` are one
    /// entry, under whichever spelling the library uses most.
    ///
    /// Shared by the Mac's editor and the one for a library on a phone, so
    /// both offer the same values for the same library.
    public static func suggestions(albums: [Album], artists: [Artist],
                                   genres: [Genre]) -> [CatalogRule.Field: [String]] {
        var labelSpellings: [String: [String: Int]] = [:]
        var decades = Set<Int>()
        var codecs = Set<String>()
        for album in albums {
            if let year = album.year { decades.insert(year / 10 * 10) }
            for track in album.tracks {
                codecs.insert(track.format.codec.name)
                guard let label = track.label?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let key = Genre.key(for: label) else { continue }
                labelSpellings[key, default: [:]][label, default: 0] += 1
            }
        }
        let labels = labelSpellings.values.compactMap { spellings in
            spellings.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
        let byName: (String, String) -> Bool = {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        return [
            .label: labels.sorted(by: byName),
            .artist: artists.map(\.name).sorted(by: byName),
            .genre: genres.map(\.name),
            .decade: decades.sorted().map(String.init),
            .format: [CatalogRule.FormatChoice.lossless, CatalogRule.FormatChoice.lossy,
                      CatalogRule.FormatChoice.hiRes] + codecs.sorted(by: byName),
        ]
    }

    /// `New Catalog`, then `New Catalog 2`, skipping names already taken.
    public static func suggestedName(taken: some Sequence<String>) -> String {
        let base = "New Catalog"
        let taken = Set(taken)
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}
