import Foundation

/// The letters of a text that is being written. Each one dries by itself, a moment after it came,
/// whether or not others follow.
struct FreshInk: Equatable {
    /// How long a letter takes to dry, and how long the last letter of a piece waits at most.
    private static let drying = 0.22, spread = 0.25

    /// Letters that came together: they dry one after the other.
    private struct Piece: Equatable {
        let letters: Range<Int>
        let start: Date

        var step: Double { min(0.015, spread / Double(letters.count)) }
        var end: Date { start + step * Double(letters.count) + drying }
    }

    private var pieces: [Piece] = []
    private var count = 0

    /// The text has this many letters now.
    mutating func take(_ letters: Int, at date: Date) {
        pieces.removeAll { $0.end <= date }
        if letters > count { pieces.append(Piece(letters: count..<letters, start: date)) }
        count = letters
    }

    /// From 0 when the letter comes to 1 when it is dry.
    func dryness(of letter: Int, at date: Date) -> Double {
        guard letter < count else { return 0 }
        guard let piece = pieces.first(where: { $0.letters.contains(letter) }) else { return 1 }
        let since = date.timeIntervalSince(piece.start) - piece.step * Double(letter - piece.letters.lowerBound)
        return min(1, max(0, since / Self.drying))
    }

    /// When to draw the text again: at each frame until it is dry, then never.
    var frames: [Date] {
        guard let start = pieces.map(\.start).max(), let end = pieces.map(\.end).max() else { return [.distantPast] }
        return stride(from: start.timeIntervalSinceReferenceDate, to: end.timeIntervalSinceReferenceDate, by: 1 / 120)
            .map(Date.init(timeIntervalSinceReferenceDate:)) + [end]
    }
}
