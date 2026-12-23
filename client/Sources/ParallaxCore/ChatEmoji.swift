import Foundation

/// Finds the emoji in chat messages, for the emoji storm.
public enum ChatEmoji {
    /// The different emoji in `text`, in order, at most `limit`.
    public static func all(in text: String, limit: Int = 3) -> [String] {
        var found: [String] = []
        for character in text where isEmoji(character) {
            let emoji = String(character)
            if !found.contains(emoji) { found.append(emoji) }
            if found.count == limit { break }
        }
        return found
    }

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first, first.properties.isEmoji else { return false }
        // Digits, ©, ❤ and others are plain text unless a variation selector
        // (or keycap) says otherwise. A bare ❤ is always meant as an emoji.
        return first.properties.isEmojiPresentation || first == "\u{2764}" || scalars.contains("\u{FE0F}")
    }
}
