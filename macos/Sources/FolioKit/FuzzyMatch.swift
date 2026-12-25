import Foundation

/// The letters typed, found in order in a text but not necessarily together: "grsw" finds "Greeter.swift",
/// "tc" finds "Toggle Comments". Used by the command palette (`Palette`).
///
/// Of all the places the letters could be found, the best one counts: letters that stand together, that
/// begin a word or a path component, and, in a path, letters in the file's name rather than its folders.
/// The match says where the letters were found, so a row can mark them.
public struct FuzzyMatch: Equatable {
    /// Higher is better. Only comparable between matches of the same query.
    public let score: Int
    /// Where each letter of the query was found, as UTF-16 offsets into the text, in order.
    public let offsets: [Int]

    // What a letter is worth beyond the letter itself.
    static let together = 6
    static let wordStart = 8
    static let pathStart = 10
    static let textStart = 12
    static let inName = 4
    /// Each letter skipped between two found ones costs this, up to `gapLimit` for one gap.
    static let gap = 1
    static let gapLimit = 4

    /// Finds `query` in `text`, case ignored, or nil when its letters are not all there in order. Spaces in
    /// the query are ignored. `path`: `text` is a path, whose last component is the file's name.
    public static func find(_ query: String, in text: String, path: Bool = false) -> FuzzyMatch? {
        let wanted = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !wanted.isEmpty else { return FuzzyMatch(score: 0, offsets: []) }
        // The text as characters, each with where it starts in UTF-16.
        var letters: [Character] = []
        var lowered: [Character] = []
        var starts: [Int] = []
        var at = 0
        for character in text {
            letters.append(character)
            lowered.append(character.lowercased().first ?? character)
            starts.append(at)
            at += character.utf16.count
        }
        let count = letters.count
        guard wanted.count <= count else { return nil }
        let nameStart = path ? (letters.lastIndex(of: "/").map { $0 + 1 } ?? 0) : 0

        // What finding a letter at each place is worth by where it is.
        let worth: [Int] = (0..<count).map { index in
            var bonus = 1
            if index == 0 {
                bonus += textStart
            } else {
                let before = letters[index - 1]
                let this = letters[index]
                if before == "/" {
                    bonus += pathStart
                } else if " -_.:()[]".contains(before) {
                    bonus += wordStart
                } else if before.isLowercase, this.isUppercase {
                    bonus += wordStart
                }
            }
            if path, index >= nameStart { bonus += inName }
            return bonus
        }

        // best[j][i]: the best score with the query's letter j found at i (and the ones before it before i).
        let none = Int.min / 2
        var best = [[Int]](repeating: [Int](repeating: none, count: count), count: wanted.count)
        var from = [[Int]](repeating: [Int](repeating: -1, count: count), count: wanted.count)
        for i in 0..<count where lowered[i] == wanted[0] { best[0][i] = worth[i] }
        if wanted.count > 1 {
            for j in 1..<wanted.count {
                for i in j..<count where lowered[i] == wanted[j] {
                    for k in (j - 1)..<i where best[j - 1][k] > none {
                        let skipped = i - k - 1
                        let step = skipped == 0 ? together : -min(skipped * gap, gapLimit)
                        let score = best[j - 1][k] + step + worth[i]
                        if score > best[j][i] {
                            best[j][i] = score
                            from[j][i] = k
                        }
                    }
                }
            }
        }
        let last = wanted.count - 1
        guard let end = (0..<count).filter({ best[last][$0] > none }).max(by: { best[last][$0] < best[last][$1] })
        else { return nil }
        var offsets: [Int] = []
        var index = end
        for j in stride(from: last, through: 0, by: -1) {
            offsets.append(starts[index])
            index = from[j][index]
        }
        return FuzzyMatch(score: best[last][end], offsets: offsets.reversed())
    }
}
