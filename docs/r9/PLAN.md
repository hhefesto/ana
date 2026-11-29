# R9: longer sessions, more writing from scratch (2026-11-17)

The user, 11-17, on two points of mugen's reply: "Let's rewrite the corpus so that we tackle these two points: Writing a definition from scratch
stays weak (3–13 of 67) ... Longer tasks within 2,048 tokens. For example, one session could fill several holes in
the same file in turn, with the file carried along. That needs new data collected on olimpo ... I want significant
improvement for the 2048 context window until we've reached the limit."

## Where direct fails (r5g-step106500 on the 176 tasks, form 2)

67 direct tasks, 18 solved, 9 right. Of the 49 unsolved: 28 wrote the same failing definition again after the
error (up to 6 times); about 13 never closed their write (degenerate `((((`, or more definitions after hers, until
the 512-token stretch ran out); the rest gave up or stopped. A direct session is 650-900 tokens: the window is not
what stops her.

## 1. Walks (bend/Walk.bend, `bend-walk`; run/v9/walk9.sh)

K units of one file (2-5, fewer when the session would pass the window), every check a new run of Bend 2.0.39 on
the file as it stands then, in the tree the unit was checked in:

| shape | the file | the session |
|---|---|---|
| walk-fill-K-J | every unit's body `?goal`, cut after the last | check (the first goal), then for each unit a look and its def, whose echo is the next goal, the last a pass |
| walk-add-K-J | the first K-1 holes, the last unit not there | the fills, then a look at the names the last uses and its add |
| walk-direct-K-J | none of the units (the text between them stays) | read the end, then a look and an add each, every add's check a pass; each unit's `#` comment goes into its add |

J = 1 in 35 of 100 (when the unit has a kept mutant): one write is first the mutant, its check a new run, then the
right one.  A walk is kept only when the checks say what the session says (each fill's check the next unit's hole,
the wrong write's check a failure that is not a hole, the last a pass) and the reader reads J tries and one act.
A direct walk whose checks differ (a definition between the units uses one of them) is tried again as an add walk.

Pilot (own5, 60 units): 18 runs, 17 walks kept, 78 checks; bend-agent-laws 0 failed.

## 2. The reader (Agent/Spec.bend "Walks"; Mask.bend; Agent/Laws.bend v2)

Before: a write with any later write in its session was a try (weight 0), which would zero every step of a walk
but the last.  Now a write is a try when a later write is about the same definition: always, unless both are form
2's def/add, neither's first line is a line of the other, each has two lines or more the other lacks, and the first
was not refused.  Lines are cut at every symbol holding a newline (over code32k, `\n` and `\n` with the next line's
indent are tokens: Mask.bend's Ids gets nls).  `bend-agent-laws v2` holds the new reader to the old one on every
session before the walks, over bytes and tokens: 2,000 of R8's first sessions, 0 failed; all of R8's mix (1,114,861 sessions, 16 shards, done 11-17 10:15): 0 failed.

walk9's first run (12 workers) was killed for memory at 13:00 after 24 of 222 parts (7,056 walks kept,
8.5M tokens); restarted 15:49 with 6 workers under MemoryHigh=18G, MemoryMax=20G, MemorySwapMax=2G.

## 3. Still to do

- R9's mix: R8's mix (its cap 3 a declaration, give-ups out) with at most one repair-kind session a declaration
  (mugen's point the user took up: "Fewer repair sessions per unit may help a little"), and the walks as a stream of their own,
  valid-split as the others, private lines out (r8priv).
- agent-mugen-eval: a walk task (several holes, solved when every one is filled and the check passes), so point 2
  is measured, not only trained.
- Not corpus: the eval loop's repeat avoidance (retry_avoid) on the 28 repeats.

## 4. R9 merged into R8 (2026-11-18)

The user, 11-18: "I want any benefit R9 would have brought to be merged into R8. So when we decide to actually stop
training it should be with the best possibility of a good result for ana's bend generation."  One corpus, R8's with
R9's changes, built by `run/v9/run9.sh` (unit ana-r9mix, log run/v9/run9.log) into run/v9/R9; R8 (run/v9/R8) stays as
it was.

| # | Change | Where | State |
|---|---|---|---|
| 1 | At most one repair-kind session a declaration, Bend only | bend/R8.bend `R8_REPAIR` (r8.repair, r8.decide9; unset: R8's pass byte for byte), tests/r8.bend (31 ok) | run9.sh step 1 |
| 2 | walk9's walks as a stream of their own, `walk` | run9.sh step 2: valid split by file (39,220 in, 38,909 train, 311 held out), private out (1), ids twice out (7), hash order: 38,901 | done |
| 2b | Only walks the trainer reads as the bytes say | bend-agent-laws on all 38,901 (4 shards): 10 fail `agree` (a token's role differs from one of its bytes'), left out | run9.sh step 2b |
| 3 | The v2 reader (a write is a try only when a later write names the same definition) | Agent/Spec.bend, Mask.bend (df4cde0): the trainer's, so no corpus change | in master |
| 4 | Repeat avoidance for form 2's writes: a `## def`/`## add` write is a term, and a look between two writes no longer clears the failed term to avoid | Agent/Loop.bend (al.write.at, al.k.step, al.k.term), tests/agentmugen.bend `avoid` (two mutants fail it) | the 176 tasks with RETRY_AVOID=1 on r5g-step106500: run/v9/ev/r5g-step106500.f2.avoid |

Repair-kind: a tag ending in `repair`, or a chain's or a repeat's (mugen-chain*, mugen-fix-repeat*); a fix's miss
(-miss-direct, -miss-fill) is not (its one try is an edit mugen refused).  Bend only: the other four languages'
declarations are whole files (no `@` in their ids), and the limit cut Nix from 32,376 sessions to 12,435 and Lean by
8,382 on the first try; their sessions stay R8's.

The validation set stays R8's (run/v9/R8valid), so the losses compare with R8's runs; the held-out walks
(run/v9/mix9/walk.valid.nul, 311) are for the several-hole eval, still to do.

## 5. The trainer's speed (2026-11-18)

The user, 11-18: "Work on speed without renting, fix the slowest parts in bend (it should all be bend). After fixing,
you can rent for 30 minutes and confirm your fix really works. Be honest on what's the best speed you can optimize and
try to reach it. Add bend laws where appropriate."

Run 9's setting (fp100m, batch 16, micro-batch 4, ctx 2048, chunk 16, Muon, tf32), from fresh parameters on R9's
first windows, steady state over 12-18 steps; rented RTX 5090s, every one capped at 400 W (29.7 min in all, $0.47;
run/v9/speed, bend/gpu/speed.sh):

| Trainer | ms a step | tok/s | |
|---|---|---|---|
| before (2e7c9dc) | 2,352 / 2,421 | 13,900 | two boxes; SM busy 68-70% |
| + ops queued, one wait a program; state across chunks one Seq; chunk state and cross-chunk read as products | 1,135 | 28,800 | generic kernels |
| + fixed-shape einsum kernels | 901 | 36,300 | |
| + memset for fills; B (the running sum of log α) one Seq | 862 | 38,000 | TRAIN_CHUNK=32: 847 |
| + GLA's products batched over every head (head-major) | 839 | 39,000 | TRAIN_CHUNK=32: 823 |
| + kernel and tuning found once a spec | 858 | 38,200 | the box where before took 2,421: 2.82 times |

Same binary, another 400 W box: 1,040 ms (`BEND_GEMM_NUMERICS=bf16` there: 1,025). Checks: tests/dense.bend on the
GPU (every gradient against the tree trainer, the worst 4.4e-7 relative); the first 14 steps' losses before and after
agree to 1e-6 relative and the gradient norms to 3e-5 (GPU rounding); on the CPU, tests/seq.bend (a Seq and its
slices, forward and transposes, and the new GLA forward against the old, bit for bit; two mutants fail it),
tests/dense.bend, tests/dualgrad.bend, decode, prefill and layout as before. Spec/Lanes.bend proves (BendTT
`--verdict`) that running a Seq lane by lane, as the kernel does, leaves every lane where the slices in order do.

What a step ran (bend-perf, per step): ops 33,543 → 9,747 (each a launch and, before, a wait); einsum terms 259 G →
93 G; matrix products 33.9 TFLOP either way. Profiled with every op timed alone (step 3): products 507 ms (the big
ones at about 90 TFLOP/s, near tf32's peak), einsums 358 ms, of which zeroing tangents 44, the softmax layers' t×t
maps about 70, copies about 50; GPU busy only 51-80% of the time, so the host (Bend's loop issuing ~9,700 effects a
step) now bounds the step as much as the GPU does.

The dense-identity goldens (bend/tests/dense-identity.sha256, six steps on the CPU) no longer match byte for byte: the
backward sums some terms in another order (the forward is bit for bit). The old trainer still gives them; the new one
prints the same losses to the last digit shown.

Honest ceiling at tf32 for this program: products ~0.45-0.5 s and einsums ~0.2 s at the memory's speed, so ~0.65-0.7 s
a step once the host overhead is gone; bf16 matters only after that. What would get there, by size of the win:

1. One CUDA graph a program (capture the forward and backward once, replay each micro-batch): the host's ~9,700
   effects a step out of the loop. Likely the largest; bulk.c (C), the program list unchanged.
2. Muon batched over same-shape matrices: the update is 2,926 of the 9,747 ops (Step.bend, Bend).
3. Fused softmax attention for the 3 softmax layers (151 GB of t×t traffic a step), and fusing consecutive maps
   (310 GB of n·d-sized passes): Bend program rewrites with laws, plus kernels.
4. bf16 products, once 1-3 make the products the bottleneck again.

Run 9 at this pace: 31,949 steps × ~0.86 s ≈ 7.6 h (about 9 h with validations), ~$5-6 at $0.59-0.67/h, against
~28 h and ~$17-19 before. run/v9/run9go.sh's cost check uses PACE=1.0 s.

## 6. The kernels in Bend (2026-11-18)

The user: "Yes, I want it all in bend", "and make it even faster". Bend compiles a `!` call to the GPU
(CUDA through NVRTC, from the one C file it emits), so the GPU programs that bulk.c holds can be Bend
definitions. The first two, in `bend/Bang/`:

- `GlaScan.bend`: GLA's state across chunks (gla.scan.op, a Seq), a lane per state cell, a flat loop
  over the chunks. `tests/bang-glascan.bend`: every cell bit for bit against the Seq's slices as
  einsum.ref takes them and as Dense/Run.bend runs them (bulk.c's cores), chunks 16 and 64, 1, 8 and 64
  leaves; two mutants fail it.
- `Gemm.bend`: the matrix product, 4×4 tiles in registers (single cells when m or n is not a multiple
  of 4), the definition's F32 steps. `tests/bang-gemm.bend`: every cell bit for bit against Bulk.bend's
  gemm and against bulk.c's cores, both transposes, batches, α, β, 1, 8 and 32 leaves; three mutants
  fail it.

On olimpo's CPU (16 threads, no GPU), `Bang/probe-*.bend` at run 9's shapes:

| op | bulk.c (CPU) | Bend `!` (CPU pool) |
|---|---|---|
| GLA state across chunks, 786,432 lanes × 31 | 1,376 ms (31 einsums, one thread each) | 27 ms |
| nn 8192×768×768 | 23-25 ms (AVX2) | 102-107 ms |
| nn 8192×2048×768 | 49-54 ms | 341-352 ms |
| tn 768×768×8192 | 76-78 ms | 325-346 ms |

On the GPU nothing is measured yet. What Bend 2.0.39's runtime gives a bang (bend2/comp.ts): one
persistent grid of 128 × 2^CUBE_LOG lanes, CUBE_LOG at most 7, so 16,384 lanes on any card (a 5090
holds 348,160 resident threads); scalar F32 (no tensor cores; `fp contract(off)`, so no FMA either);
CUDA managed memory, the same heap bulk.c's kernels use, so a step can mix the two op by op. The
products are ~90% of a step's arithmetic (33.9 TFLOP of TF32 tensor-core work in cuBLAS), so they
decide; `bend/gpu/bang.sh` (rents only with RENT_OK=yes) times the probes and checks the bangs' bits
on a 5090 in about 12 minutes.

### On the GPU (2026-11-18 16:38, run 9's own RTX 5090)

The user: "we currently have a rented gpu. Pause it to test it. If it is better, then substitute it."
Nothing was rented: run 9's trainer (pid 3211 on instance 61319208) was stopped with SIGSTOP for 31 s
(16:38:10-16:38:41, during shard 16's validation, after the save at step 118,500), the four programs
ran, and SIGCONT resumed it, same process, same state (step 118,626 at 851 ms a step afterwards).
Logs: run/v9/speed/bang/. Built on the box with clang-19, CUDA 12.8; `+RTS --gpu 16GB`.

| op | bulk.c (k4 / cuBLAS), warm | Bend `!`, 2^14 leaves |
|---|---|---|
| GLA state across chunks, one layer | 1 ms (227 ms the first call, its kernel compiled) | 6-7 ms (3 ms at 2^12) |
| nn 8192×768×768 | 0 ms (under the clock's 1 ms) | 4-6 ms (1.6-2.4 TFLOP/s) |
| nn 8192×2048×768 | 0 ms (8 ms the first call) | 14 ms (1.8 TFLOP/s) |
| tn 768×768×8192 | 1 ms | 6-7 ms (1.4-1.6 TFLOP/s) |

So bulk.c is the faster on the GPU, several times for the scan and ten times or more for the
products: nothing is substituted, the trainer is unchanged. Even a free GLA scan would save at most
about 12 layers × forward and backward × 1 ms, ~3% of a step.

The bits on the GPU: `tests/bang-glascan.bend`'s bang matches einsum.ref bit for bit in all six
checks (chunks 16 and 64; 1, 8, 64 leaves). `tests/bang-gemm.bend`'s bang does not: 4 of 5 cases
differ from Bulk.bend's gemm (only nt 6×5×9 matches), at every fork depth, though it matched on
olimpo's CPU; not yet explained (the GPU program is compiled with `--fmad=false`, so it is not FMA).
In this CUDA build "Run (bulk.c's cores)" also differs from the definitions in both tests, perhaps
because bulk.c takes the GPU there (cuBLAS, TF32), not its cores (unverified).

### Version 2, and what the first run's bits meant (2026-11-18 17:11, the same 5090)

The user: "Fix and try to improve the bend code to be faster than what we have now. When you have a
good candidate, pause the training and test in the rented gpu." Two pauses of run 9's trainer, the
same way (SIGSTOP, a trap that SIGCONTs, a 40-minute fallback timer, cleared afterwards): 37 s
(17:11:13-17:11:50, after step ~120,330) and 4 s (17:13:37-17:13:41, step 120,482); afterwards step
120,522 at 854 ms a step. Logs: run/v9/speed/bang2/.

**Correction to the bits above.** With a GPU, bulk.c hands every gemm to cuBLAS (`ft_gpu` is
`io_gpu`, set when the program has a bang and finds a GPU; CUBLAS_COMPUTE_32F_PEDANTIC) and every
einsum to its NVRTC kernels. The first tests compared the bangs with bulk.c's result, not with the
definitions, so:

- the matrix product's "4 of 5 cases differ" was cuBLAS differing (its sums take another order).
  Compared with Bulk.bend's gemm, Bend's `!` product is bit for bit on the 5090 in all 40 checks
  (8 cases: 8×8, 4×4 and single cells, each narrower tile forced too; 1, 8 and 32 leaves);
- the GLA scan's "bit for bit" was against bulk.c's GPU kernel, not einsum.ref. Against einsum.ref
  every bang (blocks and lanes, every depth) and bulk.c's k4 kernel differ on the GPU, first at the
  same cell (chunk 16: cell 1,048,849 of 1,310,720; chunk 64: 1,638,704 of 1,703,936). The likely
  cause, read in the emitted C and not yet tested alone: Bend writes F32.exp as `(f32)exp(x)`, which
  on the host is C's double exp rounded to F32, and in NVRTC's C++ is the float overload, `expf`
  (CUDA: up to 2 ulps); bulk.c's NVRTC kernels call `expf` too. So on a GPU, Bend's own exp breaks
  "one semantics on every executor": an upstream matter.

The tests now hold every bang to the definitions; with the argument `gpu` they only print bulk.c's
comparison (on the CPU they still count it). Mutants of the new paths: 4 of the scan's blocks and 6 of
the product's 8×8 tiles and rounds, all fail.

**Version 2.** `GlaScan.bend`: a unit is 16 lanes side by side (one decay load and one exp a step for
the 16, the states kept in registers, the 16 u loads before any store). `Gemm.bend`: 8×8 tiles, q in
rounds of four (a round's loads go out before its arithmetic), the round written inside the loop's
def (bend inlines a device function only under 8,192 characters of C: as a def of its own, the round
went through local memory every time); 254 registers, no spills.

| op, a call | bulk.c on the GPU | Bend `!` v2 (2^14 leaves) | Bend `!` v1 |
|---|---|---|---|
| GLA state across chunks, one layer | 0.28 ms alone, 0.36-0.52 ms queued | 1.16 ms | 6.0 ms |
| nn 8192×768×768 | 0.16-0.18 ms (54-60 TFLOP/s) | 1.6 ms (6.0 TFLOP/s) | 4-6 ms |
| nn 8192×2048×768 | 0.40 ms (64 TFLOP/s) | 3.5 ms (7.4 TFLOP/s) | 14 ms |
| tn 768×768×8192 | 0.12-0.14 ms (69-80 TFLOP/s) | 3.4 ms (8×8), 3.05 ms (4×4) | 6-7 ms |

(Over 50 or 20 calls each: the clock counts milliseconds.) Version 2 is 2-5× the first, and bulk.c is
still 2.5-4× faster on the scan and 9-25× on the products, so nothing is substituted.

**What a `!` costs with no work** (`Bang/probe-cost.bend`, the second pause): 1.30 ms a call for a
bang with no fork (gpu.one), 1.36, 1.44 and 1.48 ms for a fork tree of 2^10, 2^12 and 2^14 empty
leaves over a 2^27-cell store (on olimpo's CPU: 0, 0.10, 0.26 and 0.80 ms). That is more than bulk.c
takes for the whole scan or any of these products: on this runtime no `!` kernel, however fast its
body, beats bulk.c one op a call. It could only pay if one `!` carried many ops (a layer, a step), or
if upstream's CUDA lane made a call cheaper.

## 7. K1 and graphs on a 5090: the launches were never the bound (2026-11-28)

The user, 11-28: "/goal ana's training with bendbis should be twice as fast as training with vanilla bend" and "Once
you have enough items to be tested on a gpu, you have permission to rent a gpu box, but keep the rent time below an
hour." Two items, both in this commit:

- **Muon batched** (`bend/Dense/Batch.bend`, K1 of bendbis's DESIGN.md): each shape's matrices get scratch of their
  own and run Newton-Schulz in lockstep, one strided batched product or one einsum per op for all of them. The update
  goes from 2,926 ops to 325 (kern-perf: 111 launches). `tests/batch.bend`: on the CPU every parameter and moment bit
  for bit against Step.bend's update over two small4 steps (one chunk a shape, chunks of 2 and of 3, and as a kernel
  program), plus runs and chunks as numbers; six mutants fail it, one survives and is equivalent (the norms' cells
  moved into PX, which the products write before anything reads it). The trainer (TrainDense.bend) uses it; on
  olimpo's CPU four small4 Muon steps save the very same parameters, byte for byte, as before.
- **Graphs** (`BulkIo.bend` bk.graph.open/close, `bulk.c`, `Dense/Run.bend` run.k): each of the trainer's four
  programs captured once as a CUDA graph and replayed with one launch, Bend queuing nothing.

One rented RTX 5090 (vast 63101236, Vietnam, $0.58/h, 400 W), 18:54:26-19:03:36, **9.2 minutes** of the hour; run 9's
setting, steady state skipping two steps (logs: run/v9/speed/s7, driver s7/go7.sh):

| Trainer | ms a step | SM busy (dmon) |
|---|---|---|
| vanilla (ana 55d87eb, = run 9's d4cafc4 trainer) | 846 | 55% |
| + Muon batched | 850 | 45% |
| + graphs (6 captured, 183 replayed in 20 steps) | 849 | 65% |
| + graphs, `BEND_GEMM_NUMERICS=bf16` | 840 | 65% |

So nothing moved the step, and that corrects §5: the GPU was never idle for want of launches. Profiled op by op
(step 2 of the new trainer, each op timed alone): 7,146 ops, 886 ms of kernels against 849 ms unprofiled, so the
kernels take the step:

| Ops | Count | ms | |
|---|---|---|---|
| big products (TF32) | 2,096 | 434 | 75 TFLOP/s on average, the 8192-row ones ~90 (TF32's peak) |
| GLA's small products (batched over 6,144) | 432 | 61 | 4.3 TFLOP/s |
| Muon's products (batched) | 25 | 11 | 85 TFLOP/s (was ~21 ms in 1,035 products) |
| fills (k0, zeroing tangents) | 157 | 44 | |
| other einsums (maps, copies, softmax pieces) | 4,436 | 336 | a long tail: no kind over 25 ms |

`bf16` here only sets cuBLAS's compute type: the operands stay F32 in the store, so the products barely change (1%).
What twice as fast (≤ 423 ms here) needs, by size: the products' operands in BF16 (the 434 ms toward ~220; the
user's call on numerics), and the einsums fused (380 ms of memory-bound passes toward ~150: maps into a product's
epilogue, row kernels for the norms and softmax, a fused attention for the 3 softmax layers, GLA's chunk in one
kernel). Both: ~0.44 s, about 1.9x. Without BF16: ~0.65 s, about 1.3x. Graphs stay in, off by default
(`BEND_GRAPH=1`); the batched Muon stays on (fewer ops, the same bits on the CPU, 10 ms less GPU time).

## 8. Where the step goes, deferred zeros, small products (2026-11-28)

The user, 11-28: "The goal isn't satisfied yet: keep working" (the goal: "ana's training with bendbis should be twice
as fast as training with vanilla bend"). BF16 operands, the one item that alone moves the products, is still the
user's call, so this round took what does not change the numerics.

**The census joined with the profile.** `bend-perf` now prints the batched update (`updb`) and the deferred backward
(`bwdz`) too; its op list, in run order (zero, then forward and backward four times, then the update), matches s7's
profiled step 2 line for line (7,146 ops; only the update's bias-correction constants differ), so every profiled
millisecond has its op. By phase and kind (ms a step, 4 micro-batches):

| | products | maps | reductions | fills | Seq | copies |
|---|---|---|---|---|---|---|
| forward | 115.9 | 30.4 | 30.2 | 0.4 | 6.4 | 4.9 |
| backward | 369.5 | 144.6 | 87.4 | 43.5 | 13.0 | 1.6 |
| update | 20.2 | 16.5 | 0.7 | 0.3 (zero) | | |

The maps and reductions already run at about the memory's speed (their bytes over 1.79 TB/s: maps 202 ms of
traffic for 192 ms, so L2 helps); only fewer passes make them faster. The backward's products are 3.2 times the
forward's, not 2: **the backward recomputes the forward** (Step.bend: every layer's intermediates into the one
shared workspace, the last layer's and head chunk's excepted). Summed from the forward's own op times, the
recomputation is 162 ms a step: layers 0-10 138.5 ms, head chunks 0-6 23.6 ms. Keeping every layer's workspace
instead would take 3.4G more floats (a GLA layer's is 228M, a softmax layer's 529M, 402M of it the t×t scores and
exponentials); the store is one Array<F32> of at most 2^31 floats and run 9's already holds 1.77G, so 380M are free:
two softmax layers' workspaces without the t×t maps (126M each), about 26 ms. Not done yet; what would make room is a
fused attention (no t×t maps, which also frees their tangents: 804M floats).

**Deferred zeros** (`bend/Dense/Zero.bend`, in the trainer): a program rewrite by four laws of the meaning: a zero
commutes with an op that does not touch its cells; zeros split; a zero then an op that adds into exactly those cells
is that op overwriting them (acc 0, β 0); a zero then an op that overwrites them is that op. So each zero moves as
late as it can, drops where its cells are overwritten, and the ops that added into zeros stop reading them. Plus
Step.bend's `bwd.tz`: the backward's opening zero no longer covers the workspace and the logit rows, which each layer
and each head chunk zero again before anything reads them (563M of its 651M floats a micro-batch). A micro-batch's
backward: zeros 4.56G floats → 1.50G, accumulating reads 5.82G → 3.32G, 1,262 ops → 1,431 (the zeros now come in
pieces). `tests/zero.bend`: a gggsgggs model's two micro-batches, the backward as it was, trimmed and deferred, every
cell of the store bit for bit, plus small programs the backward does not reach; 8 mutants fail it (`checks.bend-zero`).
On olimpo's CPU four small4 steps save the same parameters, byte for byte.

**Small products as einsums** (`bend/Dense/Small.bend`, not in the trainer): GLA's chunk products (16x64x64 and
friends, 6,144 at once) run at 4.3 TFLOP/s in cuBLAS; written as einsums, term for term the same sum (bit for bit on
the CPU, `tests/small.bend`, 4 mutants fail and one equivalent survives), they go to bulk.c's einsum kernels.

One rented RTX 5090 (vast 63105853, California, $0.59/h), 19:46:17-19:52:36, **6.3 minutes** (15.5 of the hour so
far); logs run/v9/speed/s8, driver s8/go8.sh:

| Trainer | ms a step | |
|---|---|---|
| vanilla (as in §7) | 878 | this box (846 on s7's) |
| + K1 + deferred zeros | **826** | 1.06x; losses the same to 1e-6 |
| + small products as einsums | 1,313 | their 432 einsums take 532 ms (cuBLAS: 61) |

In the profiled step (the third trainer) the zero fills take 15.6 ms instead of 44 (833 of them, most small), and the
other einsums 294 ms instead of 336. The einsum kernels are a thread an output reading its inputs term by term, so
the small products stay cuBLAS's; Small.bend waits for an einsum kernel that tiles.

Where that leaves twice as fast (≤ 439 ms on this box): 826 ms now. Left, by size: BF16 operands for the products
(~450 ms → ~230; the user's call), the recomputation (162 ms; needs the room a fused attention frees), the t×t
passes of the 3 softmax layers (~100 ms of einsums and 25 of products; a fused attention), GLA's chunk einsums
(~35 ms). Without BF16 that is ~0.55-0.6 s at best, 1.5x; with it, about 2x.

## 9. BF16 operands, and where they pay (2026-11-29)

The user, 11-28, on "may I use BF16 products": "You decide, seems like the answer should be yes". So
`BEND_GEMM_NUMERICS=bf16in` (bend/effs/bulk.c): a product's meaning becomes Bulk.bend's gemm of bf16(A) and
bf16(B) (each F32 rounded to the nearest BF16, ties to even, a NaN kept a NaN), sums and C in F32; the operands'
views are rounded into a packed scratch copy on the stream before cuBLAS, so the store and the master weights stay
F32. `gpu/GemmConf.bend` now really runs on the GPU (it had no bang, so `--gpu` was ignored and every case ran
on the loop) and has two tensor-core-sized cases; `speed.sh conf` checks every case under fp32, tf32 and bf16in
against the loop.

Two rented RTX 5090s (logs run/v9/speed/s9, driver s9/go9.sh): vast 63127471 (Taiwan) 23:51:47-00:02:24, 10.6
minutes, never left "loading" (the image was not on the host; nothing measured; go9.sh now gives a box 4 minutes),
and vast 63128565 (Vietnam, $0.60/h) 00:03:50-00:12:24, 8.6 minutes. **34.7 minutes of the hour so far.**

Conformance on the GPU: all 15 cases under each numerics, worst bf16in error 2.3e-3 of the tolerance's 3.2e-2.

| Trainer | ms a step | |
|---|---|---|
| vanilla | 867 | this box |
| today's, tf32 | 800 | 1.08x |
| today's, bf16in on every product | **758** | 1.14x; losses agree with tf32's to 2e-4 over 14 steps |

Much less than the ~200 ms §8 hoped for. Step 2 of the profile, product by product against s8's (tf32): the big
products did halve (8192x4096x768: 55 → 30 ms a step, 8192x2304x768: 31 → 19, 1024x32768x768: 35 → 25), but the
attention's P·V (2048x64x2048 x4) doubled, 35 → 72 ms: its A is the t×t map, 16.8M floats copied for a product
whose time is its memory, not its multiplies. So now a product rounds its operands only where the multiplies
dominate, flops per float touched 2mnk / (mk + kn + mn) ≥ 512 (BEND_BF16_MIN; 0 rounds every product, the
conformance's setting), and the others run as under tf32; and the copy kernel does a row a block instead of a 64-bit
division a cell. Built (clang, NVRTC compiles the kernel for sm_120), the CPU conformance unchanged; **not yet
measured on a GPU** (expected ~720 ms).

Where the step goes now (bf16in, step 2, 754 ms of op time): products 428 (the t×t ones 92), einsums 326 (the t×t
ones 72). The GPU is busy throughout: nvidia-smi's steady samples are SM 94-100% (the 55% speed.sh printed averages
in the start and the end), so the step is kernel time, not gaps between launches; the einsums run at about the
memory's speed.

Twice as fast is ≤ 433 ms on this box. Left, by size:

- the attention's t×t passes, ~128 ms (einsums 72, products 56 under tf32): a fused attention (one kernel per
  query block, the softmax online, nothing t×t stored) would take ~15-25 and free 804M floats of store;
- the recomputation (§8, 162 ms under tf32): a GLA layer's workspace costs about as much to copy back as to
  recompute (both are memory), so only the products' outputs are worth keeping, and the store's room (2^31 floats:
  the runtime's array classes stop at 31) holds a few layers' worth; ~30-50 ms with the room a fused attention frees;
- the other einsums, 254 ms at the memory's speed: only fewer passes help (a fusing of maps into their consumers,
  where the intermediate is dead).

With selective BF16, a fused attention and the products kept: ~720 → ~570 ms, 1.5x. Twice needs ~140 ms more, about
half the remaining einsums' passes fused away.

## 10. Selective BF16 on a GPU; causal blocks tried and dropped (2026-11-29)

Two changes on one box: §9's selective BF16, and the softmax layers' t×t maps in causal blocks (Dense/Model.bend:
the query rows in 4 blocks, block qb's products and einsums stopping at column (qb+1)·t/4, 5/8 of the t×t work; the
meaning unchanged, the bits not, since the products' sums over t' and the backward's over t change length; a
context-256 case added to tests/dense.bend held its gradient to the tree trainer's within 5.7e-7 relative, and a
mutant of its causal condition failed it at 0.15). Rented RTX 5090s (the user, 00:46: "You can add 30 mins to the 60
min cap (90 total). Set a fail safe to destroy automatically in case you run into a limit usage"; every driver's
watchdog is that fail-safe, a process of its own that destroys the box at its limit): vast 63131730 (Denmark)
00:36:46-00:47:20, 10.6 minutes, the trainers stalled before their first step (one core at 100%, the GPU idle;
destroyed by hand), and vast 63132814 (Denmark, the same host on another port, $0.57/h) 00:48:21-00:55:50, 7.5
minutes. **52.8 minutes of the 90 so far.** Logs run/v9/speed/s10, driver s10/go10.sh.

The conformance: all 15 cases under each numerics, the new copy kernel's errors equal to s9's.

| Trainer | ms a step | |
|---|---|---|
| vanilla | 795 | this box (867 on s9's) |
| causal blocks, tf32 | 733 | 1.08x |
| selective BF16, unblocked | **650** | **1.22x** |
| selective BF16, causal blocks | 649 | 1.22x; losses within 1e-4 of the unblocked's over 14 steps |

The blocks save nothing: the t×t work drops by 3/8 but comes as 4 times the products (4,224 instead of 1,056 a
step, 512-row ones at a fraction of the big ones' rate) and more einsums and zero pieces. So they are not kept
(Dense/Model.bend and tests/dense.bend as before). Selective BF16 is: 1.22x over vanilla on the same box.

Twice as fast is ≤ 398 ms on this box; the trainer is at 650. Left, as §9 has it: a fused attention (the t×t maps
never stored), the recomputation, fewer passes of the remaining einsums.

## 11. Live cells in the trainer (2026-11-29)

`bend/Dense/Live.bend` rewrites the backward by what its cells are for. D is the tangents of what is not a parameter,
[g + tin, mo): every backward writes them before it reads them, so a rewrite is sound when it leaves every cell
outside D as it was. Three laws: **const** (a transpose into a constant's tangent drops: the softmax's row maximum,
the head's, the weights' sum, the data), **dead** (an op whose writes nothing reads drops; in the trainer this drops
almost nothing, since a view through an index may read any cell), **inline** (a map A into dense cells O, read only by
its next einsum C over the same loop and through A's own view, and dead after it, is computed inside C by the same F32
steps A's put takes; O is never written). The trainer's backward is `Live.opt` of the deferred one
(TrainDense.bend `bwd.of`). At run 9's setting a micro-batch's backward goes from 1,431 ops to 1,397, most of what goes
being the softmax layers' t×t passes.

Checks: `tests/live.bend` (flake check `bend-live`) runs a small model's two micro-batches (gggsgggs) both ways and
compares every cell outside D bit for bit; mutants of const (the parameters taken for constants) and of inline (an
accumulating A's old value dropped, C' reading the wrong input) fail it. bend-dense's six-step goldens are unchanged,
and a 4-step small4-v3 CPU run writes the same checkpoint byte for byte with and without Live, under vanilla Bend and
under bendbis.

One rented RTX 5090 (vast 63158933, California, $0.59/h, 04:55:43-05:01:29, 5.8 minutes; **58.6 of the 90 minutes**;
logs run/v9/speed/s11, driver s11/go11.sh), all three trainers built by the same compilers as s10:

| Trainer | ms a step | |
|---|---|---|
| vanilla | 880 | this box (795 on s10's) |
| selective BF16 (f0a760e) | 714 | 1.23x |
| + Live (d75636d) | **689** | **1.28x**; losses within 5e-5 of f0a760e's over 14 steps |

Where Live's step goes (step 2, each op timed alone, 693 ms): products 389, einsums 288, zeros 16. Largest left:

- the softmax layers' t×t work, ~90 ms: products 56 (2048×64×2048 and 2048×2048×64, ×4 heads a call, at 30-40 TF),
  einsums ~35; a fused attention would leave ~15-25 (still the open question of how to build it);
- the GLA layers' chunk products, ~47 ms: cuBLAS's batched 16×64×64, 64×64×16, 16×64×16 (6,144 matrices a call) run
  at 1-9 TF, 2-7 times their memory time;
- the recomputation (~160 ms under tf32), bound by the store's 2^31 floats;
- the rest of the einsums (~250 ms), at the memory's speed: only fewer passes help.

Twice as fast is ≤ 440 ms on this box; the trainer is at 689.
