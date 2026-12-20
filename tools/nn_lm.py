"""Neural re-ranking experiment (not part of the keyboard): a small character-level LSTM language model
over Taigi Hanji, trained on the same clauses as the word-pair model, used to re-rank the n-best
sentences of the search (tools/lm_nbest.swift).

  python tools/nn_lm.py train  clauses.txt model.npz        # clauses from DUMP_CLAUSES=… tools/build_lm.py
  python tools/nn_lm.py rerank model.npz nbest-a.tsv [nbest-b.tsv …]

rerank: the weight of the neural score is tuned on the even lines of each file and the result is
reported on the odd lines (first candidate right, before and after).
Needs mlx and numpy (a virtual environment; nothing else in the project uses them).
"""
import os
import sys, math, random, time, json
import numpy as np
import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
from mlx.utils import tree_flatten, tree_unflatten

PAD, BOS, EOS, UNK = 0, 1, 2, 3
EMB, HID, LAYERS = (int(x) for x in os.environ.get("SIZE", "192,384,2").split(","))   # SIZE=emb,hidden,layers


class LM(nn.Module):
    def __init__(self, vocab):
        super().__init__()
        self.emb = nn.Embedding(vocab, EMB)
        self.rnn = [nn.LSTM(EMB if i == 0 else HID, HID) for i in range(LAYERS)]
        self.drop = nn.Dropout(0.2)
        self.out = nn.Linear(HID, vocab)

    def __call__(self, x):
        h = self.drop(self.emb(x))
        for r in self.rnn:
            h, _ = r(h)
            h = self.drop(h)
        return self.out(h)


def encode(text, stoi):
    return [BOS] + [stoi.get(ch, UNK) for ch in text] + [EOS]


def batches(seqs, size):
    order = sorted(range(len(seqs)), key=lambda i: len(seqs[i]))
    groups = [order[i:i + size] for i in range(0, len(order), size)]
    random.shuffle(groups)
    for g in groups:
        L = max(len(seqs[i]) for i in g)
        a = np.zeros((len(g), L), dtype=np.int32)
        for k, i in enumerate(g):
            a[k, :len(seqs[i])] = seqs[i]
        yield mx.array(a)


def loss_fn(model, x):
    logits = model(x[:, :-1])
    y = x[:, 1:]
    ce = nn.losses.cross_entropy(logits, y, reduction="none")
    mask = (y != PAD).astype(ce.dtype)
    return (ce * mask).sum() / mask.sum()


def train(clause_file, out):
    random.seed(1)
    texts = []
    for ln in open(clause_file, encoding="utf-8"):
        wt, _, words = ln.rstrip("\n").partition("\t")
        t = words.replace("<unk>", "�").replace("<s>", "").replace(" ", "")
        if len(t) < 2:
            continue
        # a clause of weight w is used with probability w (converted Wikipedia text counts less than text written in Hanji)
        w = float(wt)
        for _ in range(int(w)):
            texts.append(t)
        if random.random() < w - int(w):
            texts.append(t)
    count = {}
    for t in texts:
        for ch in t:
            count[ch] = count.get(ch, 0) + 1
    chars = sorted(ch for ch, n in count.items() if n >= 3 and ch != "�")
    stoi = {ch: i + 4 for i, ch in enumerate(chars)}
    seqs = [encode(t[:40], stoi) for t in texts]
    random.shuffle(seqs)
    held = seqs[:3000]; seqs = seqs[3000:]
    model = LM(len(chars) + 4)
    mx.eval(model.parameters())
    n_par = sum(v.size for _, v in tree_flatten(model.parameters()))
    print(f"{len(seqs)} clauses, {sum(map(len, seqs))} characters, vocabulary {len(chars)}, {n_par} parameters", flush=True)
    epochs = int(sys.argv[4]) if len(sys.argv) > 4 else 4
    steps_total = epochs * math.ceil(len(seqs) / 128)
    sched = optim.cosine_decay(2e-3, steps_total)
    opt = optim.Adam(learning_rate=sched)
    step_fn = nn.value_and_grad(model, loss_fn)
    t0 = time.time(); step = 0
    for ep in range(epochs):
        model.train()
        tot = 0.0; nb = 0
        for x in batches(seqs, 128):
            loss, grads = step_fn(model, x)
            grads, _ = optim.clip_grad_norm(grads, 1.0)
            opt.update(model, grads)
            mx.eval(model.parameters(), opt.state, loss)
            tot += loss.item(); nb += 1; step += 1
        model.eval()
        hl = np.mean([loss_fn(model, x).item() for x in batches(held, 256)])
        print(f"epoch {ep + 1}: train {tot / nb:.3f}, held-out {hl:.3f} (perplexity {math.exp(hl):.1f}), {int(time.time() - t0)} s", flush=True)
    flat = dict(tree_flatten(model.parameters()))
    mx.savez(out, **flat)
    json.dump(chars, open(out + ".vocab.json", "w", encoding="utf-8"), ensure_ascii=False)


def rerank(model_file, files):
    chars = json.load(open(model_file + ".vocab.json", encoding="utf-8"))
    stoi = {ch: i + 4 for i, ch in enumerate(chars)}
    model = LM(len(chars) + 4)
    model.update(tree_unflatten(list(mx.load(model_file).items())))
    model.eval()

    def nll(texts):                                   # total negative log-likelihood per text
        out = [0.0] * len(texts)
        order = sorted(range(len(texts)), key=lambda i: len(texts[i]))
        for s in range(0, len(order), 512):
            g = order[s:s + 512]
            enc = [encode(texts[i], stoi) for i in g]
            L = max(map(len, enc))
            a = np.zeros((len(g), L), dtype=np.int32)
            for k, e in enumerate(enc):
                a[k, :len(e)] = e
            x = mx.array(a)
            ce = nn.losses.cross_entropy(model(x[:, :-1]), x[:, 1:], reduction="none")
            ce = np.array(ce * (x[:, 1:] != PAD).astype(ce.dtype)).sum(axis=1)
            for k, i in enumerate(g):
                out[i] = float(ce[k])
        return out

    for fn in files:
        rows = []
        for ln in open(fn, encoding="utf-8"):
            f = ln.rstrip("\n").split("\t")
            cands = [(int(f[i]), f[i + 1].replace(" ", "")) for i in range(1, len(f) - 1, 2)]
            if cands:
                rows.append((f[0], cands))
        flat = [c for _, cs in rows for _, c in cs]
        scores = nll(flat)
        k = 0; scored = []
        for want, cs in rows:
            scored.append((want, [(cost, text, scores[k + j]) for j, (cost, text) in enumerate(cs)]))
            k += len(cs)

        def acc(part, lam):
            ok = 0
            for want, cs in part:
                best = min(cs, key=lambda c: c[0] + lam * c[2])
                ok += best[1] == want
            return ok / max(len(part), 1)

        dev, test = scored[0::2], scored[1::2]
        lams = [0, 10, 20, 30, 40, 60, 80, 100, 130, 160, 200, 260, 330, 400, 500, 700, 1000]
        lam = max(lams, key=lambda l: acc(dev, l))
        if os.environ.get("LAM"):                    # one weight for every set, as a shipped model would have
            lam = int(os.environ["LAM"])
        oracle = sum(any(t == want for _, t, _ in cs) for want, cs in test) / len(test)
        only = sum(min(cs, key=lambda c: c[2])[1] == want for want, cs in test) / len(test)
        print(f"{fn.split('/')[-1]}: {len(test)} test clauses; first candidate right {acc(test, 0):.1%} -> {acc(test, lam):.1%} "
              f"with the neural score (weight {lam}); neural score alone {only:.1%}; right sentence among the alternatives {oracle:.1%}")


if __name__ == "__main__":
    if sys.argv[1] == "train":
        train(sys.argv[2], sys.argv[3])
    else:
        rerank(sys.argv[2], sys.argv[3:])
