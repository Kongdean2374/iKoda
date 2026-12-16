import Foundation
import ChaiMusicCore

extension PlaylistSummary {
    /// Localize server-generated count and type segments at presentation. Preserve
    /// the title, owner text, and saved server metadata.
    var localizedSubtitle: String? {
        Self.localizedMetadata(subtitle)
    }

    static func localizedMetadata(_ metadata: String?) -> String? {
        metadata.map { text in
            text.components(separatedBy: " • ").map { part in
                let trimmed = part.trimmingCharacters(in: .whitespaces)
                if trimmed.caseInsensitiveCompare("Auto playlist") == .orderedSame {
                    return String(localized: "Automatic Playlist")
                }
                guard let lastSpace = trimmed.lastIndex(where: \.isWhitespace) else { return part }
                let countText = trimmed[..<lastSpace].filter { $0 != "," && $0 != "\u{00a0}" && $0 != "\u{202f}" }
                guard let count = Int(countText), count >= 0 else { return part }
                switch trimmed[trimmed.index(after: lastSpace)...].lowercased() {
                case "track", "tracks", "song", "songs":
                    return String(localized: "\(count) songs")
                case "episode", "episodes":
                    return String(localized: "\(count) podcast episodes")
                default:
                    return part
                }
            }.joined(separator: " • ")
        }
    }
}
