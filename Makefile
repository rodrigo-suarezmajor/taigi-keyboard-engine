# Builds and runs the engine on a Mac (Xcode command-line tools; no simulator needed).
ENGINE := $(wildcard Keyboard/Engine/*.swift)
export LEXICON := public

build/%: tools/%.swift $(ENGINE)
	@mkdir -p build/src-$*
	@cp $(ENGINE) build/src-$*/ && cp $< build/src-$*/main.swift
	swiftc -O -o $@ build/src-$*/*.swift

test: build/engine_test   ## engine checks on the open-data lexicon
	./build/engine_test

demo: build/demo          ## what the keyboard offers for a few inputs
	./build/demo

bench: build/lm_bench     ## first-candidate accuracy on your own clauses: make bench TESTFILE=file.tsv
	STEPS=0 ./build/lm_bench

clean:
	rm -rf build

.PHONY: test demo bench clean
