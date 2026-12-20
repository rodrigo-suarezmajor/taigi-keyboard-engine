// Command-line demo of the engine: type letters, see what the keyboard would offer.
//
//   make demo                       # a few built-in examples
//   ./build/demo gal guasitaiuanlang
//   CONTEXT=我 ./build/demo ai      # with the text before the cursor
//   NO_LM=1 / NO_NEURAL=1           # without the word-pair / neural model
import Foundation

let env = ProcessInfo.processInfo.environment
let res = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Keyboard/Resources")
let lex = try! Lexicon(lexiconURL: res.appendingPathComponent("lexicon-public.tsv"),
                       syllablesURL: res.appendingPathComponent("syllables-public.txt"))
let bigrams = env["NO_LM"] == nil ? Bigrams(url: res.appendingPathComponent("bigrams-public.tsv")) : nil
if env["NO_NEURAL"] == nil { lex.neural = NeuralLM(url: res.appendingPathComponent("neural-public.bin")) }

let inputs = CommandLine.arguments.count > 1 ? Array(CommandLine.arguments.dropFirst())
    : ["gal", "guaaili", "tsiahpng", "guasitaiuanlang", "tgsk"]
for letters in inputs {
    let e = InputEngine(lexicon: lex)
    e.bigrams = bigrams
    e.context = env["CONTEXT"] ?? ""
    let t0 = Date()
    for ch in letters { e.type(ch) }
    let ms = Date().timeIntervalSince(t0) * 1000 / Double(max(letters.count, 1))
    print("\(letters)  (\(String(format: "%.1f", ms)) ms per keystroke)")
    for c in e.candidates.prefix(8) {
        let covers = c.end == e.composer.letters.count ? "" : "  ← first \(c.end) letters"
        print("  \(c.hanji)  \(c.tailo)\(covers)")
    }
}
