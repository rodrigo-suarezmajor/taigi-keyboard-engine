import Foundation
import Accelerate

/// A small character-level LSTM language model over Taigi Hanji (trained by tools/nn_lm.py, packed by
/// tools/nn_export.py into neural.bin). The search offers its best sentences by word costs and word
/// pairs; this model then says how likely each whole sentence is, which decides between readings the
/// word pairs cannot tell apart (see Lexicon.candidates).
///
/// One step is a few small matrix products (Accelerate). Sentences offered for one input share their
/// beginnings, and so do the sentences of the next keystroke, so the state after every beginning is
/// kept and each new character costs one step.
final class NeuralLM {
    private let vocab: Int, emb: Int, hid: Int
    private var index: [Character: Int32] = [:]
    private let embW: [Float], wx: [Float], wh: [Float], bias: [Float], outW: [Float], outB: [Float]
    private static let bos: Int32 = 1, eos: Int32 = 2, unk: Int32 = 3

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 20,
              data.prefix(4) == Data("TGNN".utf8) else { return nil }
        var at = 4
        func u32() -> Int { defer { at += 4 }; return Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self) }) }
        guard u32() == 1 else { return nil }
        let v = u32(), e = u32(), h = u32()
        let need = 20 + (v - 4) * 4 + (v + 4 * h) * 4 + v * e + 4 * h * e + (4 * h) * 4 + 4 * h * h + 4 * h * 4 + v * 4 + v * h + v * 4
        guard v > 4, e > 0, h > 0, data.count >= need else { return nil }
        vocab = v; emb = e; hid = h
        for i in 0..<(v - 4) {
            if let s = Unicode.Scalar(UInt32(u32())) { index[Character(s)] = Int32(i + 4) }
        }
        func floats(_ n: Int) -> [Float] {
            defer { at += n * 4 }
            return data.withUnsafeBytes { raw in (0..<n).map { raw.loadUnaligned(fromByteOffset: at + $0 * 4, as: Float.self) } }
        }
        // rows of 8-bit numbers with one scale each, widened to floats once (about 6 MB in memory)
        func matrix(_ rows: Int, _ cols: Int) -> [Float] {
            let scale = floats(rows)
            var out = [Float](repeating: 0, count: rows * cols)
            data.withUnsafeBytes { raw in
                let p = raw.baseAddress!.advanced(by: at).assumingMemoryBound(to: Int8.self)
                vDSP_vflt8(p, 1, &out, 1, vDSP_Length(rows * cols))
            }
            for r in 0..<rows {
                var s = scale[r]
                out.withUnsafeMutableBufferPointer { b in vDSP_vsmul(b.baseAddress! + r * cols, 1, &s, b.baseAddress! + r * cols, 1, vDSP_Length(cols)) }
            }
            at += rows * cols
            return out
        }
        embW = matrix(v, e)
        wx = matrix(4 * h, e)
        wh = matrix(4 * h, h)
        bias = floats(4 * h)
        outW = matrix(v, h)
        outB = floats(v)
    }

    private struct State { var h: [Float]; var c: [Float] }
    private var states: [[Int32]: State] = [:]
    private var logProbs: [[Int32]: [Float]] = [:]

    private func tokens(_ text: String) -> [Int32] { text.map { index[$0] ?? NeuralLM.unk } }

    private func step(_ s: State, _ token: Int32) -> State {
        let n = 4 * hid
        var gates = bias
        var tmp = [Float](repeating: 0, count: n)
        embW.withUnsafeBufferPointer { e in
            vDSP_mmul(wx, 1, e.baseAddress! + Int(token) * emb, 1, &tmp, 1, vDSP_Length(n), 1, vDSP_Length(emb))
        }
        vDSP_vadd(gates, 1, tmp, 1, &gates, 1, vDSP_Length(n))
        vDSP_mmul(wh, 1, s.h, 1, &tmp, 1, vDSP_Length(n), 1, vDSP_Length(hid))
        vDSP_vadd(gates, 1, tmp, 1, &gates, 1, vDSP_Length(n))
        // gates in the order input, forget, cell, output (as MLX's LSTM)
        func sigmoid(_ from: Int) -> [Float] {
            var x = Array(gates[from..<from + hid]), count = Int32(hid), one: Float = 1
            vDSP_vneg(x, 1, &x, 1, vDSP_Length(hid))
            vvexpf(&x, x, &count)
            vDSP_vsadd(x, 1, &one, &x, 1, vDSP_Length(hid))
            vvrecf(&x, x, &count)
            return x
        }
        func tanh(_ x: [Float]) -> [Float] { var y = x, count = Int32(x.count); vvtanhf(&y, x, &count); return y }
        let i = sigmoid(0), f = sigmoid(hid), g = tanh(Array(gates[2 * hid..<3 * hid])), o = sigmoid(3 * hid)
        var c = [Float](repeating: 0, count: hid), ig = c, h = c
        vDSP_vmul(f, 1, s.c, 1, &c, 1, vDSP_Length(hid))
        vDSP_vmul(i, 1, g, 1, &ig, 1, vDSP_Length(hid))
        vDSP_vadd(c, 1, ig, 1, &c, 1, vDSP_Length(hid))
        vDSP_vmul(o, 1, tanh(c), 1, &h, 1, vDSP_Length(hid))
        return State(h: h, c: c)
    }

    /// The state after BOS and these characters.
    private func state(_ prefix: ArraySlice<Int32>) -> State {
        let key = Array(prefix)
        if let s = states[key] { return s }
        let zero = State(h: [Float](repeating: 0, count: hid), c: [Float](repeating: 0, count: hid))
        let s = prefix.isEmpty ? step(zero, NeuralLM.bos) : step(state(prefix.dropLast()), prefix.last!)
        if states.count > 1500 { states.removeAll(keepingCapacity: true) }
        states[key] = s
        return s
    }

    /// Log-probabilities of every next character after BOS and these characters.
    private func next(_ prefix: ArraySlice<Int32>) -> [Float] {
        let key = Array(prefix)
        if let l = logProbs[key] { return l }
        var logits = outB
        var tmp = [Float](repeating: 0, count: vocab)
        vDSP_mmul(outW, 1, state(prefix).h, 1, &tmp, 1, vDSP_Length(vocab), 1, vDSP_Length(hid))
        vDSP_vadd(logits, 1, tmp, 1, &logits, 1, vDSP_Length(vocab))
        var top: Float = 0
        vDSP_maxv(logits, 1, &top, vDSP_Length(vocab))
        var shift = -top
        vDSP_vsadd(logits, 1, &shift, &tmp, 1, vDSP_Length(vocab))
        var count = Int32(vocab)
        vvexpf(&tmp, tmp, &count)
        var sum: Float = 0
        vDSP_sve(tmp, 1, &sum, vDSP_Length(vocab))
        var norm = -(top + log(sum))
        vDSP_vsadd(logits, 1, &norm, &logits, 1, vDSP_Length(vocab))
        if logProbs.count > 96 { logProbs.removeAll(keepingCapacity: true) }
        logProbs[key] = logits
        return logits
    }

    /// How unlikely `text` is after `context` (the Hanji before it in the same clause), in nats: the
    /// negative log-probability of its characters, and of the clause ending there when `ends`.
    func cost(of text: String, after context: String = "", ends: Bool = true) -> Float {
        let all = tokens(context) + tokens(text)
        let start = all.count - text.count
        var total: Float = 0
        for i in start..<all.count { total -= next(all[..<i])[Int(all[i])] }
        if ends { total -= next(all[...])[Int(NeuralLM.eos)] }
        return total
    }
}
