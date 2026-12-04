import Foundation

/// Normalised tokens for comparing two transcripts of the same speech.
/// Case, diacritics, width and punctuation are ignored; CJK text has no
/// spaces between words, so each CJK character is its own token.
enum Tokenizer {
    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var tokens: [String] = []
        var word = ""
        func flush() {
            if !word.isEmpty { tokens.append(word) }
            word = ""
        }
        for character in folded {
            if isCJK(character) {
                flush()
                tokens.append(String(character))
            } else if character.isLetter || character.isNumber {
                word.append(character)
            } else {
                flush()
            }
        }
        flush()
        return tokens
    }

    /// Han, kana, Hangul and Bopomofo: scripts written without word spaces
    /// (Hangul uses spaces, but per-character matching is still sound there).
    static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return switch scalar {
        case 0x3040...0x30FF,   // Hiragana, Katakana
             0x3100...0x312F,   // Bopomofo
             0x31F0...0x31FF,   // Katakana phonetic extensions
             0x3400...0x4DBF,   // CJK extension A
             0x4E00...0x9FFF,   // CJK unified ideographs
             0xAC00...0xD7AF,   // Hangul syllables
             0xF900...0xFAFF,   // CJK compatibility ideographs
             0xFF66...0xFF9F,   // Half-width katakana
             0x20000...0x323AF: // CJK extensions B–H
            true
        default:
            false
        }
    }
}
