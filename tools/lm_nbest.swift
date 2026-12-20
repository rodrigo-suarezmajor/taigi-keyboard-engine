// N-best lists for a re-ranking experiment: for every test clause (typed in full syllables, at the start
// of a sentence) the whole-input sentences the search can offer, with their costs, as tab-separated lines:
//   expected <TAB> cost1 <TAB> sentence1 (words joined by spaces) <TAB> cost2 <TAB> sentence2 …
// Same switches as tools/lm_bench.swift (LEXICON, RES, TEST, N); BEAM=n widens the search (default 16).
import Foundation

let env = ProcessInfo.processInfo.environment
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let res = env["RES"].map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("Keyboard/Resources")
let suffix = env["LEXICON"] == "public" ? "-public" : ""
let lex = try! Lexicon(lexiconURL: res.appendingPathComponent("lexicon\(suffix).tsv"),
                       syllablesURL: res.appendingPathComponent("syllables\(suffix).txt"))
let bigrams = Bigrams(url: res.appendingPathComponent("bigrams\(suffix).tsv"))
Lexicon.beamWidth = Int(env["BEAM"] ?? "") ?? 16
Lexicon.everySentence = true
let testFile = env["TEST"] == "spoken" ? "tools/lm_test_spoken.tsv" : env["TEST"] == "spoken2" ? "tools/lm_test_spoken2.tsv" : "tools/lm_test\(suffix).tsv"
var out = ""
var n = 0
let limit = Int(env["N"] ?? "") ?? Int.max
for line in try! String(contentsOf: root.appendingPathComponent(testFile), encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
    let f = line.split(separator: "\t").map(String.init)
    guard f.count == 3, n < limit else { continue }
    n += 1
    let chars = Array(f[0].utf8)
    let input = InputSeq(chars: chars, tone: [UInt8](repeating: 0, count: chars.count), breakBefore: [Bool](repeating: false, count: chars.count + 1))
    let cands = lex.candidates(for: input, bigrams: bigrams, previous: Bigrams.start, wholeOnly: true)
    var row = [f[2]]
    for c in cands.prefix(Lexicon.beamWidth + 4) { row.append(String(c.cost)); row.append(c.words.joined(separator: " ")) }
    out += row.joined(separator: "\t") + "\n"
}
FileHandle.standardOutput.write(out.data(using: .utf8)!)
