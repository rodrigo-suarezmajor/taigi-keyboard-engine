import Foundation

/// The text being composed (shown as marked text), kept as the list of keystrokes so that
/// backspace undoes exactly one step (a letter, a tone mark or a hyphen).
struct Composer {
    enum Event: Equatable {
        case letter(Character)
        /// Tone applied to letters start..<end; the mark (if any) sits on letter `at`.
        /// `closes`: the tone key ended the syllable (a syllable break follows), unlike a toned
        /// vowel picked from a letter's press-and-hold popup.
        /// `key`: the tone letter typed (z f x v q), kept so the raw keystrokes can be offered as a word.
        case tone(Int, at: Int, start: Int, end: Int, closes: Bool, key: Character?)
        /// Hyphen typed: syllable break, shown as "-".
        case hyphen
    }

    private(set) var events: [Event] = []

    var isEmpty: Bool { events.isEmpty }

    var letters: [Character] {
        events.compactMap { if case .letter(let c) = $0 { return c } else { return nil } }
    }

    mutating func append(_ e: Event) { events.append(e) }
    mutating func removeLast() {
        guard let last = events.popLast() else { return }
        // a toned vowel from the press-and-hold popup was one keystroke: remove the letter too
        if case .tone(_, _, _, _, false, _) = last, case .letter = events.last { events.removeLast() }
    }
    mutating func clear() { events.removeAll() }

    /// Per-letter state after replaying all events.
    private func state() -> (letters: [Character], tone: [Int], mark: [Int], breakBefore: [Bool], hyphenBefore: [Bool]) {
        var letters: [Character] = []
        var tone: [Int] = []          // constraint per letter
        var mark: [Int] = []          // visible tone mark per letter (0 = none)
        var breakBefore: [Bool] = [false]
        var hyphenBefore: [Bool] = [false]
        for e in events {
            switch e {
            case .letter(let c):
                letters.append(c); tone.append(0); mark.append(0)
                breakBefore.append(false); hyphenBefore.append(false)
            case .hyphen:
                breakBefore[letters.count] = true
                hyphenBefore[letters.count] = true
            case .tone(let t, let at, let s, let e, let closes, _):
                for i in s..<min(e, letters.count) { tone[i] = 0; mark[i] = 0 }
                if at < letters.count {
                    tone[at] = (t == 1 || t == 4) ? 1 : t
                    mark[at] = Tone.mark[t] != nil ? t : 0
                }
                if closes {
                    if e == letters.count { breakBefore[e] = true }   // the syllable is finished
                    if s < breakBefore.count { breakBefore[s] = true }
                }
            }
        }
        return (letters, tone, mark, breakBefore, hyphenBefore)
    }

    var input: InputSeq {
        let st = state()
        var inp = InputSeq()
        inp.chars = st.letters.map { c in
            let v = c.lowercased().unicodeScalars.first!.value
            return (97...122).contains(v) ? UInt8(v) : 0
        }
        inp.tone = st.tone.map { UInt8($0) }
        inp.breakBefore = st.breakBefore
        inp.breakBefore[0] = false
        return inp
    }

    /// Text shown in the text field while composing: letters with tone marks, hyphens.
    var display: String { display(splitAt: []) }

    /// `display` with a space before each letter index in `splitAt` (where no hyphen is typed).
    func display(splitAt: Set<Int>) -> String {
        let st = state()
        var s = ""
        for (i, c) in st.letters.enumerated() {
            if st.hyphenBefore[i] { s += "-" } else if splitAt.contains(i) { s += " " }
            s.append(c)
            if let m = Tone.mark[st.mark[i]] { s.unicodeScalars.append(m) }
        }
        if st.hyphenBefore[st.letters.count] { s += "-" }
        return s.precomposedStringWithCanonicalMapping
    }

    /// The keys as typed, tone letters included ("box" even though it shows as "bô").
    var raw: String {
        var s = ""
        for e in events {
            switch e {
            case .letter(let c): s.append(c)
            case .hyphen: s += "-"
            case .tone(_, _, _, _, _, let key): if let key { s.append(key) }
            }
        }
        return s
    }

    /// Letters after the last hyphen / tone-closed syllable (where the next tone key can apply).
    var openRun: Range<Int> {
        let st = state()
        var s = st.letters.count
        while s > 0 && !st.breakBefore[s] { s -= 1 }
        return s..<st.letters.count
    }

    /// Drops the first `k` letters (after a candidate for them was chosen).
    mutating func dropLetters(_ k: Int) {
        var out: [Event] = []
        var count = 0
        for e in events {
            switch e {
            case .letter:
                if count >= k { out.append(e) }
                count += 1
            case .hyphen:
                if count > k { out.append(e) }
            case .tone(let t, let at, let s, let en, let closes, let key):
                if s >= k { out.append(.tone(t, at: at - k, start: s - k, end: en - k, closes: closes, key: key)) }
            }
        }
        events = out
    }
}
