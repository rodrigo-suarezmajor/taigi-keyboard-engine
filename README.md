# Taigi keyboard engine

[繁體中文](README.zh-TW.md)

This is the input engine behind **台語鍵盤 熊熊拍**, an iOS keyboard I built for Taiwanese Hokkien (Taigi).
iOS has no Taigi input method, so I wrote one that works like the Pinyin keyboard: you type romanization
(Tâi-lô) without tones and pick Hanji from the candidate bar.

Getting good candidates is the hard part:

- **Nobody types tones.** `si` can be 是, 四, 死, 時 or 詩, so the engine has to choose from context.
- **People abbreviate.** `gal`, `guaali` and `guaaili` should all come out as 我愛你 (guá ài lí).
- **Spelling varies.** Tâi-lô and POJ romanization are both in use, and many words have more than one
  accepted Hanji spelling.

With a word-pair model and a small neural model running on the phone, the first candidate is the exact
clause for 60–67% of held-out test clauses. Without a language model it is 38–46%.

This repo has the engine, the models and the benchmark tools, all runnable from the command line on a Mac.
The app's UI code is not here.

<p>
  <img src="docs/keyboard-zh.png" width="260" alt="The keyboard on iPhone, Chinese interface">
  <img src="docs/keyboard-en.png" width="260" alt="The keyboard on iPhone, English interface">
</p>

## Results

The measure is strict: a clause is typed in full syllables without tones, and it counts only if the
**first** candidate is the entire clause, character for character.

**With the full training text** (the app's build; see [Data](#data-and-licences)):

| Test set | No language model | Word pairs | Word pairs + neural |
|---|---|---|---|
| Dictionary example clauses (written style) | 37.9% | 56.6% | 60.2% |
| Spoken-language clauses, main source | 46.0% | 62.3% | 67.0% |
| Spoken-language clauses, other sources | 46.4% | 62.3% | 64.9% |

Each set has 1,057 to 1,200 held-out clauses that no model was trained on. At that size, differences under
about 1.5 points are noise.

The spoken clauses are split by origin. The main source supplies most of the spoken training text, so its
held-out clauses share the style the models know best; the other sources make up a small share and test
whether a gain carries over. The neural model adds 4.7 points on the main source and 2.6 on the others,
so part of its gain is fit to one source's style.

**With open data only** (the models in this repository), on the dictionary example clauses:

| No language model | Word pairs | Word pairs + neural |
|---|---|---|
| 24.6% | 34.1% | 35.1% |

The word-pair model matters most here too. The neural model's one point is within noise: the open text is
mostly converted Wikipedia, which is far from what the test clauses look like.

Other measurements:

- **Typing as people do.** Picking candidates step by step (250 clauses), 61% of clauses are finished with one pick, and
  the first candidate has 88.5% of its characters right.
- **Cost.** The neural model adds about 8% computing time per keystroke. On a Mac one keystroke takes 4 to
  16 ms, depending on the length of the input.
- **Head-room.** With a beam of 16, the right sentence is among the alternatives for 82 to 87% of clauses,
  so a better re-ranker could still gain 20 points.

## How it works

Three stages decide what the candidate bar shows. Each later stage only re-orders what the one before it
found, so the keyboard still works when a model file is missing.

### 1. Matching: abbreviation-aware lookup

Every word is stored as its toneless syllables (`gua ai li`), its tones (`232`) and a cost,
−100 · ln(frequency). An input matches a word when it splits into one non-empty prefix per syllable, in
order: `g|a|l`, `gua|ai|li`, `gua|a|li`. A syllable typed only partly adds a penalty, so full spellings
win over abbreviations.

The lexicon is one memory-mapped file, sorted and indexed by first letter. Nothing is parsed at start-up,
which matters in a keyboard extension: iOS starts it cold and gives it little memory.

Around that core, the engine also handles:

- **POJ spellings.** `ch`/`chh` read as `ts`/`tsh`; `oa`, `oe`, `eng`, `ek`, `ou` are tried both ways.
- **o / oo mix-ups** and **swapped neighbouring letters** (`guabehkihtaipak` → 我欲去台北).
- **Tones, when typed.** A typed tone narrows the candidates to that tone.

Code: [`Lexicon.swift`](Keyboard/Engine/Lexicon.swift), [`Composer.swift`](Keyboard/Engine/Composer.swift),
[`Tone.swift`](Keyboard/Engine/Tone.swift).

### 2. Search: a beam over the input with a word-pair model

A beam search reads the whole input as a sequence of words and keeps the eight cheapest readings at every
position. A word costs its own cost plus a bonus from a word-pair model: Kneser-Ney smoothed bigrams,
plus the two-word contexts that decide what a single previous word cannot, plus a bonus for words that
commonly end a clause. Pairs the user picks are learned on the device and added to the model's bonus.

The order of the candidates follows what people know from Pinyin: the best whole sentence first, then
its opening words to pick step by step, then single characters.

Code: [`Lexicon.swift`](Keyboard/Engine/Lexicon.swift) (`candidates`), [`Bigrams.swift`](Keyboard/Engine/Bigrams.swift),
[`InputEngine.swift`](Keyboard/Engine/InputEngine.swift).

### 3. Re-ranking: a small neural language model on the device

Word pairs see two words back. They cannot tell 山勢較低 from 山勢較加 when both pairs are plausible. A
character-level LSTM reads each candidate sentence as a whole, after the Hanji already in the clause, and
its score is added to the search's cost.

| | |
|---|---|
| Model | 1 LSTM layer, 192 units, 96-dimensional character embeddings, about 1.5 million weights |
| File | 1.5 MB: 8-bit weights with one scale per matrix row |
| Inference | Hand-written forward pass in Swift on Accelerate (vDSP); no ML framework in the extension |
| Training | MLX on a Mac, four passes, about three minutes |

Two things keep it cheap enough to run on every keystroke:

- **Only the survivors are scored:** the sentences the beam kept and the twelve cheapest whole-input words.
- **Shared beginnings are computed once.** Candidates for one input start alike, and so do the candidates
  of the next keystroke. The LSTM state after every sentence beginning is cached, so a new character costs
  one step.

The Swift forward pass agrees with the Python model to within 0.04 nats per sentence; the difference is
the 8-bit rounding.

Code: [`NeuralLM.swift`](Keyboard/Engine/NeuralLM.swift), [`tools/nn_lm.py`](tools/nn_lm.py),
[`tools/nn_export.py`](tools/nn_export.py).

## How it was measured

Improving a keyboard by feel does not work; a fix for one phrase quietly breaks another. Every change here
was judged against held-out text.

- **Held-out by content.** One clause in ten is kept out of training, chosen by a hash of its text. The
  choice stays the same when new text is added, and a clause that appears in two sources can never be in
  both training and test.
- **Three test sets**, one written and two spoken, because a model tuned on dictionary examples alone
  looked better than it typed. The spoken clauses are kept apart by source to see whether a gain generalises.
- **A failure analysis tool** ([`tools/lm_failures.swift`](tools/lm_failures.swift)) sorts every wrong
  answer by cause. For this engine: another word with the same syllables but other tones (18 to 23% of all
  clauses), the letters divided into other syllables (15%), a homophone or another spelling of the same word
  (8 to 9%), a word missing from the lexicon (1 to 2%). About 70% of wrong clauses are wrong in exactly one
  place.
- **Candidate lists for offline experiments** ([`tools/lm_nbest.swift`](tools/lm_nbest.swift)). The neural
  model was first tried on saved candidate lists in Python, and only written in Swift once it had shown a
  gain there.

### What did not help

Negative results decided as much as positive ones:

- **Converted Wikipedia text.** Taigi Wikipedia is written in romanization and was converted to Hanji word
  by word. Trained with it at weight 0, 0.1, 0.3 and 0.6, the model scored within noise of itself. Cleaning
  that text up was dropped.
- **A wider beam.** Sixteen readings per position in place of eight gave +0.7 points for 40% more time.
- **A larger network.** Two layers of 384 units (18 MB) did no better than one layer of 192 (1.5 MB after
  8-bit packing).
- **Filtering wrong-language text.** About 17% of the collected subtitle text turned out not to be written
  Taigi (Mandarin, Cantonese or classical Chinese under a Taigi language tag). Removing it changed nothing
  measurable. It is filtered anyway: text in the wrong language can only teach wrong suggestions.
- **An estimate that was wrong.** Three ranking fixes suggested by the failure analysis were expected to
  gain up to 8 points and gained 2: most same-sound confusions are between two spellings that are both
  standard, so no rule can choose between them.

## Constraints of an iOS keyboard extension

- **No network, by choice.** The keyboard does not ask for Full Access. Everything, including learning
  from the user's picks, happens on the device.
- **Little memory and cold starts.** The lexicon and the word-pair model are memory-mapped; the neural
  model is 6 MB once loaded.
- **No ML runtime.** The network runs on a forward pass of under 150 lines of Swift.

## Data and licences

The lexicon and models in this repository are built from open data only:

| Source | Used for | Licence |
|---|---|---|
| 台華線頂對照典, via [ChhoeTaigi](https://github.com/ChhoeTaigi/ChhoeTaigiDatabase) | Lexicon | CC BY-SA 4.0 |
| iTaigi 華台對照典, via ChhoeTaigi | Lexicon | CC0 |
| 教育部臺灣閩南語字詞頻調查 (楊允言 2009) | Word frequency and next-word counts | Statistics only |
| 教育部臺灣台語推薦用字700字表 | Which spelling comes first | Official list |
| MozTW 台語 CC0 句庫 | Word-pair and neural model | CC0 |
| Taigi Wikipedia | Word-pair and neural model | CC BY-SA 4.0 |
| Unicode CLDR | Emoji keywords | Unicode licence |

`Keyboard/Resources/lexicon-public.tsv` and the model files built from it are released under CC BY-SA 4.0.

The higher numbers in the first results table come from a build that also uses a larger dictionary under a
no-derivatives licence and additional spoken-language text. That data, the models trained on it and the
test sets are not redistributed here. The scripts that build the lexicon and the word-pair model read those
local sources and are not included either; the method is described above.

## Try it

Requirements: a Mac with the Xcode command-line tools.

```bash
make demo
```

```text
gal
  我愛你  guá ài lí
  囡仔人  gín-á-lâng
  眼淚  gán-luī
guasitaiuanlang
  我是台灣人  guá sī Tâi-uân-lâng
  我  guá  ← first 3 letters
  我是  guá sī  ← first 5 letters
tgsk
  台語思考  tâi-gí su-khó
  台語世界  tâi-gí sè-kài
```

Your own input, and the text before the cursor as context:

```bash
./build/demo tsiahpng
```

```bash
CONTEXT=我 ./build/demo ai
```

The engine checks (75 checks on the open-data lexicon):

```bash
make test
```

## Repository layout

| Path | What it is |
|---|---|
| `Keyboard/Engine/` | The engine: matching, beam search, word-pair model, neural re-ranker, input state |
| `Keyboard/Resources/` | Open-data lexicon, word-pair model, neural model, emoji data |
| `tools/engine_test.swift` | Engine checks (`make test`) |
| `tools/demo.swift` | Command-line demo (`make demo`) |
| `tools/lm_bench.swift` | Accuracy benchmark for your own test file (`make bench TESTFILE=…`) |
| `tools/lm_failures.swift`, `tools/lm_nbest.swift` | Failure analysis and candidate lists |
| `tools/nn_lm.py`, `tools/nn_export.py` | Training and packing the neural model |
