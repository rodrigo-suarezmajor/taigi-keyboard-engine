import Foundation

/// What the user typed, as the matcher sees it.
struct InputSeq {
    /// Lowercase ASCII letters.
    var chars: [UInt8] = []
    /// Tone constraint per letter: 0 = none, 2...9 = that tone, 1 = "unmarked" (tone 1, 4 or neutral).
    var tone: [UInt8] = []
    /// breakBefore[i]: a syllable must start at letter i (hyphen typed, or a tone key closed the syllable).
    var breakBefore: [Bool] = [false]
    var count: Int { chars.count }
}

struct Candidate: Equatable {
    var hanji: String
    var tailo: String
    /// Letters consumed from the start of the input.
    var end: Int
    var cost: Int
    /// Syllable start positions, followed by `end`.
    var bounds: [Int]
    /// Syllables typed only partly (or as one letter).
    var abbrev = 0
    /// Not Taigi: the typed letters as a word (English etc.), inserted as typed.
    var isWord = false
    /// Syllables typed only partly ("i" for iû); a full one-letter syllable ("i" for i) is not.
    var short = 0
    /// The words of a multi-word candidate (伊想貧惰 = 伊 想 貧惰), for learning word pairs.
    var parts: [String] = []
    var words: [String] { parts.isEmpty ? [hanji] : parts }
}

/// Memory-mapped lexicon (see tools/build_lexicon.py) and the abbreviation-aware matcher.
///
/// A word matches input letters when the input splits into one non-empty prefix of each of the
/// word's syllables, in order: "gal" = g|a|l = guá ài lí, "guaaili" = gua|ai|li, "guaali" = gua|a|li.
/// Every syllable typed only partly (or as one letter) costs `abbrevPenalty`, so full syllables
/// beat abbreviations.
final class Lexicon {
    static let abbrevPenalty = 220
    static let maxCandidates = 300
    /// Largest bonus a word can get for following another (model + learned on this phone).
    static let maxPairBonus = 600
    /// The model's mark for the end of a clause, stored like a following word.
    static let clauseEnd: [UInt8] = Array("</s>".utf8)
    /// Off only in tools, to measure what the clause-end bonus adds.
    nonisolated(unsafe) static var endBonus = true
    /// Readings kept per position (8 on the phone). Tools widen it and ask for every whole-input sentence,
    /// to see what a re-ranker could choose from (tools/lm_nbest.swift).
    nonisolated(unsafe) static var beamWidth = 8
    nonisolated(unsafe) static var everySentence = false
    /// The neural model (neural.bin), when the build has one, and what one nat of its sentence cost
    /// weighs against word costs (tools/nn_lm.py rerank: 20 to 60 do about equally well).
    var neural: NeuralLM?
    nonisolated(unsafe) static var neuralWeight: Float = 40

    private let data: Data
    private var lineStarts: [Int32] = []
    private var blocks = [Range<Int>](repeating: 0..<0, count: 26)
    let syllables: Set<String>

    init(lexiconURL: URL, syllablesURL: URL) throws {
        data = try Data(contentsOf: lexiconURL, options: .alwaysMapped)
        let syl = (try? String(contentsOf: syllablesURL, encoding: .utf8)) ?? ""
        syllables = Set(syl.split(separator: "\n").map(String.init))
        var starts: [Int32] = []
        starts.reserveCapacity(100_000)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var i = 0
            while i < n {
                starts.append(Int32(i))
                while i < n && p[i] != 10 { i += 1 }
                i += 1
            }
        }
        lineStarts = starts
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            var lo = [Int](repeating: Int.max, count: 26), hi = [Int](repeating: 0, count: 26)
            for (k, s) in starts.enumerated() {
                let b = Int(p[Int(s)]) - 97
                guard b >= 0 && b < 26 else { continue }
                lo[b] = min(lo[b], k); hi[b] = max(hi[b], k + 1)
            }
            for b in 0..<26 where lo[b] != Int.max { blocks[b] = lo[b]..<hi[b] }
        }
    }

    var entryCount: Int { lineStarts.count }

    // MARK: - Matching

    private struct Hit {
        var line: Int
        var end: Int
        var cost: Int
        var bounds: [Int]
        var abbr: Int
        /// syllables typed only partly ("i" for iû); a full one-letter syllable ("i" for i) is not
        var short: Int
    }

    /// All words that match input letters starting at `start`, each with the end position reached.
    private func hits(_ input: InputSeq, from start: Int, base p: UnsafePointer<UInt8>, size: Int) -> [Hit] {
        let b = Int(input.chars[start]) - 97
        guard b >= 0 && b < 26 else { return [] }
        let n = input.count
        var out: [Hit] = []
        var stack = [Int](repeating: 0, count: 12)
        input.chars.withUnsafeBufferPointer { ch in
        input.tone.withUnsafeBufferPointer { tn in
        input.breakBefore.withUnsafeBufferPointer { br in
            for line in blocks[b] {
                let ls = Int(lineStarts[line])
                var tab = ls
                while tab < size && p[tab] != 9 { tab += 1 }
                let tonesAt = tab + 1
                var bestEnd: [Int: (abbr: Int, short: Int, bounds: [Int])] = [:]

                // DFS over syllables: syllable `syl` starts at key offset `kp`, input offset `ip`.
                func dfs(_ kp: Int, _ ip: Int, _ syl: Int, _ abbr: Int, _ short: Int) {
                    stack[syl] = ip
                    if syl >= 9 { return }
                    let tone = p[tonesAt + syl] &- 48
                    var m = 0
                    while ip + m < n {
                        let kc = p[kp + m]
                        if kc == 32 || kc == 9 { break }
                        if ch[ip + m] != kc { return }
                        if m > 0 && br[ip + m] { return }
                        let c = tn[ip + m]
                        if c != 0 {
                            if c == 1 {
                                if !(tone == 1 || tone == 4 || tone == 0) { return }
                            } else if c != tone { return }
                        }
                        m += 1
                        // after m letters of this syllable: either it is complete or we abbreviate here
                        var q = kp + m
                        let full = p[q] == 32 || p[q] == 9
                        while p[q] != 32 && p[q] != 9 { q += 1 }
                        // a one-letter syllable counts as abbreviated too: "a" in "gal" may be 仔 or 愛
                        let a = abbr + (full && m > 1 ? 0 : 1)
                        let sh = short + (full ? 0 : 1)
                        if p[q] == 9 {
                            let e = ip + m
                            if let old = bestEnd[e], (old.abbr, old.short) <= (a, sh) { continue }
                            stack[syl + 1] = e
                            bestEnd[e] = (a, sh, Array(stack[0...(syl + 1)]))
                        } else {
                            dfs(q + 1, ip + m, syl + 1, a, sh)
                        }
                    }
                }
                dfs(ls, start, 0, 0, 0)
                if bestEnd.isEmpty { continue }
                // cost field
                var c = tonesAt
                while p[c] != 9 { c += 1 }
                c += 1
                var cost = 0
                while p[c] >= 48 && p[c] <= 57 { cost = cost * 10 + Int(p[c] - 48); c += 1 }
                for (e, v) in bestEnd {
                    out.append(Hit(line: line, end: e, cost: cost + v.abbr * Lexicon.abbrevPenalty, bounds: v.bounds, abbr: v.abbr, short: v.short))
                }
            }
        }}}
        return out
    }

    /// The Hanji field of a line as UTF-8 bytes (for the word-pair model).
    private func hanjiBytes(_ line: Int, _ p: UnsafePointer<UInt8>, _ size: Int) -> [UInt8] {
        var a = Int(lineStarts[line]), tabs = 0
        while a < size, tabs < 3 { if p[a] == 9 { tabs += 1 }; a += 1 }
        var b = a
        while b < size, p[b] != 9, p[b] != 10 { b += 1 }
        return Array(UnsafeBufferPointer(start: p + a, count: b - a))
    }

    /// The usual Tâi-lô reading of words (the cheapest entry for each): for the next-word suggestions,
    /// which are known only by their Hanji. One pass over the lexicon; results are remembered.
    func readings(of words: [String]) -> [String: String] {
        var out: [String: String] = [:]
        var want = Set<[UInt8]>()
        for w in words { if let r = readingCache[w] { out[w] = r } else { want.insert(Array(w.utf8)) } }
        guard !want.isEmpty else { return out }
        var best: [[UInt8]: (cost: Int, line: Int)] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            let size = raw.count
            for line in 0..<lineStarts.count {
                var a = Int(lineStarts[line]), tabs = 0, cost = 0
                while a < size, tabs < 3 {
                    if p[a] == 9 { tabs += 1 } else if tabs == 2 { cost = cost * 10 + Int(p[a] &- 48) }
                    a += 1
                }
                var b = a
                while b < size, p[b] != 9, p[b] != 10 { b += 1 }
                let h = Array(UnsafeBufferPointer(start: p + a, count: b - a))
                if want.contains(h), cost < (best[h]?.cost ?? .max) { best[h] = (cost, line) }
            }
        }
        for w in want {
            let word = String(decoding: w, as: UTF8.self)
            let r = best[w].map { fields($0.line).tailo } ?? ""
            readingCache[word] = r
            out[word] = r
        }
        return out
    }
    private var readingCache: [String: String] = [:]

    private func fields(_ line: Int) -> (hanji: String, tailo: String) {
        let s = Int(lineStarts[line])
        let e = line + 1 < lineStarts.count ? Int(lineStarts[line + 1]) - 1 : data.count
        let str = String(decoding: data[s..<e], as: UTF8.self)
        let f = str.split(separator: "\t", omittingEmptySubsequences: false)
        guard f.count >= 5 else { return ("", "") }
        return (String(f[3]), String(f[4]))
    }

    /// Candidates for the whole input, best first: single words and the best multi-word
    /// composition covering all letters, then words covering only the beginning (longest first).
    /// `bigrams`, `previous`: the word-pair model and the word before the input (UTF-8; "<s>" at the
    /// start of a clause, empty when unknown). Each word then costs its own cost plus the pair bonus
    /// for the word before it.
    /// `user`: word pairs learned on this phone (prev → next → bonus), added to the model's bonus.
    /// `before`: the word before `previous`. The model also knows what follows two words ("first second"
    /// keys), which decides what one word cannot (… 的 or 會 after 無一定); its bonus adds to the pair's.
    /// `wholeOnly`: only the candidates for all letters (to judge a reading; much less work).
    func candidates(for input: InputSeq, bigrams: Bigrams? = nil, previous: [UInt8] = [],
                    user: [[UInt8]: [[UInt8]: Int]] = [:], wholeOnly: Bool = false,
                    before: [UInt8] = [], context: String = "") -> [Candidate] {
        let n = input.count
        guard n > 0 else { return [] }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Candidate] in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            let size = raw.count
            let inf = Int.max / 4
            // Beam over the input: the `beam` cheapest ways to read the first e letters as words, so
            // several sentences can be offered (nhm on Pinyin: 你好吗, 你会吗, 你好忙 …).
            struct State { var cost: Int; var hit: Hit?; var from: Int; var prev: Int; var word: [UInt8] }
            let beam = Lexicon.beamWidth
            var states = [[State]](repeating: [], count: n + 1)
            states[0] = [State(cost: 0, hit: nil, from: -1, prev: -1, word: previous)]
            var firstAdj: [Int] = []        // pair bonus of each first word after `previous`
            var followCache: [[UInt8]: [[UInt8]: Int]] = [:]
            let pairs = bigrams != nil || !user.isEmpty
            // the model's followers of a word plus the pairs learned on this phone
            func followersOf(_ w: [UInt8]) -> [[UInt8]: Int] {
                if let f = followCache[w] { return f }
                var f = bigrams?.followers(w) ?? [:]
                for (next, bonus) in user[w] ?? [:] { f[next] = max((f[next] ?? 0) + bonus, -Lexicon.maxPairBonus) }
                followCache[w] = f
                return f
            }
            var first: [Hit] = []
            for s in 0..<n where !states[s].isEmpty {
                let hs = hits(input, from: s, base: p, size: size)
                let words = pairs ? hs.map { hanjiBytes($0.line, p, size) } : []
                if s == 0 {
                    first = hs
                    if pairs {
                        let f = followersOf(previous)
                        let f2 = before.isEmpty || previous.isEmpty ? [:] : followersOf(before + [32] + previous)
                        firstAdj = words.map { max((f[$0] ?? 0) + (f2[$0] ?? 0), -Lexicon.maxPairBonus) }
                    }
                }
                for (i, st) in states[s].enumerated() {
                    var follow: [[UInt8]: Int]? = nil
                    var follow2: [[UInt8]: Int]? = nil      // after the two words this reading ends with
                    for (j, h) in hs.enumerated() {
                        var list = states[h.end]
                        // cannot make the beam even with the largest bonus: skip before any lookup
                        if list.count >= beam, st.cost + h.cost - Lexicon.maxPairBonus >= list[list.count - 1].cost { continue }
                        var a = 0
                        if pairs {
                            if s == 0 { a = firstAdj[j] } else {
                                if follow == nil {
                                    follow = followersOf(st.word)
                                    let earlier = st.from == 0 ? previous : (st.from > 0 ? states[st.from][st.prev].word : [])
                                    follow2 = earlier.isEmpty || st.word.isEmpty ? [:] : followersOf(earlier + [32] + st.word)
                                }
                                a = max((follow![words[j]] ?? 0) + (follow2![words[j]] ?? 0), -Lexicon.maxPairBonus)
                            }
                        }
                        let c = st.cost + h.cost + a
                        if list.count >= beam, c >= list[list.count - 1].cost { continue }
                        let at = list.firstIndex { $0.cost > c } ?? list.count
                        list.insert(State(cost: c, hit: h, from: s, prev: i, word: words.isEmpty ? [] : words[j]), at: at)
                        if list.count > beam { list.removeLast() }
                        states[h.end] = list
                    }
                }
            }
            // single words also rank with the bonus for following the word before the input
            for i in first.indices where i < firstAdj.count { first[i].cost += firstAdj[i] }
            // readings of the whole input also get the model's bonus for ending a clause with their last
            // word (ah at the end: 矣 rather than 啊)
            if pairs, Lexicon.endBonus {
                func endAdj(_ w: [UInt8]) -> Int { w.isEmpty ? 0 : (followersOf(w)[Lexicon.clauseEnd] ?? 0) }
                for i in states[n].indices { states[n][i].cost += endAdj(states[n][i].word) }
                states[n].sort { $0.cost < $1.cost }
                for i in first.indices where first[i].end == n { first[i].cost += endAdj(hanjiBytes(first[i].line, p, size)) }
            }
            var best = states.map { $0.first?.cost ?? inf }
            func pathOf(_ e: Int, _ i: Int) -> [Hit] {
                var out: [Hit] = []
                var e = e, i = i
                while e > 0, i >= 0, let h = states[e][i].hit { out.append(h); let st = states[e][i]; e = st.from; i = st.prev }
                return out.reversed()
            }
            func sentence(_ path: [Hit], cost: Int) -> Candidate {
                var hj = "", tl: [String] = [], ws: [String] = [], bounds: [Int] = [], ab = 0, sh = 0
                for h in path {
                    let f = fields(h.line)
                    hj += f.hanji; ws.append(f.hanji); tl.append(f.tailo); bounds += h.bounds.dropLast(); ab += h.abbr; sh += h.short
                }
                bounds.append(path.last?.end ?? 0)
                return Candidate(hanji: hj, tailo: tl.joined(separator: " "), end: path.last?.end ?? 0, cost: cost, bounds: bounds, abbrev: ab, short: sh, parts: ws)
            }

            // The neural model's say on the readings of the whole input (two syllables or more): the search
            // above ranks by word costs and word pairs, the model reads each sentence as a whole, after the
            // Hanji before it in the clause (`context`). Its cost, weighted, is added to the sentences the
            // beam kept and to the cheapest whole-input words; the rest stay behind those.
            if let nn = neural, !states[n].isEmpty, pathOf(n, 0).reduce(0, { $0 + $1.bounds.count - 1 }) >= 2 {
                func extra(_ hanji: String) -> Int { Int(Lexicon.neuralWeight * nn.cost(of: hanji, after: context)) }
                for i in states[n].indices {
                    states[n][i].cost += extra(pathOf(n, i).map { fields($0.line).hanji }.joined())
                }
                states[n].sort { $0.cost < $1.cost }
                best[n] = states[n][0].cost
                var worst = 0
                let singles = first.indices.filter { first[$0].end == n }.sorted { first[$0].cost < first[$1].cost }
                for (k, i) in singles.enumerated() {
                    if k < 12 {
                        let a = extra(fields(first[i].line).hanji)
                        first[i].cost += a
                        worst = max(worst, a)
                    } else { first[i].cost += worst }
                }
            }

            var out: [Candidate] = []
            var seen = Set<String>()
            let path = states[n].isEmpty ? [] : pathOf(n, 0)
            // whole input: single words and multi-word sentences, cheapest first (sentences within
            // reach of the best one)
            var whole = first.filter { $0.end == n }.map { h -> Candidate in
                let f = fields(h.line)
                return Candidate(hanji: f.hanji, tailo: f.tailo, end: n, cost: h.cost, bounds: h.bounds, abbrev: h.abbr, short: h.short)
            }
            // several sentences only for short abbreviations (nhm: 你好吗, 你会吗 …). Typed in full syllables,
            // or longer than four syllables, Pinyin offers one sentence and then its first words, to pick
            // step by step.
            let abbreviated = path.contains { $0.short > 0 }
            let syllables = path.reduce(0) { $0 + $1.bounds.count - 1 }
            // short inputs typed in full get close alternatives too (nihaoma: 你好吗, 你号码)
            let alternatives = abbreviated ? syllables <= 4 : syllables <= 3
            let reach = abbreviated ? 400 : 250
            for (i, st) in states[n].enumerated() where i == 0 || Lexicon.everySentence || (alternatives && st.cost <= best[n] + reach) {
                let ph = pathOf(n, i)
                if ph.count > 1 { whole.append(sentence(ph, cost: st.cost)) }
            }
            whole.sort { $0.cost < $1.cost }
            // What was typed is itself a complete reading (khue = 溪), yet a shortened one is cheaper
            // (k hue = 教會): as on Pinyin (wan gives 玩 萬 晚, never w a n), the readings that take the
            // letters as typed come first, the shortened ones after them.
            // The same for one syllable whose best reading is as typed (thau: 頭 透 偷 … before t hau = 等候).
            let fullFirst = whole.contains { $0.short == 0 } && whole.contains { $0.short > 0 }
                && ((whole.first?.short ?? 0) > 0 || syllables < 2)
            if fullFirst { whole = whole.filter { $0.short == 0 } + whole.filter { $0.short > 0 } }
            if wholeOnly {
                for c in whole where out.count < 60 { if seen.insert(c.hanji).inserted { out.append(c) } }
                return out
            }
            // Few candidates before the single characters, as on iOS Pinyin (nihao: 你好 and two or three
            // more, then 你 尼 泥 …): of two or more syllables, the best readings for all letters first
            // (typed in full: only those that read every syllable in full); the others wait until after
            // the first single characters.
            var later: [Candidate] = []
            let lead = syllables >= 2 ? (abbreviated ? 5 : 6) : 60
            var led = 0
            var ledShort = 0
            for c in whole {
                if seen.contains(c.hanji) { continue }
                if fullFirst {
                    // up to twelve as typed, then a few shortened readings; the rest after the singles
                    if c.short == 0 ? led < 12 : ledShort < 4 {
                        seen.insert(c.hanji); out.append(c)
                        if c.short == 0 { led += 1 } else { ledShort += 1 }
                    } else if later.count < 60 { later.append(c) }
                } else if led < lead, syllables < 2 || abbreviated || c.short == 0 {
                    seen.insert(c.hanji); out.append(c); led += 1
                } else if later.count < 60 {
                    later.append(c)
                }
            }

            // Then Pinyin's order (studied on iOS: wmmtqgysdc → 我们明天去供应商达成, 我们明天, 我妈妈, 我明明,
            // 我妹妹 … 我们, 外面 … 我): one natural chunk of the sentence's beginning (its first half of words),
            // then options for its first three syllables, two, one, each the best readings that end exactly
            // there (several words or one). A wrong start is then fixed piece by piece instead of offering
            // the same sentence cut at every length.
            let partial = first.filter { $0.end < n }
            let typedInFull = !path.isEmpty && !abbreviated
            let sylEnds = path.flatMap { $0.bounds.dropFirst() }.filter { $0 < n }   // syllable ends, ascending
            func shortUpTo(_ e: Int) -> Int {                                          // shortened syllables of the sentence up to e
                path.prefix((path.firstIndex { $0.end >= e } ?? path.count - 1) + 1).reduce(0) { $0 + $1.short }
            }
            // the chunk: the longest beginning of whole words covering at most half the syllables (at least
            // two): 我们明天 of ten, 我來 of gua lai kiann, 伊想 of i siūnn pîn-tuānn
            var chunkSyl = 0
            if path.count >= 2 {
                let total = sylEnds.count + 1
                func syl(_ k: Int) -> Int { path.prefix(k).reduce(0) { $0 + $1.bounds.count - 1 } }
                var k = 0
                while k + 1 < path.count, syl(k + 1) <= max(2, total / 2) { k += 1 }
                if syl(k) < 2 { k = (1..<path.count).first { syl($0) >= 2 } ?? 0 }
                if k > 0 {
                    let words = Array(path.prefix(k))
                    let e = words.last!.end
                    let c = sentence(words, cost: best[e])
                    if seen.insert(c.hanji).inserted { out.append(c) }
                    chunkSyl = syl(k)
                }
            }
            let wordEnds = Set(path.map(\.end))
            // abbreviations: options for the first 3, 2, 1 letters always; full syllables: shorter than the chunk
            let maxLevel = abbreviated || chunkSyl == 0 ? min(3, sylEnds.count) : max(1, min(3, chunkSyl - 1))
            for k in stride(from: maxLevel, through: 1, by: -1) where k <= sylEnds.count {
                if out.count >= Lexicon.maxCandidates { break }
                let e = sylEnds[k - 1]
                // typed in full syllables, no combinations that cut through one of the sentence's words
                if typedInFull && k > 1 && !wordEnds.contains(e) { continue }
                let limit = k == 1 ? 12 : (k == 2 ? 4 : 3)      // shown now; the rest after the singles
                let short = shortUpTo(e)
                var level: [Candidate] = []
                for (i, st) in states[e].enumerated() {
                    let ph = pathOf(e, i)
                    if ph.reduce(0, { $0 + $1.short }) <= short { level.append(sentence(ph, cost: st.cost)) }
                }
                for h in partial where h.end == e && h.short <= short {
                    let f = fields(h.line)
                    level.append(Candidate(hanji: f.hanji, tailo: f.tailo, end: e, cost: h.cost, bounds: h.bounds, abbrev: h.abbr, short: h.short))
                }
                level.sort { $0.cost < $1.cost }
                var added = 0
                var more: [Candidate] = []
                for c in level where !seen.contains(c.hanji) {
                    if added < limit { seen.insert(c.hanji); out.append(c); added += 1 }
                    else if k > 1 ? more.count < 12 : true { more.append(c) }
                }
                if k > 1 { later += more } else {
                    // after the first singles: the longer candidates held back, then the other singles
                    for c in later + more where out.count < Lexicon.maxCandidates {
                        if seen.insert(c.hanji).inserted { out.append(c) }
                    }
                    later = []
                }
            }
            for c in later where out.count < Lexicon.maxCandidates { if seen.insert(c.hanji).inserted { out.append(c) } }
            // typed in full syllables: shortened readings last; typed as abbreviations (ispt): longest first
            let rest = partial.sorted {
                typedInFull ? ($0.short, -$0.end, $0.cost) < ($1.short, -$1.end, $1.cost)
                            : (-$0.end, $0.cost) < (-$1.end, $1.cost)
            }
            for h in rest {
                if out.count >= Lexicon.maxCandidates { break }
                let f = fields(h.line)
                if seen.insert(f.hanji).inserted {
                    out.append(Candidate(hanji: f.hanji, tailo: f.tailo, end: h.end, cost: h.cost, bounds: h.bounds, abbrev: h.abbr))
                }
            }
            return out
        }
    }

    /// Longest suffix of `letters` (lowercase, no marks) that is a Tâi-lô syllable.
    func longestSyllableSuffix(_ letters: String) -> Int? {
        let a = Array(letters.lowercased())
        for k in stride(from: min(a.count, 7), through: 1, by: -1) {
            if syllables.contains(String(a[(a.count - k)...])) { return a.count - k }
        }
        return nil
    }
}
