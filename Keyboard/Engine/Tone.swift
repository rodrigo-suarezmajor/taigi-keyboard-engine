import Foundation

/// Tâi-lô tone marks and the rule for which letter of a syllable carries the mark.
enum Tone {
    /// Combining mark per tone number (1 and 4 are unmarked).
    static let mark: [Int: Unicode.Scalar] = [
        2: "\u{0301}", 3: "\u{0300}", 5: "\u{0302}", 6: "\u{030C}",
        7: "\u{0304}", 8: "\u{030D}", 9: "\u{030B}",
    ]
    static let toneOfMark: [Unicode.Scalar: Int] = {
        var d: [Unicode.Scalar: Int] = [:]
        for (t, m) in mark { d[m] = t }
        return d
    }()

    /// Index (into `letters`) of the letter that carries the tone mark, following the
    /// Tâi-lô rule: a > oo > e > o > (iu → u, ui → i) > i > u > ng (on n) > m.
    static func markIndex(_ letters: [Character]) -> Int? {
        let low = letters.map { Character($0.lowercased()) }
        func idx(_ s: String) -> Int? {
            let p = Array(s)
            guard low.count >= p.count else { return nil }
            for i in 0...(low.count - p.count) where Array(low[i..<(i + p.count)]) == p { return i }
            return nil
        }
        if let i = idx("a") { return i }
        if let i = idx("oo") { return i }
        if let i = idx("e") { return i }
        if let i = idx("o") { return i }
        if let i = idx("iu") { return i + 1 }
        if let i = idx("ui") { return i + 1 }
        if let i = idx("i") { return i }
        if let i = idx("u") { return i }
        if let i = idx("ng") { return i }
        if let i = idx("m") { return i }
        if let i = idx("n") { return i }
        return nil
    }

    /// "tsiah" + 8 -> "tsia̍h"; tone 1/4 removes any mark.
    static func apply(_ tone: Int, to syllable: String) -> String {
        let base = strip(syllable)
        let letters = Array(base)
        guard let m = mark[tone], let i = markIndex(letters) else { return base }
        var out = ""
        for (k, c) in letters.enumerated() {
            out.append(c)
            if k == i { out.unicodeScalars.append(m) }
        }
        return out.precomposedStringWithCanonicalMapping
    }

    /// Removes every combining mark.
    static func strip(_ s: String) -> String {
        String(String.UnicodeScalarView(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            !(0x0300...0x036F).contains($0.value)
        }))
    }

    /// Tone letters (like Vietnamese Telex): letters Tâi-lô never uses; typed after a syllable they
    /// set its tone. Tones 6 and 9 are left out (6 is merged with 7 in most of Taiwan, 9 is rare).
    /// All on the left hand: q (top row), d f (home row), z x (bottom row).
    static let toneOfLetter: [Character: Int] = ["z": 2, "f": 3, "x": 5, "d": 7, "q": 8]
    /// Small mark shown in the corner of each tone-letter key.
    static let letterHint: [Int: String] = [2: "´", 3: "`", 5: "ˆ", 7: "¯", 8: "ˈ"]
}
