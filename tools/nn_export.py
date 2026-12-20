"""Packs a model trained by tools/nn_lm.py (one LSTM layer) into Keyboard/Resources/neural.bin for the
keyboard (Keyboard/Engine/NeuralLM.swift): 8-bit weights with one scale per row, biases as floats.

  python tools/nn_export.py model.npz [out.bin]

Layout (little-endian): "TGNN" u32 version=1, u32 vocab, u32 emb, u32 hidden, vocab-4 × u32 code points,
then emb (vocab×emb), Wx (4·hidden×emb), Wh (4·hidden×hidden), bias (4·hidden floats),
out (vocab×hidden), out bias (vocab floats). A matrix is rows × f32 scale, then rows×cols × i8.
"""
import sys, json, os, struct
import numpy as np

src = sys.argv[1]
dst = sys.argv[2] if len(sys.argv) > 2 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Keyboard", "Resources", "neural.bin")
d = dict(np.load(src))
chars = json.load(open(src + ".vocab.json", encoding="utf-8"))
assert "rnn.1.Wx" not in d, "one LSTM layer only"
V, E = d["emb.weight"].shape
H = d["rnn.0.Wh"].shape[1]
assert V == len(chars) + 4


def matrix(a):
    a = a.astype(np.float32)
    scale = np.abs(a).max(axis=1) / 127.0
    scale[scale == 0] = 1.0
    q = np.clip(np.rint(a / scale[:, None]), -127, 127).astype(np.int8)
    return scale.astype("<f4").tobytes() + q.tobytes()


with open(dst, "wb") as f:
    f.write(b"TGNN" + struct.pack("<4I", 1, V, E, H))
    f.write(np.array([ord(c) for c in chars], dtype="<u4").tobytes())
    f.write(matrix(d["emb.weight"]))
    f.write(matrix(d["rnn.0.Wx"]))
    f.write(matrix(d["rnn.0.Wh"]))
    f.write(d["rnn.0.bias"].astype("<f4").tobytes())
    f.write(matrix(d["out.weight"]))
    f.write(d["out.bias"].astype("<f4").tobytes())
print(f"{dst}: vocabulary {V}, embedding {E}, hidden {H}, {os.path.getsize(dst) // 1024} KiB")
