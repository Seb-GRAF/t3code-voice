import Foundation

/// The word that opens the microphone, chosen by the user.
struct CallWord {
    let text: String
    private let letters: [Character]

    /// Nil without a letter: the user wants no word.
    init?(_ text: String) {
        self.text = text
        letters = Self.letters(of: text)
        if letters.isEmpty { return nil }
    }

    static func letters(of text: String) -> [Character] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
    }

    /// Where each call ends in the letters that the dictation wrote. One in seven may be wrong: it
    /// spells the same word in several ways.
    func ends(in written: [Character]) -> [Int] {
        var ends: [Int] = []
        var best: (errors: Int, end: Int)?
        // The errors in each first part of the word, if it ends at the current letter.
        var errors = Array(0...letters.count)
        for (index, letter) in written.enumerated() {
            var before = 0
            for row in 1...letters.count {
                let current = min(before + (letters[row - 1] == letter ? 0 : 1), errors[row] + 1, errors[row - 1] + 1)
                before = errors[row]
                errors[row] = current
            }
            let found = errors[letters.count]
            if found <= letters.count / 7 {
                if found < best?.errors ?? .max { best = (found, index + 1) }
            } else if let end = best?.end {
                ends.append(end)
                best = nil
                errors = Array(0...letters.count)
            }
        }
        if let best { ends.append(best.end) }
        return ends
    }
}
