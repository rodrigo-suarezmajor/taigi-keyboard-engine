import Foundation

/// Composer + lexicon: what the keyboard controller talks to.
final class InputEngine {
    let lexicon: Lexicon?
    private(set) var composer = Composer()
    private(set) var candidates: [Candidate] = []

    init(lexicon: Lexicon?) { self.lexicon = lexicon }

    /// The bundled lexicon: lexicon-public.tsv (open data: 台華線頂對照典 + iTaigi) or, where a build bundles
    /// it, a larger lexicon.tsv that is not redistributed. Each build bundles just one.
    static func bundled() -> InputEngine {
        let b = Bundle(for: InputEngine.self)
        for (lex, syl, bi) in [("lexicon", "syllables", "bigrams"), ("lexicon-public", "syllables-public", "bigrams-public")] {
            if let lx = b.url(forResource: lex, withExtension: "tsv"),
               let sy = b.url(forResource: syl, withExtension: "txt"),
               let lexicon = try? Lexicon(lexiconURL: lx, syllablesURL: sy) {
                let e = InputEngine(lexicon: lexicon)
                e.bigrams = b.url(forResource: bi, withExtension: "tsv").flatMap { Bigrams(url: $0) }
                // the neural model that goes with this lexicon, when the build bundles one
                lexicon.neural = b.url(forResource: lex == "lexicon" ? "neural" : "neural-public", withExtension: "bin").flatMap { NeuralLM(url: $0) }
                return e
            }
        }
        return InputEngine(lexicon: nil)
    }

    /// True when the larger lexicon (not redistributed) is bundled.
    static var hasPersonalLexicon: Bool {
        Bundle(for: InputEngine.self).url(forResource: "lexicon", withExtension: "tsv") != nil
    }

    var isComposing: Bool { !composer.isEmpty }
    /// The typed Tâi-lô as it is inserted by Return (tone marks, hyphens).
    var display: String { composer.display }
    /// What the text field shows while composing: like iOS Pinyin ("ga l", "bo x") the letters are
    /// split into the syllables of the first candidate.
    var markedDisplay: String {
        guard let top = candidates.first, !top.isWord, top.end == composer.letters.count else { return display }
        return composer.display(splitAt: Set(top.bounds.dropFirst().dropLast()))
    }

    /// Whether this device has a font for every character (the keyboard checks rare Hanji such as 𣍐
    /// with Core Text); candidates it cannot draw are left out instead of showing "?" boxes.
    var renderable: ((String) -> Bool)?

    /// Checks typed letters against other languages (the keyboard uses UITextChecker): is `raw` a word?
    var wordLookup: ((String) -> Bool)?

    private func refresh() {
        let prev = bigrams?.previousWord(context) ?? []
        lastPrevious = prev
        lastBefore = bigrams?.wordBefore(context, previous: prev) ?? []
        if composer.isEmpty { spellingCache = [:]; swapCache = [:]; lastSwap = nil; lastRead = nil }
        let typed = composer.input
        memo = [:]; judged = [:]
        var work = typed
        applyKeptSwaps(&work, typed: typed)
        let poj = readPOJ(&work, typed: typed, previous: prev)
        var c = poj.list
        if !learned.isEmpty || context.count >= 2, !c.isEmpty {
            // words picked before move up (within the whole-input group and within the rest), and so do
            // words of two or more characters that the text before the cursor already uses: a name or
            // the topic comes up again (iOS Pinyin does the same within a text)
            let n = composer.letters.count
            let text = context
            func adj(_ x: Candidate) -> Int {
                var a = x.cost - InputEngine.learnBonus * min(learned[x.hanji] ?? 0, 4)
                if x.hanji.count >= 2, x.parts.count <= 1, text.contains(x.hanji) { a -= InputEngine.recentBonus }
                return a
            }
            let whole = c.filter { $0.end == n }.enumerated().sorted { (adj($0.element), $0.offset) < (adj($1.element), $1.offset) }.map(\.element)
            c = whole + c.filter { $0.end != n }
        }
        if let draws = renderable { c = c.filter { draws($0.hanji) } }   // no "?" boxes
        addSwapFix(&c, work: work, typed: typed, previous: prev)
        addOFix(&c, work: work, previous: prev)
        otherSpelling = nil
        if let o = poj.other, !c.contains(where: { $0.hanji == o.hanji && $0.end == o.end }), renderable?(o.hanji) ?? true {
            c.insert(o, at: min(1, c.count))
            otherSpelling = o.hanji
        }
        addUnread(&c, work: work, previous: prev)
        addWords(&c)
        addExtension(&c)
        addEmoji(&c)
        candidates = c
    }

    /// Letters that are not Tâi-lô (w, x …, or anything that reads as nothing) are no dead end, as on
    /// iOS Pinyin (uwo, qwieqwoue still get candidates): when nothing reads from the first letter, up
    /// to three letters are passed over and kept as typed in front of the candidates for the rest
    /// (wgua → w我); and whenever no candidate covers all the letters, the letters themselves are
    /// offered as typed.
    private func addUnread(_ c: inout [Candidate], work: InputSeq, previous: [UInt8]) {
        let n = work.count
        guard n > 0 else { return }
        let raw = composer.raw
        if c.isEmpty, n > 1 {
            for s in 1...min(3, n - 1) {
                let rest = InputSeq(chars: Array(work.chars[s...]), tone: Array(work.tone[s...]),
                                    breakBefore: [false] + Array(work.breakBefore[(s + 1)...]))
                let found = lexicon?.candidates(for: rest, bigrams: bigrams, previous: [], user: userPairs) ?? []
                guard !found.isEmpty else { continue }
                let head = String(raw.prefix(s))
                c = found.prefix(60).map { x in
                    var y = x
                    y.hanji = head + x.hanji
                    y.end = x.end + s
                    y.bounds = [0] + x.bounds.map { $0 + s }
                    y.parts = []
                    return y
                }
                if let draws = renderable { c = c.filter { draws($0.hanji) } }
                break
            }
        }
        if !raw.isEmpty, raw.allSatisfy({ $0.isLetter }), !c.contains(where: { $0.end == n }) {
            let word = Candidate(hanji: raw, tailo: "", end: n, cost: 0, bounds: [0, n], isWord: true)
            c.insert(word, at: c.isEmpty ? 0 : min(1, c.count))
        }
    }

    /// English (or German, Spanish …) word typed: offered as one candidate, inserted as typed.
    /// Placed like the iOS Pinyin keyboard does (tested there: gal → none in view, box → 5th,
    /// hello / love → 1st): 4+ letters first, 3 letters after the first four Taigi candidates,
    /// 1–2 letters never. When the letters already spell Taigi in full: 3 letters never (gua = 我),
    /// 4+ letters after the first four Taigi candidates (home = 好物 …).
    private func addWords(_ c: inout [Candidate]) {
        let raw = composer.raw
        guard let lookup = wordLookup, raw.count >= 3, raw.allSatisfy({ $0.isLetter }), lookup(raw) else { return }
        let n = composer.letters.count
        let fullTaigi = c.contains(where: { $0.end == n && $0.abbrev == 0 && !$0.isWord })
        if fullTaigi && raw.count == 3 { return }
        let word = Candidate(hanji: raw, tailo: "英文", end: n, cost: 0, bounds: [0, n], isWord: true)
        let at: Int
        at = raw.count == 3 || fullTaigi ? 4 : 0
        c.insert(word, at: min(at, c.count))
    }

    /// Word-pair model (bigrams.tsv) and the text before the input (what was typed before, plus
    /// Hanji already chosen in this composition), so words rank by what they follow.
    var bigrams: Bigrams?
    var context = ""

    /// Candidates for letters; readings tried twice within one keystroke are computed once.
    private func run(_ input: InputSeq, _ previous: [UInt8]) -> [Candidate] {
        if let done = memo[input.chars] { return done }
        let c = lexicon?.candidates(for: input, bigrams: bigrams, previous: previous, user: userPairs,
                                    before: before(previous), context: clauseBefore) ?? []
        memo[input.chars] = c
        return c
    }
    /// Only the candidates for all letters: enough to judge how well a spelling reads, and much faster.
    private func judge(_ input: InputSeq, _ previous: [UInt8]) -> [Candidate] {
        if let done = memo[input.chars] ?? judged[input.chars] { return done }
        let c = lexicon?.candidates(for: input, bigrams: bigrams, previous: previous, user: userPairs, wholeOnly: true,
                                    before: before(previous), context: clauseBefore) ?? []
        judged[input.chars] = c
        return c
    }
    /// The Hanji before the input in the same clause (back to the last character that is not Hanji, twelve
    /// at most): what the neural model reads a sentence after.
    private var clauseBefore: String {
        var out: [Character] = []
        for ch in context.reversed() {
            guard out.count < 12, let u = ch.unicodeScalars.first, ch.unicodeScalars.count == 1,
                  (0x3400...0x9FFF).contains(u.value) || (0x20000...0x323AF).contains(u.value) else { break }
            out.append(ch)
        }
        return String(out.reversed())
    }
    /// The two words before the input (the model's two-word contexts need both).
    private var lastPrevious: [UInt8] = [], lastBefore: [UInt8] = []
    private func before(_ previous: [UInt8]) -> [UInt8] { previous == lastPrevious ? lastBefore : [] }
    private var memo: [[UInt8]: [Candidate]] = [:]
    private var judged: [[UInt8]: [Candidate]] = [:]

    /// How well the letters read: syllables typed only partly, then cost, of the first candidate for all of them.
    private func reading(_ c: [Candidate], _ n: Int) -> (short: Int, cost: Int, top: Candidate, full: Candidate?)? {
        guard let top = c.first(where: { $0.end == n && !$0.isWord }) else { return nil }
        return (top.short, top.cost, top, top.short == 0 ? top : c.first(where: { $0.end == n && !$0.isWord && $0.short == 0 }))
    }

    private func prefixKey(_ typed: InputSeq, _ end: Int) -> String { String(decoding: typed.chars[..<min(end, typed.count)], as: UTF8.self) }

    // MARK: - POJ spellings

    /// Pe̍h-ōe-jī spellings read as Tâi-lô: ch → ts and chh → tsh always (Tâi-lô has no c); oa → ua,
    /// oe → ue, eng → ing, ek → ik and ou → oo where that reads better, because the same letters can
    /// be Tâi-lô too (hoe = hó--ê 好的, or POJ hoe = hue 花). Both readings are tried per place, left to
    /// right. Tâi-lô wins a tie unless the user writes POJ (ch in this input, or POJ readings picked
    /// before); the other reading is offered second when it is the likelier one.
    /// A choice stands once six more letters follow it, so long inputs stay fast.
    private func readPOJ(_ work: inout InputSeq, typed: InputSeq, previous: [UInt8]) -> (list: [Candidate], other: Candidate?) {
        let n = work.count
        let (a, c, e, g, h, i, k, nn, o, t, sLetter, u) = (UInt8(97), UInt8(99), UInt8(101), UInt8(103), UInt8(104), UInt8(105), UInt8(107), UInt8(110), UInt8(111), UInt8(116), UInt8(115), UInt8(117))
        func joined(_ from: Int, _ to: Int) -> Bool {   // letters from...to typed in one go: no hyphen or tone between
            guard to < n else { return false }
            for x in (from + 1)...to where work.breakBefore[x] { return false }
            return true
        }
        var usesCh = false
        var x = 0
        while x + 1 < n {
            if work.chars[x] == c, work.chars[x + 1] == h, joined(x, x + 1) {
                work.chars[x] = t; work.chars[x + 1] = sLetter; usesCh = true   // chh → tsh follows: the h stays
                x += 2
            } else { x += 1 }
        }
        var places: [(at: Int, to: UInt8, end: Int)] = []
        x = 0
        while x + 1 < n {
            let p = work.chars[x], q = work.chars[x + 1]
            if p == o, q == a || q == e, joined(x, x + 1) { places.append((x, u, x + 2)); x += 2 }
            else if p == e, q == k, joined(x, x + 1) { places.append((x, i, x + 2)); x += 2 }
            else if p == e, q == nn, x + 2 < n, work.chars[x + 2] == g, joined(x, x + 2) { places.append((x, i, x + 3)); x += 3 }
            else if p == o, q == u, joined(x, x + 1) { places.append((x + 1, o, x + 2)); x += 2 }
            else { x += 1 }
        }
        _ = h
        typedCh = usesCh
        guard !places.isEmpty else { return (run(work, previous), nil) }
        // the reading that comes first, and the one a writer of the other spelling would mean
        let prefer = usesCh || pojPicks >= 3
        var first = work, second = work
        resolve(&first, places, typed: typed, previous: previous, prefer: prefer)
        resolve(&second, places, typed: typed, previous: previous, prefer: !prefer)
        let list = run(first, previous)
        var other: Candidate? = nil
        if second.chars != first.chars, let x = reading(list, n), let y = reading(judge(second, previous), n)?.full,
           y.cost < x.cost { other = y }
        work = first
        return (list, other)
    }

    /// Decides each ambiguous place from left to right: the reading with more full syllables wins;
    /// a tie goes to Tâi-lô, or to POJ (within a margin) when `prefer` is set.
    private func resolve(_ work: inout InputSeq, _ places: [(at: Int, to: UInt8, end: Int)], typed: InputSeq,
                         previous: [UInt8], prefer: Bool) {
        let n = work.count
        for place in places {
            let key = prefixKey(typed, place.end + 6) + "#\(place.at)\(prefer ? "p" : "t")"
            if place.end + 6 <= n, let kept = spellingCache[key] {
                if kept { work.chars[place.at] = place.to }
                continue
            }
            var changed = work
            changed.chars[place.at] = place.to
            let x = reading(judge(work, previous), n), y = reading(judge(changed, previous), n)
            var take = false
            if let x, let y {
                let fx = x.full != nil, fy = y.full != nil
                if fx != fy { take = fy }                                   // only one reads in full syllables
                else if x.short != y.short { take = y.short < x.short }
                else { take = prefer && y.cost <= x.cost + 300 }
            } else {
                take = x == nil && y != nil
            }
            if take { work = changed }
            if place.end + 6 <= n { spellingCache[key] = take }
        }
    }

    private var spellingCache: [String: Bool] = [:]
    private var typedCh = false
    /// The candidate offered second because the letters read differently in the other spelling.
    private var otherSpelling: String?
    /// How often a POJ reading was picked on this phone (kept with the learned words): from three on,
    /// POJ readings come first.
    private lazy var pojPicks: Int = defaults.integer(forKey: "pojPicks")

    private func notePick(_ c: Candidate) {
        guard typedCh || c.hanji == otherSpelling, pojPicks < 3 else { return }
        pojPicks += 1
        defaults.set(pojPicks, forKey: "pojPicks")
    }

    // MARK: - Swapped letters

    private var swapCache: [String: Int] = [:]

    /// Swaps that were accepted earlier in this input and have scrolled out of the checked window.
    private func applyKeptSwaps(_ work: inout InputSeq, typed: InputSeq) {
        for (key, at) in swapCache where at + 1 < typed.count && prefixKey(typed, at + 2) == key {
            work.chars.swapAt(at, at + 1)
        }
    }

    /// Swapped letters (tsiha for tsiah, as iOS Pinyin reads zhognguo as 中国 and jintaintianqi as
    /// 今天天气): when the letters do not read as full syllables, swaps of two neighbours among the
    /// last five letters are tried; one that leaves fewer broken syllables is offered, first when it is
    /// still the better reading after a penalty. The swap found for one keystroke is tried first at the
    /// next (the reading stays the same while typing goes on), and is kept once it leaves the window.
    private func addSwapFix(_ c: inout [Candidate], work: InputSeq, typed: InputSeq, previous: [UInt8]) {
        let n = work.count
        guard n >= 4, n <= 30, work.tone.allSatisfy({ $0 == 0 }) else { return }
        let vowels: Set<UInt8> = [97, 101, 105, 111, 117]   // a e i o u: abbreviations have few
        guard work.chars.filter({ vowels.contains($0) }).count >= 2 else { return }
        let now = reading(c, n)
        let before = lastSwap
        lastSwap = nil
        let nowShort = now?.short ?? .max
        // how the letters read one keystroke ago: a syllable that is just being typed is no slip
        let typedKey = prefixKey(typed, n)
        let wasBroken = lastRead.map { typedKey.hasPrefix($0.key) && typedKey.count == $0.key.count + 1 && $0.short > 0 } ?? false
        lastRead = (typedKey, nowShort)
        guard nowShort > 0 else { return }   // reads in full already
        func whole(_ i: Int, sameShort: Bool = false) -> (short: Int, cost: Int, top: Candidate, full: Candidate?)? {
            var v = work
            v.chars.swapAt(i, i + 1)
            guard let r = reading(judge(v, previous), n) else { return nil }
            if r.short < nowShort || (r.full != nil && now?.full == nil) { return r }
            // a swap already in use stays while it is the cheaper reading (the next syllable is half typed)
            return sameShort && r.short == nowShort && r.cost < (now?.cost ?? .max) ? r : nil
        }
        func canSwap(_ i: Int) -> Bool { i >= 0 && i + 1 < n && work.chars[i] != work.chars[i + 1] && !work.breakBefore[i + 1] }
        var best: (short: Int, cost: Int, top: Candidate, full: Candidate?)? = nil
        var bestAt = 0
        if let b = before, b.at >= n - 7, b.at + 1 < n, prefixKey(typed, b.at + 2) == b.key, let r = whole(b.at, sameShort: true) {
            best = r; bestAt = b.at
        } else {
            // Looked for only when it is likely a slip (each try costs a search): no reading in full
            // syllables at all, and two syllables broken, or one that is not just the start of the
            // next syllable (… kh, … ts) and was already broken a keystroke ago.
            var unfinished = false
            if let top = now?.top, top.bounds.count >= 2 {
                unfinished = !work.chars[top.bounds[top.bounds.count - 2]..<n].contains(where: { vowels.contains($0) })
            }
            guard now?.full == nil, nowShort >= 2 || (!unfinished && wasBroken) else { return }
            // a slip shows within a few letters: the last swaps are tried, first on the last syllables
            // alone (fast), the best one then on everything
            var from = 0
            if let top = now?.top { for b in top.bounds where b <= n - 7 { from = b } }
            func tail(_ w: InputSeq) -> InputSeq {
                from == 0 ? w : InputSeq(chars: Array(w.chars[from...]), tone: Array(w.tone[from...]),
                                         breakBefore: [false] + Array(w.breakBefore[(from + 1)...]))
            }
            let m = n - from
            let whole0 = from == 0 ? now : reading(judge(tail(work), []), m)
            let base = whole0?.short ?? .max, baseFull = whole0?.full != nil
            var found: (short: Int, cost: Int, at: Int)? = nil
            for i in [n - 2, n - 3, n - 4, n - 5] where i >= from && canSwap(i) {
                var v = work
                v.chars.swapAt(i, i + 1)
                guard let r = reading(judge(tail(v), from == 0 ? previous : []), m),
                      r.short < base || (r.full != nil && !baseFull) else { continue }
                if found == nil || (r.short, r.cost) < (found!.short, found!.cost) { found = (r.short, r.cost, i) }
            }
            if let f = found, let r = whole(f.at) { best = r; bestAt = f.at }
        }
        guard var alt = best?.top else { return }
        lastSwap = (prefixKey(typed, bestAt + 2), bestAt)
        guard !c.contains(where: { $0.hanji == alt.hanji && $0.end == n }) else { return }
        c.removeAll { $0.hanji == alt.hanji }   // the same Hanji offered for only part of the letters
        alt.cost += 300
        let first = c.first.map { alt.cost < $0.cost } ?? true
        c.insert(alt, at: first ? 0 : min(1, c.count))
        if first, bestAt == n - 7 { swapCache[prefixKey(typed, bestAt + 2)] = bestAt }
    }

    /// o and oo mixed up (toosia for to-siā 多謝, ho for hōo 予): many speakers do not tell them apart.
    /// For up to two places with an o, the other spelling is tried; a reading in full syllables that is
    /// clearly likelier than what the letters give is offered second (first when they give none).
    private func addOFix(_ c: inout [Candidate], work: InputSeq, previous: [UInt8]) {
        let n = work.count
        guard n >= 3, n <= 12, work.tone.allSatisfy({ $0 == 0 }), !work.breakBefore.dropFirst().dropLast().contains(true) else { return }
        let o = UInt8(111)
        var places: [(at: Int, double: Bool)] = []
        var i = 0
        while i < n {
            if work.chars[i] == o {
                let double = i + 1 < n && work.chars[i + 1] == o
                places.append((i, double))
                i += double ? 2 : 1
            } else { i += 1 }
        }
        guard !places.isEmpty, places.count <= 2 else { return }
        let now = reading(c, n)
        var best: Candidate? = nil
        for p in places {
            var chars = work.chars
            if p.double { chars.remove(at: p.at) } else { chars.insert(o, at: p.at) }
            let v = InputSeq(chars: chars, tone: [UInt8](repeating: 0, count: chars.count),
                             breakBefore: [Bool](repeating: false, count: chars.count + 1))
            guard let r = reading(judge(v, previous), chars.count)?.full else { continue }
            if now?.full == nil || r.cost + 300 < (now?.cost ?? .max), best == nil || r.cost < best!.cost { best = r }
        }
        guard var alt = best, !c.contains(where: { $0.hanji == alt.hanji }) else { return }
        alt.end = n; alt.bounds = [0, n]      // it stands for all the letters as typed
        c.insert(alt, at: now?.full == nil ? 0 : min(1, c.count))
    }

    /// The swap offered at the previous keystroke (letters up to it, and where).
    private var lastSwap: (key: String, at: Int)?
    /// The letters at the previous keystroke and how many of their syllables did not read in full.
    private var lastRead: (key: String, short: Int)?

    /// Words of two or more characters that the word-pair model (and the pairs learned on this phone)
    /// expects after the text: 食 → 飽, 冷飯, 點心 …; 今仔日 → 天氣, 下晡 …. The strongest pairs first,
    /// shorter words before longer ones. They complement the frequent single words of nextwords.txt,
    /// as iOS Pinyin suggests 怎么, 为什么 next to 我, 你.
    func nextWords(after text: String, limit: Int) -> [String] {
        // only after a word: at the start of a sentence the model's pairs are too many and too even
        guard let bg = bigrams, let last = text.unicodeScalars.last, last.value > 0x2E7F,
              !"。，、？！：；".unicodeScalars.contains(last) else { return [] }
        let prev = bg.previousWord(text)
        guard !prev.isEmpty else { return [] }
        var f = bg.followers(prev)
        for (next, bonus) in userPairs[prev] ?? [:] { f[next] = (f[next] ?? 0) + bonus }
        let words = f.filter { $0.value <= -150 }
            .map { (String(decoding: $0.key, as: UTF8.self), $0.value) }
            .filter { $0.0.count >= 2 && $0.0.unicodeScalars.allSatisfy { $0.value > 0x2E7F } && (renderable?($0.0) ?? true) }
            .sorted { ($0.1, $0.0.count, $0.0) < ($1.1, $1.0.count, $1.0) }
        return words.prefix(limit).map(\.0)
    }

    /// Tâi-lô readings for next-word suggestions (shown under them like under candidates).
    func readings(of words: [String]) -> [String: String] { lexicon?.readings(of: words) ?? [:] }

    /// Next-word data (nextwords.txt) for the sentence's continuation.
    var predictor: Predictor?

    /// As iOS Pinyin does (wojintianyaoqu: 我今天要去, then 我今天要去看): a sentence of two or more
    /// syllables typed in full gets a second candidate that goes on with its most likely next word.
    private func addExtension(_ c: inout [Candidate]) {
        guard let top = c.first, !top.isWord, top.short == 0,
              top.end == composer.letters.count, top.bounds.count >= 3 else { return }
        // the usual next word (我愛 → 我愛你); a pair learned on this phone comes before it
        var nexts: [String] = []
        if let bg = bigrams, let mine = userPairs[bg.previousWord(context + top.hanji)]?.min(by: { $0.value < $1.value }) {
            nexts.append(String(decoding: mine.key, as: UTF8.self))
        }
        if let n = predictor?.predictions(after: top.hanji).first { nexts.append(n) }
        var at = 1, seen = Set<String>()
        for next in nexts where seen.insert(next).inserted && seen.count <= 2 {
            let ext = Candidate(hanji: top.hanji + next, tailo: top.tailo + " …", end: top.end, cost: top.cost,
                                bounds: top.bounds, abbrev: 0, parts: top.words + [next])
            guard !c.contains(where: { $0.hanji == ext.hanji }) else { continue }
            c.insert(ext, at: min(at, c.count))
            at += 1
        }
    }

    /// Emoji after Taigi candidates that have one
    /// (as iOS Pinyin does: 咖喱 → 🍛).
    var emojiData: EmojiData?

    private func addEmoji(_ c: inout [Candidate]) {
        guard let data = emojiData else { return }
        // as iOS Pinyin (妈 → 👵, 马 → 🐎, and further down 十 🔟, 石 🪨, 手机 📱): an emoji right after each
        // Taigi candidate that has one, no repeats; among the first eight candidates at most three, so
        // the row keeps its words
        let n = composer.letters.count
        var used = Set<String>()
        var i = 0, seen = 0, early = 0
        while i < c.count, used.count < 40 {
            let x = c[i]
            if !x.isWord {
                seen += 1
                // only after candidates for everything typed: picking an emoji ends the composition
                if x.end == n, seen > 8 || early < 3, let e = data.emoji(for: x.hanji).first(where: { !used.contains($0) }) {
                    used.insert(e)
                    c.insert(Candidate(hanji: e, tailo: "", end: n, cost: 0, bounds: [0, n], isWord: true), at: i + 1)
                    if seen <= 8 { early += 1 }
                    i += 1
                }
            }
            i += 1
        }
    }


    // MARK: - Learning: words the user picks rank higher next time (kept in the extension's defaults)

    static let learnBonus = 200
    /// A word the text before the cursor already contains ranks this much better.
    static let recentBonus = 200
    /// Where learned words and pairs live: the keyboard passes the App Group's defaults, so the app
    /// can clear them ("learned", "learnedPairs"). Never sent anywhere.
    var defaults: UserDefaults = .standard { didSet { reloadLearned() } }
    private lazy var learned: [String: Int] = (defaults.dictionary(forKey: "learned") as? [String: Int]) ?? [:]

    private func learn(_ hanji: String) {
        learned[hanji, default: 0] += 1
        if learned.count > 5000 { learned = learned.filter { $0.value > 1 } }
        defaults.set(learned, forKey: "learned")
    }

    // Word pairs picked on this phone (伊 → 想, 我 → 欲 …): each use adds `pairBonus`, up to four uses.
    // Kept in the extension's own defaults, like the words above; never leaves the device.
    static let pairBonus = 100
    private lazy var learnedPairs: [String: Int] = (defaults.dictionary(forKey: "learnedPairs") as? [String: Int]) ?? [:]
    private lazy var userPairs: [[UInt8]: [[UInt8]: Int]] = pairTable()

    private func pairTable() -> [[UInt8]: [[UInt8]: Int]] {
        var t: [[UInt8]: [[UInt8]: Int]] = [:]
        for (k, n) in learnedPairs {
            let f = k.split(separator: "\t", maxSplits: 1)
            guard f.count == 2 else { continue }
            t[Array(f[0].utf8), default: [:]][Array(f[1].utf8)] = -InputEngine.pairBonus * min(n, 4)
        }
        return t
    }

    /// Learns the pairs inside a picked candidate and the pair it makes with the word before it.
    private func learnPairs(_ c: Candidate) {
        let prev = bigrams.map { String(decoding: $0.previousWord(context), as: UTF8.self) } ?? ""
        var chain = c.words
        if !prev.isEmpty { chain.insert(prev, at: 0) }
        guard chain.count > 1 else { return }
        for (a, b) in zip(chain, chain.dropFirst()) { learnedPairs[a + "\t" + b, default: 0] += 1 }
        if learnedPairs.count > 5000 { learnedPairs = learnedPairs.filter { $0.value > 1 } }
        defaults.set(learnedPairs, forKey: "learnedPairs")
        userPairs = pairTable()
    }

    /// Reads learned words and pairs again (the app may have cleared them).
    func reloadLearned() {
        learned = (defaults.dictionary(forKey: "learned") as? [String: Int]) ?? [:]
        learnedPairs = (defaults.dictionary(forKey: "learnedPairs") as? [String: Int]) ?? [:]
        userPairs = pairTable()
        pojPicks = defaults.integer(forKey: "pojPicks")
    }

    /// Forgets everything learned on this phone (words and word pairs).
    func forgetLearned() {
        learned = [:]; learnedPairs = [:]; userPairs = [:]; pojPicks = 0
        defaults.removeObject(forKey: "learned"); defaults.removeObject(forKey: "learnedPairs")
        defaults.removeObject(forKey: "pojPicks")
    }

    func type(_ c: Character) { composer.append(.letter(c)); refresh() }

    /// A letter key: z f x v q after a syllable set its tone (like Vietnamese Telex), otherwise a letter.
    func key(_ c: Character) {
        if toneLettersEnabled, isComposing, let t = Tone.toneOfLetter[Character(c.lowercased())], tone(t, key: c) { return }
        type(c)
    }

    /// App setting: z f x d q as tone letters (the keyboard turns this off by default).
    var toneLettersEnabled = true
    func hyphen() {
        guard isComposing else { return }
        composer.append(.hyphen); refresh()
    }
    func backspace() { composer.removeLast(); refresh() }
    func clear() { composer.clear(); candidates = []; picks = [] }

    /// Applies a tone to the syllable being typed. Returns false if there is nothing to mark.
    @discardableResult
    func tone(_ t: Int, key: Character? = nil) -> Bool {
        let letters = composer.letters
        let run = composer.openRun
        guard !run.isEmpty else { return false }
        let n = letters.count
        var range: Range<Int>? = nil
        if let top = candidates.first, top.end == n, top.bounds.count >= 2 {
            let s = top.bounds[top.bounds.count - 2]
            if s >= run.lowerBound, lexicon?.syllables.contains(String(letters[s..<n]).lowercased()) == true {
                range = s..<n
            }
        }
        if range == nil, let off = lexicon?.longestSyllableSuffix(String(letters[run])) {
            range = (run.lowerBound + off)..<n
        }
        let r = range ?? run
        guard let i = Tone.markIndex(Array(letters[r])) else { return false }
        composer.append(.tone(t, at: r.lowerBound + i, start: r.lowerBound, end: r.upperBound, closes: true, key: key))
        refresh()
        return true
    }

    /// A vowel picked with its tone from the press-and-hold popup (á, a̍ …).
    func type(_ c: Character, tone t: Int) {
        composer.append(.letter(c))
        let i = composer.letters.count - 1
        composer.append(.tone(t, at: i, start: i, end: i + 1, closes: false, key: nil))
        refresh()
    }

    /// Chooses a candidate: returns the Hanji to insert. Letters it did not cover stay in the composer.
    func choose(_ c: Candidate) -> String {
        if c.isWord {
            composer.clear()
            refresh()
            return c.hanji
        }
        if c.hanji.unicodeScalars.first?.isASCII != true {   // not "w我": letters kept as typed in front
            learn(c.hanji)
            learnPairs(c)
            notePick(c)
        }
        let before = composer, contextBefore = context
        composer.dropLetters(c.end)
        if !composer.isEmpty {
            context += c.hanji   // the rest now follows the chosen word
            picks.append((before, composer.events, contextBefore, c.hanji))
        } else {
            picks = []
        }
        refresh()
        return c.hanji
    }

    /// Picks made in this composition, so delete right after one takes it back (as on iOS Pinyin:
    /// 你好 picked from nihaoma, then delete → ni hao ma again).
    private var picks: [(before: Composer, after: [Composer.Event], context: String, hanji: String)] = []

    /// Takes back the last pick when nothing was typed since; returns its Hanji (to remove from the
    /// chosen text), or nil when delete should remove a keystroke instead.
    func undoPick() -> String? {
        guard let p = picks.last, p.after == composer.events else { picks = []; return nil }
        picks.removeLast()
        composer = p.before
        context = p.context
        refresh()
        return p.hanji
    }
}
