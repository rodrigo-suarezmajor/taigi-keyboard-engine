import Foundation

/// Word-pair model (tools/build_lm.py): how much more likely a word is right after another one.
/// Memory-mapped `prev<TAB>next<TAB>adj` lines, sorted by the UTF-8 bytes of "prev<TAB>next";
/// `adj` is a bonus (negative) on the lexicon's cost scale. "<s>" is the start of a clause.
final class Bigrams {
    static let start: [UInt8] = Array("<s>".utf8)

    private let data: Data
    private var lineStarts: [Int32] = []

    init?(url: URL) {
        guard let d = try? Data(contentsOf: url, options: .alwaysMapped), !d.isEmpty else { return nil }
        data = d
        var starts: [Int32] = []
        starts.reserveCapacity(80_000)
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let p = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i < p.count {
                starts.append(Int32(i))
                while i < p.count && p[i] != 10 { i += 1 }
                i += 1
            }
        }
        lineStarts = starts
    }

    /// Compares line `i`'s "prev<TAB>next" with `key` (also "prev<TAB>next", or "prev<TAB>" when
    /// `prefixOnly`: then a line starting with it counts as equal).
    private func compare(_ i: Int, _ key: [UInt8], prefixOnly: Bool, _ p: UnsafePointer<UInt8>, _ n: Int) -> Int {
        var a = Int(lineStarts[i])
        var tabs = 0
        var k = 0
        while true {
            let lineEnd = a >= n || p[a] == 10 || (p[a] == 9 && tabs == 1)
            if k == key.count { return prefixOnly || lineEnd ? 0 : 1 }
            if lineEnd { return -1 }
            let c = p[a]
            if c != key[k] { return c < key[k] ? -1 : 1 }
            if c == 9 { tabs += 1 }
            a += 1; k += 1
        }
    }

    private func find(_ key: [UInt8], prefixOnly: Bool) -> Int? {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int? in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            var lo = 0, hi = lineStarts.count - 1
            while lo <= hi {
                let mid = (lo + hi) / 2
                let c = compare(mid, key, prefixOnly: prefixOnly, p, raw.count)
                if c == 0 { return mid }
                if c < 0 { lo = mid + 1 } else { hi = mid - 1 }
            }
            return nil
        }
    }

    /// All stored words that follow `prev`, with their bonus (one range of the sorted file).
    func followers(_ prev: [UInt8]) -> [[UInt8]: Int] {
        if prev.isEmpty { return [:] }
        let key = prev + [9]
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [[UInt8]: Int] in
            let p = raw.bindMemory(to: UInt8.self).baseAddress!
            let n = raw.count
            var lo = 0, hi = lineStarts.count - 1
            while lo <= hi {                       // first line >= key
                let mid = (lo + hi) / 2
                if compare(mid, key, prefixOnly: true, p, n) < 0 { lo = mid + 1 } else { hi = mid - 1 }
            }
            var out: [[UInt8]: Int] = [:]
            var i = lo
            while i < lineStarts.count, compare(i, key, prefixOnly: true, p, n) == 0 {
                var a = Int(lineStarts[i]) + key.count
                let s = a
                while a < n, p[a] != 9 { a += 1 }
                let next = Array(UnsafeBufferPointer(start: p + s, count: a - s))
                a += 1
                var neg = false, v = 0
                if a < n, p[a] == 45 { neg = true; a += 1 }
                while a < n, p[a] >= 48, p[a] <= 57 { v = v * 10 + Int(p[a] - 48); a += 1 }
                out[next] = neg ? -v : v
                i += 1
            }
            return out
        }
    }

    /// Bonus for `next` right after `prev` (UTF-8 bytes), 0 when the pair is not stored.
    func adj(_ prev: [UInt8], _ next: [UInt8]) -> Int {
        if prev.isEmpty || next.isEmpty { return 0 }
        guard let i = find(prev + [9] + next, prefixOnly: false) else { return 0 }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
            let p = raw.bindMemory(to: UInt8.self)
            var a = Int(lineStarts[i]), tabs = 0
            while tabs < 2 { if p[a] == 9 { tabs += 1 }; a += 1 }
            var neg = false, v = 0
            if p[a] == 45 { neg = true; a += 1 }
            while a < p.count, p[a] >= 48, p[a] <= 57 { v = v * 10 + Int(p[a] - 48); a += 1 }
            return neg ? -v : v
        }
    }

    /// The word the text before the cursor ends with, as the model knows it: the longest known
    /// ending of up to four characters; "<s>" after punctuation, a line break or at the start;
    /// empty (no context) when the text ends in something the model does not know.
    func previousWord(_ context: String) -> [UInt8] {
        let chars = Array(context.suffix(4))
        guard let last = chars.last else { return Bigrams.start }
        if last.isPunctuation || last.isWhitespace || last.isNewline { return Bigrams.start }
        for k in stride(from: chars.count, through: 1, by: -1) {
            let w = Array(String(chars[(chars.count - k)...]).utf8)
            if find(w + [9], prefixOnly: true) != nil { return w }
        }
        return []
    }

    /// The word before the one the text ends with (for the two-word contexts), found the same way.
    func wordBefore(_ context: String, previous: [UInt8]) -> [UInt8] {
        guard !previous.isEmpty, previous != Bigrams.start else { return [] }
        let n = String(decoding: previous, as: UTF8.self).count
        guard context.count >= n else { return [] }
        return previousWord(String(context.dropLast(n)))
    }
}
