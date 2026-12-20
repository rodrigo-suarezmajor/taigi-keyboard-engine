import Foundation

/// Emoji for the panel, search and candidates. Files (tools/build_emoji.py):
///   emoji.txt       category, Unicode emoji version, emoji (iOS category order)
///   emoji-keys.txt  emoji, English keywords, Chinese keywords (CLDR) — for search
///   emoji-map.txt   Taigi word, emoji … — for emoji candidates (咖哩 → 🍛)
final class EmojiData {
    /// 0 = recents (filled by the panel), 1…8 = categories.
    private(set) var sections: [[String]] = Array(repeating: [], count: 9)
    private var keys: [(emoji: String, en: [Substring], zh: String, enName: [Substring], zhName: String)] = []
    private var map: [String: [String]] = [:]

    init(directory: URL, maxVersion: Double) {
        func lines(_ name: String) -> [Substring] {
            ((try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? "")
                .split(separator: "\n")
        }
        var allowed = Set<String>()
        for line in lines("emoji.txt") {
            let f = line.split(separator: "\t")
            guard f.count == 3, let g = Int(f[0]), g > 0, g < 9, let v = Double(f[1]), v <= maxVersion else { continue }
            sections[g].append(String(f[2]))
            allowed.insert(String(f[2]))
        }
        let allowedPlain = Set(allowed.map(EmojiData.plain))
        for line in lines("emoji-keys.txt") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count >= 3, allowed.contains(String(f[0])) else { continue }
            keys.append((String(f[0]), f[1].split(separator: " "), String(f[2]),
                         f.count > 3 ? f[3].split(separator: " ") : [], f.count > 4 ? String(f[4]) : ""))
        }
        for line in lines("emoji-map.txt") {
            let f = line.split(separator: "\t")
            guard f.count == 2 else { continue }
            // only emoji this iOS can draw (same check as the panel; ignoring the emoji variation selector)
            let es = f[1].split(separator: " ").map(String.init).filter { allowedPlain.contains(EmojiData.plain($0)) }
            if !es.isEmpty { map[String(f[0])] = es }
        }
    }

    static func plain(_ e: String) -> String { e.replacingOccurrences(of: "\u{FE0F}", with: "") }

    /// Newest emoji the running iOS can draw (emoji 16.0 needs iOS 18.4).
    static var systemMaxVersion: Double {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if (v.majorVersion, v.minorVersion) >= (18, 4) { return 16.0 }
        if (v.majorVersion, v.minorVersion) >= (17, 4) { return 15.1 }
        return 15.0
    }

    /// Emoji for a Taigi word (exact match on the word).
    func emoji(for word: String) -> [String] { map[word] ?? [] }

    /// Search: English keywords by prefix ("dog", "pup"), and Chinese keywords containing any of
    /// `hanji` (the Taigi candidates of what was typed, so "kau" → 狗 → 🐶).
    /// Ranked like the system emoji search (狗: 🐕 狗, 🐶 狗臉 …; dog: 🐶 dog face, 🐕 dog …). Each emoji
    /// scores by how it matches: the Taigi word's own emoji (台灣 → 🇹🇼) 16, its name is the word 8,
    /// a keyword is the word 4, its name contains the word 2, a keyword contains it 1. Highest score
    /// first; ties keep the category order (animals before food).
    func search(latin: String, hanji: [String]) -> [String] {
        let q = latin.lowercased().trimmingCharacters(in: .whitespaces)
        let words = q.split(separator: " ")
        let hs = hanji.prefix(3).filter { !$0.isEmpty }
        var score: [String: Int] = [:]
        var order: [String] = []
        func add(_ e: String, _ v: Int) {
            if score[e] == nil { order.append(e) }
            score[e, default: 0] += v
        }
        for h in hanji.prefix(6) {
            for (i, e) in (map[h] ?? []).enumerated() { add(e, 16 - i) }
        }
        for k in keys {
            var v = 0
            let zhWords = k.zh.split(separator: " ")
            for h in hs {
                if k.zhName == h { v += 8 }
                if zhWords.contains(Substring(h)) { v += 4 }
                if k.zhName != h && k.zhName.contains(h) { v += 2 }
                else if h.count > 1 && k.zh.contains(h) && !zhWords.contains(Substring(h)) { v += 1 }
            }
            if !words.isEmpty {
                let name = k.enName.joined(separator: " ")
                if name == q { v += 8 }
                if words.allSatisfy({ w in k.en.contains { $0 == w } }) { v += 4 }
                if name != q && words.allSatisfy({ w in k.enName.contains { $0.hasPrefix(w) } }) { v += 2 }
                else if words.allSatisfy({ w in k.en.contains { $0.hasPrefix(w) } }) { v += 1 }
            }
            if v > 0 { add(k.emoji, v) }
        }
        let out = order.enumerated().sorted { (score[$0.element]!, -$0.offset) > (score[$1.element]!, -$1.offset) }.map(\.element)
        return Array(out.prefix(120))
    }
}

/// Next-word suggestions when nothing is being typed (nextwords.txt, tools/build_nextwords.py).
final class Predictor {
    private var next: [String: [String]] = [:]

    init(url: URL) {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 2 else { continue }
            next[String(f[0])] = f[1].split(separator: " ").map(String.init)
        }
    }

    /// Words likely to follow the text before the cursor: the longest known word it ends with
    /// (up to 5 characters), or sentence-initial words after punctuation or at the start.
    func predictions(after context: String) -> [String] {
        let chars = Array(context)
        guard let last = chars.last else { return next[""] ?? [] }
        if "。？！?!\n".contains(last) { return next[""] ?? [] }
        for k in stride(from: min(5, chars.count), through: 1, by: -1) {
            if let words = next[String(chars[(chars.count - k)...])] { return words }
        }
        return []
    }
}
