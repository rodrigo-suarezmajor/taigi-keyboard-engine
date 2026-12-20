// Failure analysis: sorts the clauses whose first candidate is wrong by cause.
// Same test sets and switches as tools/lm_bench.swift (LEXICON, RES, TEST, N). Build it the same way:
//   cp tools/lm_failures.swift /tmp/f/main.swift && cp Keyboard/Engine/*.swift /tmp/f/ && swiftc -O -o /tmp/f/fail /tmp/f/*.swift
//
// Causes, for clauses typed in full syllables without tones:
//   missing     the clause cannot be produced at all (a word or its reading is not in the lexicon)
//   split       the first candidate divides the letters into other syllables than the expected clause
//   tone        same syllables, other tones: a different word that only sounds alike without tones
//   same sound  same syllables and tones: a homophone, or another way to write the same word
import Foundation

let env = ProcessInfo.processInfo.environment
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let res = env["RES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("Keyboard/Resources")
let suffix = env["LEXICON"] == "public" ? "-public" : ""
let lex = try! Lexicon(lexiconURL: res.appendingPathComponent("lexicon\(suffix).tsv"),
                       syllablesURL: res.appendingPathComponent("syllables\(suffix).txt"))
let bigrams = env["NO_LM"] == nil ? Bigrams(url: res.appendingPathComponent("bigrams\(suffix).tsv")) : nil
let testFile = env["TEST"] == "spoken" ? "tools/lm_test_spoken.tsv" : env["TEST"] == "spoken2" ? "tools/lm_test_spoken2.tsv" : "tools/lm_test\(suffix).tsv"
if env["NO_END"] != nil { Lexicon.endBonus = false }
var cases: [(full: String, hanji: String)] = []
for line in try! String(contentsOf: root.appendingPathComponent(testFile), encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
    let f = line.split(separator: "\t").map(String.init)
    if f.count == 3 { cases.append((f[0], f[2])) }
}
cases = Array(cases.prefix(Int(env["N"] ?? "") ?? Int.max))

func syllables(_ tailo: String) -> [String] {
    tailo.lowercased().split(whereSeparator: { $0 == "-" || $0 == " " }).map(String.init)
}
func toneless(_ s: String) -> String {
    var out = ""
    for u in s.decomposedStringWithCanonicalMapping.unicodeScalars {
        if u.value == 0x0358 { out += "o"; continue }               // o͘ = oo
        if (0x0300...0x036F).contains(u.value) || ("0"..."9").contains(Character(u)) { continue }
        out.unicodeScalars.append(u)
    }
    return out
}
func engine() -> InputEngine {
    let e = InputEngine(lexicon: lex)
    e.bigrams = bigrams
    e.defaults = UserDefaults(suiteName: "lm-fail-\(ProcessInfo.processInfo.processIdentifier)")!
    e.forgetLearned()
    e.context = "\n"
    return e
}

var total = 0, right = 0
var cause: [String: Int] = [:], rankOf: [String: Int] = [:], pairs: [String: Int] = [:], pairCause: [String: String] = [:]
var byLength: [Int: (n: Int, ok: Int)] = [:], wrongChars: [Int: Int] = [:], samples: [String: [String]] = [:]
var singleWordFix = 0, picksNeeded: [Int: Int] = [:]
for c in cases {
    total += 1
    let target = Array(c.hanji)
    let e = engine()
    for ch in c.full { e.type(ch) }
    let n0 = e.composer.letters.count
    let whole = e.candidates.filter { $0.end == n0 && !$0.isWord }
    let got = whole.first
    let len = min(target.count, 9)
    byLength[len, default: (0, 0)].n += 1
    if got?.hanji == c.hanji { right += 1; byLength[len]!.ok += 1; continue }
    if let r = whole.firstIndex(where: { $0.hanji == c.hanji }) {
        rankOf[r < 3 ? "2nd or 3rd" : r < 5 ? "4th or 5th" : "further down the list", default: 0] += 1
    } else { rankOf["only by picking parts", default: 0] += 1 }
    // the expected clause, picked piece by piece: its readings, and whether it can be typed at all
    var done = 0, expected: [String] = [], picks = 0, failed = false
    while done < target.count, e.isComposing {
        let rest = String(target[done...])
        guard let best = e.candidates.filter({ !$0.isWord && rest.hasPrefix($0.hanji) }).max(by: { $0.hanji.count < $1.hanji.count }) else { failed = true; break }
        expected += syllables(best.tailo); picks += 1
        _ = e.choose(best); done += best.hanji.count
    }
    let gotS = syllables(got?.tailo ?? "")
    let why: String
    if failed || done < target.count { why = "missing" }
    else if gotS.map(toneless) != expected.map(toneless) { why = "split" }
    else if gotS != expected { why = "tone" }
    else { why = "same sound" }
    cause[why, default: 0] += 1
    if why != "missing" { picksNeeded[min(picks, 4), default: 0] += 1 }
    if samples[why, default: []].count < 14 { samples[why, default: []].append("\(c.full): \(got?.hanji ?? "-") ≠ \(c.hanji)") }
    // which characters differ (clauses of equal length: one character per syllable)
    let g = Array(got?.hanji ?? "")
    if why != "missing", g.count == target.count {
        var i = 0, runs = 0, bad = 0
        while i < g.count {
            if g[i] == target[i] { i += 1; continue }
            var j = i
            while j < g.count, g[j] != target[j] { j += 1 }
            let k = "\(String(g[i..<j])) → \(String(target[i..<j]))"
            pairs[k, default: 0] += 1; pairCause[k] = why
            runs += 1; bad += j - i; i = j
        }
        wrongChars[min(bad, 4), default: 0] += 1
        if runs == 1 { singleWordFix += 1 }
    }
}
func pct(_ x: Int, _ of: Int) -> String { String(format: "%.1f%%", Double(x) / Double(max(of, 1)) * 100) }
let wrong = total - right
print("\(testFile): \(total) clauses, first candidate right \(pct(right, total)), wrong \(wrong)")
print("\ncause of the wrong ones")
for (k, v) in cause.sorted(by: { $0.value > $1.value }) { print("  \(k.padding(toLength: 11, withPad: " ", startingAt: 0)) \(v)  \(pct(v, wrong))  (\(pct(v, total)) of all clauses)") }
print("\nwhere the right clause was")
for (k, v) in rankOf.sorted(by: { $0.value > $1.value }) { print("  \(k.padding(toLength: 22, withPad: " ", startingAt: 0)) \(v)  \(pct(v, wrong))") }
print("\nwrong characters per wrong clause (same length only)")
for k in wrongChars.keys.sorted() { print("  \(k == 4 ? "4+" : "\(k)")  \(wrongChars[k]!)  \(pct(wrongChars[k]!, wrong))") }
print("  one place wrong (one word to fix): \(singleWordFix)  \(pct(singleWordFix, wrong))")
print("\naccuracy by clause length (characters)")
for k in byLength.keys.sorted() { print("  \(k == 9 ? "9+" : "\(k)")  \(pct(byLength[k]!.ok, byLength[k]!.n))  of \(byLength[k]!.n)") }
print("\nmost frequent confusions (got → expected)")
for (k, v) in pairs.sorted(by: { $0.value > $1.value }).prefix(40) { print("  \(v)\t\(k)\t\(pairCause[k] ?? "")") }
let top20 = pairs.sorted(by: { $0.value > $1.value }).prefix(20).reduce(0) { $0 + $1.value }
print("  the 20 most frequent confusions account for \(top20) of \(pairs.values.reduce(0, +)) wrong places")
for k in ["missing", "split", "tone", "same sound"] { print("\nexamples: \(k)\n  " + (samples[k] ?? []).joined(separator: "\n  ")) }
