// Benchmark: how often the keyboard's first candidate is the right clause.
// Test set: a file of held-out clauses, one per line: letters <TAB> first letters <TAB> expected Hanji.
// (The test sets behind the numbers in the README contain text that cannot be redistributed and are not
// in this repository; TESTFILE=path points the benchmark at your own.)
// Each clause is typed twice: in full syllables without tones (tsitlangaitshuttsitpuann) and as first letters
// of its syllables (tlattp). Prints top-1 and top-3 accuracy for both.
//
//   make bench TESTFILE=my-clauses.tsv
//   NO_LM=1       without the word-pair model
//   NO_NEURAL=1   without the neural model
import Foundation

let env = ProcessInfo.processInfo.environment
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
// RES=dir: other resources (an older lexicon / model, to compare). TEST=spoken / spoken2: other test files
// (tools/lm_test_spoken.tsv, tools/lm_test_spoken2.tsv: everyday spoken language).
let res = env["RES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("Keyboard/Resources")
let suffix = env["LEXICON"] == "public" ? "-public" : ""
let lex = try! Lexicon(lexiconURL: res.appendingPathComponent("lexicon\(suffix).tsv"),
                       syllablesURL: res.appendingPathComponent("syllables\(suffix).txt"))
let bigrams = env["NO_LM"] == nil ? Bigrams(url: res.appendingPathComponent("bigrams\(suffix).tsv")) : nil
if env["NO_END"] != nil { Lexicon.endBonus = false }
// NEURAL=file: the neural model to re-rank with (default: neural.bin among the resources, if there);
// NO_NEURAL=1: without it. NEURAL_WEIGHT=n, BEAM=n: its weight and the search's beam width.
if env["NO_NEURAL"] == nil {
    lex.neural = NeuralLM(url: env["NEURAL"].map { URL(fileURLWithPath: $0) } ?? res.appendingPathComponent("neural\(suffix).bin"))
}
if let w = env["NEURAL_WEIGHT"].flatMap(Float.init) { Lexicon.neuralWeight = w }
if let b = env["BEAM"].flatMap(Int.init) { Lexicon.beamWidth = b }
let limit = Int(env["N"] ?? "") ?? Int.max

let testFile = env["TEST"] == "spoken" ? "tools/lm_test_spoken.tsv" : env["TEST"] == "spoken2" ? "tools/lm_test_spoken2.tsv" : "tools/lm_test\(suffix).tsv"
// TESTFILE=path: another test file
let text = try! String(contentsOf: env["TESTFILE"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent(testFile), encoding: .utf8)
var cases: [(full: String, abbr: String, hanji: String)] = []
for line in text.split(separator: "\n") where !line.hasPrefix("#") {
    let f = line.split(separator: "\t").map(String.init)
    if f.count == 3 { cases.append((f[0], f[1], f[2])) }
}
cases = Array(cases.prefix(limit))

func top(_ letters: String) -> [String] {
    let e = InputEngine(lexicon: lex)
    e.bigrams = bigrams
    for ch in letters { e.type(ch) }
    return e.candidates.filter { $0.end == e.composer.letters.count }.prefix(3).map(\.hanji)
}

var full1 = 0, full3 = 0, abbr1 = 0, abbr3 = 0, abbrN = 0
let t0 = Date()
var misses: [String] = []
for c in cases {
    let f = top(c.full)
    if f.first == c.hanji { full1 += 1 } else if misses.count < 12 { misses.append("\(c.full): \(f.first ?? "-") ≠ \(c.hanji)") }
    if f.contains(c.hanji) { full3 += 1 }
    // abbreviations: clauses of up to four syllables (longer ones are guesswork on any keyboard)
    if c.abbr.count <= 4 {
        abbrN += 1
        let a = top(c.abbr)
        if a.first == c.hanji { abbr1 += 1 }
        if a.contains(c.hanji) { abbr3 += 1 }
    }
}
// --- What a user actually does (measures the whole keyboard, not only the first sentence) ---
// 1. Character accuracy of the first candidate: how much of the clause is right without correcting.
// 2. Picking step by step, as on Pinyin: type the clause, then keep picking the candidate that gives
//    the longest correct beginning. Counts the picks, where each was in the list (first / in the
//    row of five / further down), and clauses that cannot be completed at all (a word is missing).
//    Words already picked are the context for what follows, as in real typing.
func editDistance(_ a: [Character], _ b: [Character]) -> Int {
    var row = Array(0...b.count)
    for i in 1...max(a.count, 1) where !a.isEmpty {
        var prev = row[0]; row[0] = i
        for j in 1...max(b.count, 1) where !b.isEmpty {
            let cur = row[j]
            row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
            prev = cur
        }
    }
    return a.isEmpty ? b.count : row[b.count]
}
var chars = 0, charErrors = 0, picks = 0, pickFirst = 0, pickRow = 0, pickFar = 0, stuck = 0, keys = 0, onePick = 0
if env["STEPS"] != "0" {
    for c in cases {
        let target = Array(c.hanji)
        let e = InputEngine(lexicon: lex)
        e.bigrams = bigrams
        e.defaults = UserDefaults(suiteName: "lm-bench-\(ProcessInfo.processInfo.processIdentifier)")!
        e.forgetLearned()
        e.context = "\n"
        for ch in c.full { e.type(ch) }
        let n0 = e.composer.letters.count
        let first = Array(e.candidates.first { $0.end == n0 && !$0.isWord }?.hanji ?? "")
        chars += target.count; charErrors += min(editDistance(first, target), target.count)
        keys += c.full.count
        var done = 0, mine = 0, failed = false
        while done < target.count, e.isComposing {
            let rest = String(target[done...])
            var best = -1, bestLen = 0
            for (i, cand) in e.candidates.enumerated() where !cand.isWord && cand.hanji.count > bestLen && rest.hasPrefix(cand.hanji) {
                best = i; bestLen = cand.hanji.count
            }
            guard best >= 0 else { failed = true; break }
            // a user takes the first good candidate in view rather than hunting for a longer one
            if best >= 5, let near = e.candidates.prefix(5).enumerated().filter({ !$0.element.isWord && rest.hasPrefix($0.element.hanji) }).max(by: { $0.element.hanji.count < $1.element.hanji.count }) {
                best = near.offset; bestLen = near.element.hanji.count
            }
            mine += 1
            if best == 0 { pickFirst += 1 } else if best < 5 { pickRow += 1 } else { pickFar += 1 }
            _ = e.choose(e.candidates[best])
            done += bestLen
        }
        if failed || done < target.count { stuck += 1 } else { picks += mine; if mine == 1 { onePick += 1 } }
    }
}
let n = Double(cases.count)
func pct(_ x: Int, of m: Double = n) -> String { String(format: "%.1f%%", Double(x) / max(m, 1) * 100) }
print("clauses \(cases.count), \(Int(Date().timeIntervalSince(t0) * 1000 / max(n + Double(abbrN), 1))) ms per input, model: \(bigrams == nil ? "none" : "word pairs")\(lex.neural == nil ? "" : " + neural")")
print("full syllables  top-1 \(pct(full1))  top-3 \(pct(full3))")
print("abbreviations   top-1 \(pct(abbr1, of: Double(abbrN)))  top-3 \(pct(abbr3, of: Double(abbrN)))  (\(abbrN) clauses of 2–4 syllables)")
if env["STEPS"] != "0" {
    let allPicks = Double(max(pickFirst + pickRow + pickFar, 1)), ok = Double(max(cases.count - stuck, 1))
    print("first candidate: \(pct(chars - charErrors, of: Double(chars))) of the characters right")
    print("picking step by step: \(String(format: "%.2f", Double(picks) / ok)) picks per clause, \(pct(onePick, of: ok)) done with one pick; picks at first place \(pct(pickFirst, of: allPicks)), in the row of five \(pct(pickRow, of: allPicks)), further down \(pct(pickFar, of: allPicks)); cannot be completed \(pct(stuck))")
    print("keystrokes: \(String(format: "%.2f", Double(keys + picks) / Double(max(chars, 1)))) per character (letters + picks, completed clauses counted in full)")
}
print("first misses:\n  " + misses.joined(separator: "\n  "))
