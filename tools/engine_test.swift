// Engine check on the Mac (no simulator needed):
//   swiftc -O -o /tmp/engine_test Keyboard/Engine/*.swift tools/engine_test.swift && /tmp/engine_test
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let res = root.appendingPathComponent("Keyboard/Resources")
// LEXICON=public tests the open-data lexicon (lexicon-public.tsv), the one in this repository
let suffix = ProcessInfo.processInfo.environment["LEXICON"] == "public" ? "-public" : ""
let t0 = Date()
let lex = try! Lexicon(lexiconURL: res.appendingPathComponent("lexicon\(suffix).tsv"), syllablesURL: res.appendingPathComponent("syllables\(suffix).txt"))
print("load \(lex.entryCount) entries in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")

var failures = 0
func check(_ ok: Bool, _ msg: String) {
    print(ok ? "ok   " : "FAIL ", msg)
    if !ok { failures += 1 }
}

func run(_ keys: String, show: Int = 8) -> InputEngine {
    let e = InputEngine(lexicon: lex)
    let t = Date()
    for ch in keys {
        if ch == "-" { e.hyphen() } else if let d = ch.wholeNumberValue { e.tone(d) } else { e.type(ch) }
    }
    let ms = Int(Date().timeIntervalSince(t) * 1000)
    print("\(keys) -> \(e.display)  [\(ms) ms total]  " + e.candidates.prefix(show).map { "\($0.hanji)(\($0.tailo))" }.joined(separator: " "))
    return e
}

check(run("gal").candidates.first?.hanji == "我愛你", "g a l -> 我愛你 first")
check(run("guaaili").candidates.first?.hanji == "我愛你", "guaaili -> 我愛你 first")
check(run("guaali").candidates.first?.hanji == "我愛你", "guaali -> 我愛你 first")
check(run("tsiah").candidates.contains { $0.hanji == "食" }, "tsiah -> 食")
check(run("tsiah8").display == "tsia̍h", "tsiah + 8 -> tsia̍h")
check(run("tsiah8").candidates.first?.hanji == "食", "tsia̍h -> 食 first")
check(run("gua2").display == "guá", "gua + 2 -> guá")
check(run("guaai3").display == "guaài", "guaai + 3 -> guaài")
check(run("ho2").display == "hó", "ho + 2 -> hó")
check(run("kiu5").display == "kiû", "kiu + 5 -> kiû")
check(run("kui3").display == "kuì", "kui + 3 -> kuì")
check(run("ng5").display == "n̂g", "ng + 5 -> n̂g")
check(run("hm7").display == "hm̄", "hm + 7 -> hm̄")
check(run("too5").display == "tôo", "too + 5 -> tôo")
check(run("tsia2tsia2").display == "tsiátsiá", "two syllables marked separately")
check(run("ma2siong7").candidates.first?.hanji == "馬上", "má-siōng -> 馬上")
check(run("ms").candidates.contains { $0.hanji == "馬上" }, "m s -> 馬上")
check(run("gau5-tsa2").display == "gâu-tsá", "gâu-tsá with hyphen")
check(run("tsitsiah").candidates.count > 0, "tsitsiah has candidates")
_ = run("lihoo")
_ = run("taiuan")
_ = run("tgsk")
_ = run("guasitaiuanlang")
_ = run("kinatsitsiahpngbe")

// tone letters (z=2 f=3 x=5 v=7 q=8), typed through key() like the keyboard does
func keys(_ k: String, words: Set<String> = []) -> InputEngine {
    let e = InputEngine(lexicon: lex)
    e.wordLookup = { w in words.contains(w.lowercased()) }
    for ch in k { if ch == "-" { e.hyphen() } else { e.key(ch) } }
    print("\(k) -> \(e.display)  " + e.candidates.prefix(5).map { "\($0.hanji)(\($0.tailo))" }.joined(separator: " "))
    return e
}
check(keys("tsiahq").display == "tsia̍h", "tsiah q -> tsia̍h")
check(keys("guaz").display == "guá", "gua z -> guá")
check(keys("gauz-tsaz").display == "gáu-tsá", "z on both syllables")
check(keys("gaux-tsaz").display == "gâu-tsá", "gau x - tsa z -> gâu-tsá")
check(keys("kiux").display == "kiû", "kiu x -> kiû")
check(keys("mad").display == "mā", "ma d -> mā")
check(keys("tsitf").display == "tsìt", "f -> grave")
check(keys("guazaifliz").display == "guáàilí" && keys("guazaifliz").candidates.first?.hanji == "我愛你", "guá ài lí via tone letters -> 我愛你")
check(keys("q").display == "q", "q with nothing typed is a letter")
let box = keys("box", words: ["box"])
check(box.display == "bô" && !box.candidates.contains { $0.isWord && $0.tailo == "英文" }, "box with tone letters = bô: full Taigi, no English")
check(!keys("gua", words: ["gua"]).candidates.contains { $0.isWord && $0.tailo == "英文" }, "gua: full Taigi (我), no English")
check(keys("home", words: ["home"]).candidates.firstIndex { $0.hanji == "home" } == 4, "home: full Taigi, English 5th")
check(run("tma").candidates.allSatisfy { $0.isWord || $0.hanji.range(of: "[A-Za-zÀ-ɏ]", options: .regularExpression) == nil }, "t ma: no Hàn-lô (Hanji + romanization) candidates")
check(keys("hello", words: ["hello"]).candidates.first?.hanji == "hello", "hello: English word first")
let gal = keys("gal", words: ["gal"])
check(gal.candidates.first?.hanji == "我愛你" && gal.candidates.firstIndex { $0.isWord } == 4, "gal: 我愛你 first, English 5th (as iOS Pinyin: box)")
check(gal.markedDisplay == "g a l", "gal shown as g a l")
check(keys("guaaili").markedDisplay == "gua ai li", "guaaili shown as gua ai li")
check(keys("be", words: ["be"]).candidates.allSatisfy { !$0.isWord }, "be: 2 letters, no English")
check(keys("love", words: ["love"]).candidates.first?.hanji == "love", "love: English first")
check(run("pintuann").candidates.first?.hanji == "貧惰", "pin tuann: 貧惰 first (推薦用字, also in the public lexicon)")
check(run("is").candidates.prefix(5).contains { $0.hanji == "伊是" }, "i s: 伊是 among the first five (corpus word pair, like Pinyin's 他是 for ts)")
check(run("ls").candidates.prefix(3).contains { $0.hanji == "你是" }, "l s: 你是 among the first three")
// learning on the phone: a picked sentence ranks higher next time (its words and word pairs)
do {
    let l = InputEngine(lexicon: lex); l.forgetLearned()
    for _ in 0..<2 {
        let e = InputEngine(lexicon: lex)
        for ch in "guasi" { e.type(ch) }
        if let c = e.candidates.first(where: { $0.hanji == "我死" }) { _ = e.choose(c) }
    }
    let after = InputEngine(lexicon: lex)
    for ch in "guasi" { after.type(ch) }
    check(after.candidates.first?.hanji == "我死", "picked twice, 我死 comes first for gua si")
    after.forgetLearned()
    // a pair with the word already in the text: after 我, pick 四 for "si" twice
    let bg = Bigrams(url: res.appendingPathComponent("bigrams\(suffix).tsv"))
    func afterGua() -> InputEngine {
        let e = InputEngine(lexicon: lex); e.bigrams = bg; e.context = "我"
        for ch in "si" { e.type(ch) }
        return e
    }
    let before = afterGua().candidates.prefix(3).map(\.hanji)
    for _ in 0..<2 { let e = afterGua(); if let c = e.candidates.first(where: { $0.hanji == "四" }) { _ = e.choose(c) } }
    if suffix.isEmpty {   // the open-data lexicon has no 四 sì
        check(afterGua().candidates.first?.hanji == "四", "after 我, picked twice: 四 comes first for si (was \(before))")
    }
    afterGua().forgetLearned()
}
// like Zhuyin / Pinyin: the sentence, then its first words, then the first word's alternatives
let sent = run("isiunnpintuann").candidates.prefix(4).map(\.hanji)
check(sent.count == 4 && sent[1] == "伊想" && sent[2] == "伊" && !sent.contains("遊賞"), "i siunn pin tuann: sentence, 伊想, 伊 (no 遊賞 reading i as iû)")
let glk = run("gualaikiann").candidates.prefix(10).map(\.hanji)
check(glk.first == "我來行" && glk.contains("我來"), "gua lai kiann: 我來行 first, 我來 among the first ten")
check(run("ispt").candidates.prefix(4).allSatisfy { $0.hanji.count >= 2 }, "ispt (abbreviations): longest words first")
// long abbreviations like Pinyin: one sentence, then a chunk and options for the first syllables
let longAbbr = run("hksbtklnjl").candidates
check(longAbbr.prefix(4).filter { $0.end == 10 }.count == 1, "h k s b t k l n j l: one full sentence, then pieces")
check(longAbbr.prefix(12).contains { $0.end == 3 && $0.hanji.count == 3 }, "h k s b t k l n j l: options for the first three letters")
// delete right after a pick takes it back (iOS Pinyin)
do {
    let e = InputEngine(lexicon: lex)
    for ch in "guaaili" { e.type(ch) }
    if let c = e.candidates.first(where: { $0.hanji == "我" }) { _ = e.choose(c) }
    let back = e.undoPick()
    check(back == "我" && e.display == "guaaili" && e.undoPick() == nil, "undo pick: 我 back to guaaili, once")
    e.forgetLearned()
}
// swapped letters (iOS Pinyin reads zhognguo as 中国)
check(run("kmasia").candidates.first?.hanji == "感謝", "k m a sia (swapped kam): 感謝 first")
// … also in the middle of a sentence, kept while typing goes on (iOS Pinyin: jintaintianqi → 今天天气)
check(run("guabehkihtaipak").candidates.first?.hanji.hasPrefix("我欲去") == true, "gua beh kih tai pak (swapped khi): 我欲去… first")
check(run("guaali").candidates.first?.hanji == "我愛你", "gua a li: no swap to gua lai")
// letters that are not Tâi-lô are no dead end (iOS Pinyin: uwo still gets candidates)
check(run("wgua").candidates.first?.hanji == "w我", "w gua: w我 first")
// a complete syllable is read as typed before any shortened reading (Pinyin: wan gives 玩 萬 晚, not w a n)
do {
    let c = run("khue").candidates
    check(c.first?.short == 0 && c.first?.hanji.count == 1, "khue: a single khue character first, not k hue (教會)")
    let firstShort = c.firstIndex { $0.short > 0 } ?? 0
    check(firstShort >= 3 && c.prefix(firstShort).allSatisfy { $0.short == 0 }, "khue: shortened readings only after the ones as typed")
    check(c.prefix(20).contains { $0.hanji == "教會" || $0.hanji == "機會" }, "khue: k hue words still offered")
    let t = run("thau").candidates
    check(t.prefix(5).allSatisfy { $0.hanji.count == 1 }, "thau: five thau characters before t hau words")
    check(run("gal").candidates.first?.hanji == "我愛你", "g a l: still 我愛你")
}
check(run("qwx").candidates.contains { $0.hanji == "qwx" && $0.isWord }, "q w x: the letters as typed are offered")
// a word the text already uses comes first next time
do {
    var tried = false
    for keys in ["sinsenn", "kisu", "tsusi", "kangtiann", "tsingsin", "sitsit"] {
        let two = run(keys).candidates.filter { !$0.isWord && $0.end == keys.count && $0.hanji.count == 2 && $0.parts.count <= 1 }
        guard two.count >= 2, two[1].cost - two[0].cost < InputEngine.recentBonus else { continue }
        let e = InputEngine(lexicon: lex)
        e.context = "昨昏" + two[1].hanji + "有來，"
        for ch in keys { e.type(ch) }
        check(e.candidates.first?.hanji == two[1].hanji, "\(keys): \(two[1].hanji) first after the text used it (was second to \(two[0].hanji))")
        tried = true
        break
    }
    check(tried, "recency: a test input with two close two-character words")
}
// o / oo mixed up
check(run("toosia").candidates.prefix(3).contains { $0.hanji == "多謝" }, "too sia: 多謝 (to-siā) in the first three")
// few long candidates before the single characters
do {
    let c = run("gbkhi").candidates.filter { !$0.isWord }
    check((c.firstIndex { $0.hanji == "我" } ?? 99) <= 10, "g b khi: 我 within the first ten")
}
// POJ spellings: ch/chh always; oa oe eng ek second to the Tâi-lô reading of the same letters
check(run("chiahpng").candidates.first?.hanji == "食飯", "POJ chiah png: 食飯 first")
check(run("chhiu").candidates.first?.hanji == run("tshiu").candidates.first?.hanji, "POJ chhiu = tshiu")
check(run("goabehkhi").candidates.prefix(2).contains { $0.hanji == "我欲去" }, "POJ goa beh khi: 我欲去 in the first two")
check(run("hoe").candidates.first?.tailo.hasPrefix("hó") == true, "ho e stays Tâi-lô (hó …) first, not POJ hoe = hue")
check(run("pengiu").candidates.prefix(3).contains { $0.hanji == "朋友" }, "POJ peng iu: 朋友 in the first three")
// emoji candidates, search and next-word predictions
let emoji = EmojiData(directory: res, maxVersion: 16.0)
let ke = InputEngine(lexicon: lex)
ke.emojiData = emoji
for ch in "kau" { ke.key(ch) }
print("kau -> " + ke.candidates.prefix(5).map(\.hanji).joined(separator: " "))
check(ke.candidates.prefix(3).contains { $0.hanji == "🐕" || $0.hanji == "🐶" }, "kau: dog emoji after 狗")
check(emoji.search(latin: "dog", hanji: []).contains("🐶"), "search dog -> 🐶")
check(emoji.search(latin: "", hanji: ["咖哩"]).contains("🍛"), "search 咖哩 -> 🍛")
let pred = Predictor(url: res.appendingPathComponent("nextwords.txt"))
print("after 欲: \(pred.predictions(after: "我欲").prefix(5))  start: \(pred.predictions(after: "").prefix(5))")
check(pred.predictions(after: "我欲").contains("去"), "prediction after 欲 includes 去")
check(!pred.predictions(after: "好。").isEmpty, "predictions after 。")
// sentence + its likely next word, second (Pinyin: 我今天要去 → 我今天要去看)
let ext = InputEngine(lexicon: lex)
ext.predictor = pred
for ch in "guabeh" { ext.type(ch) }
print("guabeh with predictor: " + ext.candidates.prefix(4).map { "\($0.hanji)(\($0.tailo))" }.joined(separator: " "))
check(ext.candidates.count > 1 && ext.candidates[1].hanji.hasPrefix(ext.candidates[0].hanji) && ext.candidates[1].hanji.count > ext.candidates[0].hanji.count, "gua beh: second candidate continues the sentence")
let extAbbr = InputEngine(lexicon: lex)
extAbbr.predictor = pred
for ch in "gb" { extAbbr.type(ch) }
check(!(extAbbr.candidates.count > 1 && extAbbr.candidates[1].tailo.hasSuffix("…")), "g b (abbreviated): no continuation")
check(Tone.apply(8, to: "tsiah") == "tsia̍h", "apply 8")
print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
