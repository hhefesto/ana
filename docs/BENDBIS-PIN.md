# ana on bendbis ana-fit (2026-12-08)

The user, 2026-12-08: "I want a bendbis version that would be a good fit
for ana. I also want correctness: use Conal Elliott's Denotational Design."
bendbis's DESIGN.md, section "ana-fit", states what the pin must keep (the
refinement on every command ana runs) and what it adds.

**How.** A flake override, no change to this flake.nix and no nixpkgs
update. bendbis's branch `ana-fit` (bendbis-laws repo; local worktree
~/.mugen/work/main/bendbis-ana/pb, not pushed) exports, as its default
package, a `bend` laid out as bend's own package (bin/bend, and
libexec/bend/bend2 with 2.0.39's bendtt.lean and base.bend), so this
flake's `bend2` input can be replaced by it:

    nix build .#bend-train-dense --max-jobs 4 --cores 2 \
      --override-input bend2 path:$HOME/.mugen/work/main/bendbis-ana/pb
    nix flake check --max-jobs 4 --cores 2 \
      --override-input bend2 path:$HOME/.mugen/work/main/bendbis-ana/pb

What that `bend` runs: bendbis for `--check-only`, `-o X.c`, `-o BIN` and
`bend FILE [ARGS]`, each with the reference's Base (2.0.39's for checks and
runs, upstream 0e2f38f7's for -o, the commit bendbis's C emitter ports);
`--verdict` goes to bend 2.0.39 itself (bendbis has no verdict yet).

**Status.** Built with nix on olimpo (`nix build .#ana-pin --max-jobs 4
--cores 2` in the bendbis tree, 0f5dfb7). Its `bend`: Everything.bend
--check-only as 2.0.39 byte for byte, Dense/Kern.bend --verdict ALL PROOFS
CHECK, and TrainDense.bend -o BIN a trainer whose dense-identity run (6
steps, AdamW and Muon) writes 2.0.39's checkpoints and logs byte for byte.
Not run: `nix flake check` with the override (its builds would run bendbis
on all 16 cores, past the thread budget olimpo has for this work).
The same wrapper over a local
build of the same tree (bendbis d610031) gave, on olimpo:

| what | bendbis ana-fit | bend 2.0.39 |
|---|---|---|
| `--check-only`, all 264 files | 264 byte for byte | (reference) |
| Everything.bend --check-only (median of 3, interleaved) | 1.05 s, 96 MB | 1.24 s, 294 MB |
| tests/chain.bend --check-only (3 runs, interleaved) | 33.4-33.6 s, 1.4 GB | 25.2-26.8 s, 5.7-6.1 GB |
| tests/Sim.bend --check-only (2 runs) | 28.3-29.9 s, 1.4 GB | 25.3-25.6 s, 6.1 GB |
| CorpusV2.bend --check-only (one run each, alone) | 39.3 s, 1.8 GB | 31.7 s, 8.1 GB |
| TrainDense.bend -o BIN | the binary byte for byte 0e2f38f7's, the same stderr (the CUDA warning) and exit code | 2.0.39's C differs (its runtime) |
| the trainer's steps (small4-v3, AdamW, 6 steps, 3 runs each, interleaved) | 74-86 ms a step, the same checkpoint | 78-90 ms |
| tests/train.bend run (`bend FILE`) | no output in 600 s (timed out) | 2.8 s |

So the pin is not yet "nothing lost": runs (`bend FILE`) are far slower,
the three biggest checks are 1.15-1.32 times slower, and emitting C is
about 7 times slower than 2.0.39 (TrainDense.bend -o X.c: 65.8 s against
9.2 s; upstream 0e2f38f7 takes 3.8 s).

## 2026-12-09: lanes, measured one file at a time

The user, 12-08: "Improve bendbis until it is strictly dominant in all
pertaining to ana"; the pin sends a lane to bendbis only once bendbis
dominates it (the same answers, faster, no higher memory peak). Measured on
olimpo one process at a time, interleaved with 2.0.39 (bendbis e2ac63e):

| lane | bend 2.0.39 | bendbis | the pin sends it to |
|---|---|---|---|
| --check-only, the 264 files | sum 212.0 s | sum 223.1 s: faster on 167, slower on 97 (SimDrive 1.50x, chain 1.37x, CorpusV2 1.24x); every output the same; memory lower on all 264 | 2.0.39 |
| --verdict | 0.33 s (Kern.bend) | none yet | 2.0.39 |
| -o X.c, TrainDense.bend | 9.0 s, 651 MB | 46.4 s, 1,188 MB (C: 0e2f38f7's) | 2.0.39 |
| `bend tests/train.bend` | 2.74 s | no output in 7,200 s (interpreted) | 2.0.39 |

The table above (2026-12-08) measured checks under 12-way contention,
where bun slows more than bendbis; file by file, alone, it is this one.
bendbis's array type (Arr, its laws proven) is tested against ana's ops in
bend/tests/arrstore.bend; ana does not use it yet.
