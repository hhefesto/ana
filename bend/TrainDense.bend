import Base
import ./Num.bend as N
import ./Bytes.bend as B
import ./Config.bend as C
import ./Train.bend as Tr
import ./Train/Init.bend as I
import ./Train/Opt.bend as O
import ./Train/Data.bend as D
import ./Train/Ckpt.bend as K
import ./Dense/Layout.bend as L
import ./Dense/Op.bend as P
import ./Dense/Run.bend as R
import ./Dense/Step.bend as S
import ./Dense/Batch.bend as Bt
import ./Dense/Zero.bend as Zr
import ./Dense/Live.bend as Lv
import ./Dense/Io.bend as Io
import ./Dense/Ckpt.bend as Dk
import ./Dense/Plan.bend as Pl
import ./Corpus.bend as Cc
import ./Checkpoint.bend as Km
import ./Evaluate.bend as Ev
import ./Tokenizer.bend as Tk
import ./Clock.bend as Ck
import ./Mask.bend as Ms
import ./BulkIo.bend as BI

# train, dense: master's trainer on the Bend2 port at GPU speed. The same
# environment and log as Train.bend (the tree trainer, kept as the
# reference), plus
#   TRAIN_MICRO  windows per micro-batch (default: the batch, at most 32);
#                the batch's micro-batches accumulate one gradient
#   TRAIN_CHUNK  GLA chunk length (default 16; master used 64): the chunked form equals
#                the recurrent one at any length (Spec/Linear.bend)
# Plan start (PLAN set, TRAIN_INIT empty): fresh parameters from PRESET,
# trained on the plan's shards and schedule (bend-plan-windows writes them),
# saving FTC2 checkpoints TRAIN_INIT continues; TRAIN_BATCH must be the
# plan's batch, TRAIN_STEPS defaults to the whole plan (the text and hot
# starts default to 100 steps), OUT to RUN_DIR/ckpt.
# Hot start (TRAIN_INIT set): continue a run from its FTC2 checkpoint
# on its own data and schedule. With TRAIN_NEXT=1 the checkpoint's run
# continues on a NEW plan (PLAN): parameters and optimizer state carry over,
# the step counter goes on (Adam's bias correction stays global), the plan's
# segments start at the checkpoint's step, and the schedule restarts there
# (TRAIN_WARMUP, then cosine to zero over the new plan; TRAIN_LR, TRAIN_WD
# default to the checkpoint's); saves name the new plan as their dataset
# and its total as the old step plus the plan's, so a plain hot start from
# them (no TRAIN_NEXT) resumes the continuation where it was.
# TRAIN_STEPS defaults to the whole new plan.
#   TRAIN_INIT   the checkpoint (parameters, Adam moments, Muon momentum, step)
#   PLAN         master's run plan (plan-*.tsv); RUN_DIR its shards,
#                shard-<k>-<SHARD_SIZE>.corpus (default bpe100m)
#   TRAIN_STEPS  steps to run from the checkpoint's step
#   SAVE_EVERY   save every n global steps (default 1000) and at the end, to
#                OUT-step<N>.checkpoint (FTC2: the same run at a later step)
#   TRAIN_LR, TRAIN_WARMUP, TRAIN_WD, GRAD_CLIP default to the checkpoint's
#   manifest (the schedule's total is always the manifest's)
# EVAL_EVERY / EVAL_WINDOWS validate on each shard's first validation
# windows (master's VALIDATE_EVERY / VALIDATION_WINDOWS), and once before
# the first step. The log lines carry master's fields (step=, lr=,
# train_loss=, train_loss_ema=, gradient_norm=, clipped=, validation_loss=,
# validation_delta=, best_validation_loss=, new_best=, bits_per_byte=)
# plus ms=, tok/s=, remaining= and eta=, each line behind a Mexico City
# timestamp.
#
# The step is a program over one store (bend/Dense): on a CUDA build of the
# Bend2 fork its products run on cuBLAS and its einsums as generated
# kernels; elsewhere every op runs its reference loop.

# Batches ------------------------------------------------------------------

# k micro-batches of mb windows each
def micros.go(k: Nat, +mb: Nat, +ws: List<&2, List<&2, U32>>) -> List<&2, List<&2, List<&2, U32>>>:
  match k:
    case 0n:
      Nil{}
    case 1n+p:
      List.take(&2, List<&2, U32>, ws, mb) <> micros.go(p, mb, List.drop(&2, List<&2, U32>, ws, mb))

def micros(+mb: Nat, +ws: List<&2, List<&2, U32>>) -> List<&2, List<&2, List<&2, U32>>>:
  micros.go(Nat.div(List.length(&2, List<&2, U32>, ws), Nat.max(mb, 1n)), mb, ws)

type Run is Data:
  Run{m: L.Dm, ly: L.Lay, fwd: List<&2, P.Op>, bwd: List<&2, P.Op>, upd: List<&2, P.Op>, mask: Ms.Mask}

def Run.m(+r: Run) -> L.Dm:
  match r:
    case Run{m, ly, f, b, u, k}:
      m

def Run.ly(+r: Run) -> L.Lay:
  match r:
    case Run{m, ly, f, b, u, k}:
      ly

def Run.fwd(+r: Run) -> List<&2, P.Op>:
  match r:
    case Run{m, ly, f, b, u, k}:
      f

def Run.bwd(+r: Run) -> List<&2, P.Op>:
  match r:
    case Run{m, ly, f, b, u, k}:
      b

def Run.upd(+r: Run) -> List<&2, P.Op>:
  match r:
    case Run{m, ly, f, b, u, k}:
      u

# the training targets' weights (TRAIN_MASK, bend/Mask.bend)
def Run.mask(+r: Run) -> Ms.Mask:
  match r:
    case Run{m, ly, f, b, u, k}:
      k

def SL.add(+l0: F32, r: Array<F32> & F32) -> Array<F32> & F32:
  (s, l) = r
  (s, F32.add(l0, l))

def micro.back(+rn: Run, +l0: F32, r: Array<F32> & F32) -> IO(Array<F32> & F32):
  (s, +l) = r
  IO.bind(Array<F32>, Array<F32> & F32, R.run.k(2, Run.bwd(rn), s), (x: Array<F32>) => IO.pure(Array<F32> & F32, (x, F32.add(l0, l))))

def put(mw: List<&2, List<&2, U32>>, +rn: Run, s: Array<F32>) -> Array<F32>:
  Io.put.windows(mw, s, L.Lay.tin(Run.ly(rn)), L.Lay.ttg(Run.ly(rn)), L.Lay.tw(Run.ly(rn)), L.Dm.t(Run.m(rn)))

def put.mask(+mw: List<&2, List<&2, U32>>, +rn: Run, mk: Ms.Mask, s: Array<F32>) -> Array<F32>:
  match mk:
    case Ms.MsOff{}:
      put(mw, rn, s)
    case Ms.MsOn{+ids}:
      Io.put.windows.w(mw, Ms.ms.weights.all(ids, mw), s,
        L.Lay.tin(Run.ly(rn)), L.Lay.ttg(Run.ly(rn)), L.Lay.tw(Run.ly(rn)), L.Dm.t(Run.m(rn)))

# a training micro-batch: its targets weighed as TRAIN_MASK says
def put.train(mw: List<&2, List<&2, U32>>, +rn: Run, s: Array<F32>) -> Array<F32>:
  put.mask(mw, rn, Run.mask(rn), s)

# the program, then one cell of the store read
def run.get1(ops: List<&2, P.Op>, +at: U32, s: Array<F32>) -> IO(Array<F32> & F32):
  IO.bind(Array<F32>, Array<F32> & F32, R.run(ops, s), (x: Array<F32>) => IO.pure(Array<F32> & F32, Io.get1(x, at)))

# the same, the program under key k (Dense/Run.bend's run.k: with
# BEND_GRAPH=1, one CUDA graph, replayed): the training's programs, one key
# each (0 zeroing, 1 forward, 2 backward, 3 update)
def run.get1.k(+k: U32, +ops: List<&2, P.Op>, +at: U32, s: Array<F32>) -> IO(Array<F32> & F32):
  IO.bind(Array<F32>, Array<F32> & F32, R.run.k(k, ops, s), (x: Array<F32>) => IO.pure(Array<F32> & F32, Io.get1(x, at)))

def micro.one(mw: List<&2, List<&2, U32>>, +rn: Run, r: Array<F32> & F32) -> IO(Array<F32> & F32):
  (s, +l0) = r
  IO.bind(Array<F32> & F32, Array<F32> & F32, run.get1.k(1, Run.fwd(rn), L.Lay.lmean(Run.ly(rn)), put.train(mw, rn, s)),
    (x: Array<F32> & F32) => micro.back(rn, l0, x))

# forward then backward over each micro-batch; the losses summed
def micro.go(ms: List<&2, List<&2, List<&2, U32>>>, +rn: Run, r: Array<F32> & F32) -> IO(Array<F32> & F32):
  match ms:
    case Nil{}:
      IO.pure(Array<F32> & F32, r)
    case mw <> t:
      IO.bind(Array<F32> & F32, Array<F32> & F32, micro.one(mw, rn, r), (x: Array<F32> & F32) => micro.go(t, rn, x))

def Out.fin(+loss: F32, r: Array<F32> & F32) -> Array<F32> & F32 & F32:
  (s, n) = r
  (s, loss, n)

# The run's hyperparameters: the schedule (lr, warmup, total), the batch and
# micro-batch, the validation period, the clip norm, tokens per step (for
# throughput) and Adam's betas and epsilon
type Hp is Data:
  Hp{lr: F32, warm: Nat, total: Nat, batch: Nat, every: Nat, mb: Nat, clip: F32, toks: Nat, b1: F32, b2: F32, eps: F32}

def Hp.lr(+h: Hp) -> F32:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      a

def Hp.warm(+h: Hp) -> Nat:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      b

def Hp.total(+h: Hp) -> Nat:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      c

def Hp.batch(+h: Hp) -> Nat:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      d

def Hp.every(+h: Hp) -> Nat:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      e

def Hp.mb(+h: Hp) -> Nat:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      f

def Hp.clip(+h: Hp) -> F32:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      g

def Hp.toks(+h: Hp) -> Nat:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      h

def Hp.b1(+h: Hp) -> F32:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      i

def Hp.b2(+h: Hp) -> F32:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      j

def Hp.eps(+h: Hp) -> F32:
  match h:
    case Hp{a, b, c, d, e, f, g, h, i, j, k}:
      k

# the step's scalars: learning rate, 1 - b1^t, 1 - b2^t
def hyper(+hp: Hp, +ly: L.Lay, +lr: F32, +step: Nat, s: Array<F32>) -> Array<F32>:
  Io.put([lr, F32.sub(1.0, F32.pow(Hp.b1(hp), F32.from_nat(step))), F32.sub(1.0, F32.pow(Hp.b2(hp), F32.from_nat(step)))], s, S.cell.lr(ly))

def step.fin(+rn: Run, +hp: Hp, +lr: F32, +step: Nat, +k: F32, r: Array<F32> & F32) -> IO(Array<F32> & F32 & F32):
  (s, +l) = r
  +ly = Run.ly(rn)
  IO.bind(Array<F32> & F32, Array<F32> & F32 & F32, run.get1.k(3, Run.upd(rn), L.Lay.gnorm(ly), hyper(hp, ly, lr, step, s)),
    (x: Array<F32> & F32) => IO.pure(Array<F32> & F32 & F32, Out.fin(F32.div(l, k), x)))

# one optimizer step: zero the gradients, accumulate the micro-batches,
# clip and update
def train.step(+rn: Run, +hp: Hp, bw: List<&2, List<&2, U32>>, +lr: F32, +step: Nat, s: Array<F32>) -> IO(Array<F32> & F32 & F32):
  +ms = micros(Hp.mb(hp), bw)
  +k = F32.from_nat(List.length(&2, List<&2, List<&2, U32>>, ms))
  do IO<Array<F32> & F32 & F32>:
    s1 : Array<F32> <- R.run.k(0, S.zero.grads(Run.ly(rn)), s)
    r : Array<F32> & F32 <- micro.go(ms, rn, (s1, 0.0))
    step.fin(rn, hp, lr, step, k, r)

def valid.one(mw: List<&2, List<&2, U32>>, +rn: Run, r: Array<F32> & F32) -> IO(Array<F32> & F32):
  (s, +l0) = r
  IO.bind(Array<F32> & F32, Array<F32> & F32, run.get1.k(1, Run.fwd(rn), L.Lay.lmean(Run.ly(rn)), put(mw, rn, s)),
    (x: Array<F32> & F32) => IO.pure(Array<F32> & F32, SL.add(l0, x)))

# validation: the mean loss over whole micro-batches of the windows
def valid.go(ms: List<&2, List<&2, List<&2, U32>>>, +rn: Run, r: Array<F32> & F32) -> IO(Array<F32> & F32):
  match ms:
    case Nil{}:
      IO.pure(Array<F32> & F32, r)
    case mw <> t:
      IO.bind(Array<F32> & F32, Array<F32> & F32, valid.one(mw, rn, r), (x: Array<F32> & F32) => valid.go(t, rn, x))

def valid.fin(+k: Nat, r: Array<F32> & F32) -> Array<F32> & F32:
  (s, l) = r
  (s, F32.div(l, F32.from_nat(Nat.max(k, 1n))))

# the windows padded to whole micro-batches with one-token windows (no
# predictions), as `eval.run` scores them: every window counts.  Cut to whole
# micro-batches instead (`whole`), a shard with fewer validation windows than
# a micro-batch scored none and reported loss 0 (run 2, step 32,250, shard 604:
# 3 windows at micro 4), and best_validation_loss stayed 0 for the rest of
# the run.
def valid.pad(+mb: Nat, +ws: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  +n = List.length(&2, List<&2, U32>, ws)
  List.append(&2, List<&2, U32>, ws, List.replicate(List<&2, U32>, Nat.mod(Nat.sub(mb, Nat.mod(n, mb)), mb), [0]))

def valid(+rn: Run, +mb: Nat, +ws: List<&2, List<&2, U32>>, s: Array<F32>) -> IO(Array<F32> & F32):
  +ms = micros(mb, valid.pad(mb, ws))
  IO.bind(Array<F32> & F32, Array<F32> & F32, valid.go(ms, rn, (s, 0.0)),
    (r: Array<F32> & F32) => IO.pure(Array<F32> & F32, valid.fin(List.length(&2, List<&2, List<&2, U32>>, ms), r)))

# Saving -------------------------------------------------------------------

def render(+c: C.Config, +tok: String, +step: Nat, +xs: List<&2, F32>) -> String:
  "BTC1\n" ++ K.Config.line(c) ++ "\n" ++ tok ++ "\n" ++ Nat.show(step) ++ "\n" ++ Nat.show(List.length(&2, F32, xs))
    ++ K.hex.lines(xs, 0n)

def save(+path: String, +c: C.Config, +tok: String, +step: Nat, +xs: List<&2, F32>) -> IO(Unit):
  do IO<Unit>:
    f : File <- IO.try(File, File.open(path, "w"))
    r : File & Result<&1, &1, U32 & String, Unit> <- File.write(f, render(c, tok, step, xs))
    K.save.fin(r)

# The loop -----------------------------------------------------------------

# Clock --------------------------------------------------------------------

# Every line is stamped in the user's local time, Mexico City (Clock.bend).
def say(+line: String) -> IO(Unit):
  Ck.say(line)

# Progress -----------------------------------------------------------------

# What the log carries between steps: the training-loss EMA (master's
# decay 0.98, seeded by the first loss), the steps and milliseconds run so
# far, and the previous and best validation losses (seen: there is one).
type St is Data:
  St{ema: F32, n: Nat, ms: Nat, prev: F32, seen: Bool, best: F32}

def St.init() -> St:
  St{0.0, 0n, 0n, 0.0, False{}, 0.0}

def St.ema(+st: St) -> F32:
  match st:
    case St{e, n, ms, p, sn, b}:
      e

def ema.next(first: Bool, +ema: F32, +l: F32) -> F32:
  match first:
    case True{}:
      l
    case False{}:
      F32.add(F32.mul(0.98, ema), F32.mul(0.02, l))

# after a step of dt ms with loss l
def St.step(+l: F32, +dt: Nat, st: St) -> St:
  match st:
    case St{ema, +n, ms, p, sn, b}:
      St{ema.next(Nat.is_eq(n, 0n), ema, l), 1n+n, Nat.add(ms, dt), p, sn, b}

# a/b as a percentage, three decimals
def pct(+a: Nat, +b: Nat) -> String:
  F32.show(F32.div(F32.round(F32.mul(100000.0, F32.div(F32.from_nat(a), F32.from_nat(Nat.max(b, 1n))))), 1000.0))

# (large Nat literals expand at compile time, so the constants below are U32)

def hm(+ms: Nat) -> String:
  +s = Nat.div(ms, U32.to_nat(1000))
  Nat.show(Nat.div(s, U32.to_nat(3600))) ++ "h" ++ Nat.show(Nat.div(Nat.mod(s, U32.to_nat(3600)), U32.to_nat(60))) ++ "m"

# master's step line (backend/gpu/Main.hs logTraining) plus the step's
# time and throughput
def step.line(+hp: Hp, +step: Nat, +lr: F32, +l: F32, +g: F32, +dt: Nat, st: St) -> String & St:
  +st2 = St.step(l, dt, st)
  ("step=" ++ Nat.show(step) ++ "/" ++ Nat.show(Hp.total(hp)) ++ " progress=" ++ pct(step, Hp.total(hp)) ++ "%"
    ++ " lr=" ++ F32.show(lr) ++ " train_loss=" ++ F32.show(l) ++ " train_loss_ema=" ++ F32.show(St.ema(st2))
    ++ " gradient_norm=" ++ F32.show(g) ++ " clipped=" ++ Bool.show(F32.is_gt(g, Hp.clip(hp)))
    ++ " ms=" ++ Nat.show(dt) ++ " tok/s=" ++ Nat.show(Nat.div(Nat.mul(Hp.toks(hp), U32.to_nat(1000)), Nat.max(dt, 1n))), st2)

def delta.text(seen: Bool, +prev: F32, +l: F32) -> String:
  match seen:
    case True{}:
      F32.show(F32.sub(l, prev))
    case False{}:
      "na"

def eta.text(none: Bool, +ms: Nat) -> String:
  match none:
    case True{}:
      "na"
    case False{}:
      hm(ms)

# master's validation fields, bits per byte over the validation windows
# (scale), and the time `left` steps take at the mean step time so far
def valid.line(+step: Nat, +l: F32, +scale: F32, +left: Nat, st: St) -> String & St:
  match st:
    case St{ema, +n, +ms, +prev, +seen, +best}:
      +best2 = Bool.pick(F32, Bool.and(seen, F32.is_le(best, l)), best, l)
      ("step=" ++ Nat.show(step) ++ " validation_loss=" ++ F32.show(l) ++ " validation_delta=" ++ delta.text(seen, prev, l)
        ++ " best_validation_loss=" ++ F32.show(best2) ++ " new_best=" ++ Bool.show(Bool.or(Bool.not(seen), F32.is_lt(l, best)))
        ++ " bits_per_byte=" ++ F32.show(F32.mul(l, scale)) ++ " remaining=" ++ Nat.show(left)
        ++ " eta=" ++ eta.text(Nat.is_eq(n, 0n), Nat.mul(Nat.div(ms, Nat.max(n, 1n)), left)), St{ema, n, ms, l, True{}, best2})

def print.st(r: String & St, s: Array<F32>) -> IO(Array<F32> & St):
  (line, st) = r
  do IO<Array<F32> & St>:
    say(line)
    return (s, st)

def loop.print.lg(+hp: Hp, +step2: Nat, +lr: F32, +t0: Nat, s: Array<F32>, lg: F32 & F32, st: St) -> IO(Array<F32> & St):
  (+l, +g) = lg
  do IO<Array<F32> & St>:
    +t1 : Nat <- IO.now()
    print.st(step.line(hp, step2, lr, l, g, Nat.sub(t1, t0), st), s)

def loop.print(+hp: Hp, +step2: Nat, +lr: F32, +t0: Nat, st: St, r: Array<F32> & F32 & F32) -> IO(Array<F32> & St):
  (s, lg) = r
  loop.print.lg(hp, step2, lr, t0, s, lg, st)

def report.valid.print(+step: Nat, +scale: F32, +left: Nat, st: St, r: Array<F32> & F32) -> IO(Array<F32> & St):
  (s, +l) = r
  print.st(valid.line(step, l, scale, left, st), s)

def report.valid.on(on: Bool, +rn: Run, +hp: Hp, +vw: List<&2, List<&2, U32>>, +step: Nat, +scale: F32, +left: Nat,
                    st: St, s: Array<F32>) -> IO(Array<F32> & St):
  match on:
    case True{}:
      IO.bind(Array<F32> & F32, Array<F32> & St, valid(rn, Hp.mb(hp), vw, s),
        (r: Array<F32> & F32) => report.valid.print(step, scale, left, st, r))
    case False{}:
      IO.pure(Array<F32> & St, (s, st))

# validation when asked and there are windows (master skips an empty split)
def report.valid(on: Bool, +rn: Run, +hp: Hp, +vw: List<&2, List<&2, U32>>, +step: Nat, +scale: F32, +left: Nat,
                 st: St, s: Array<F32>) -> IO(Array<F32> & St):
  report.valid.on(Bool.and(on, Nat.is_lt(0n, List.length(&2, List<&2, U32>, vw))), rn, hp, vw, step, scale, left, st, s)

def report.valid.r(on: Bool, +rn: Run, +hp: Hp, +vw: List<&2, List<&2, U32>>, +step: Nat, +scale: F32, +left: Nat,
                   r: Array<F32> & St) -> IO(Array<F32> & St):
  (s, st) = r
  report.valid(on, rn, hp, vw, step, scale, left, st, s)

# bits per byte of a mean loss over these windows: predictions / (bytes the
# ordinary targets decode to . ln 2) (master's bitsPerByteScale)
def bpb.scale(+b: Tk.Bpe, +ws: List<&2, List<&2, U32>>) -> F32:
  F32.div(F32.from_nat(Ev.all.predictions(ws)), F32.mul(F32.from_nat(Nat.max(Ev.all.bytes(b, ws), 1n)), F32.log(2.0)))

# The loop -----------------------------------------------------------------

def loop(n: Nat, +rn: Run, +hp: Hp, +ws: List<&2, List<&2, U32>>, +nw: Nat, +vw: List<&2, List<&2, U32>>,
         +scale: F32, +step: Nat, r: Array<F32> & St) -> IO(Array<F32> & St):
  match n:
    case 0n:
      IO.pure(Array<F32> & St, r)
    case 1n+p:
      (s, st) = r
      +step2 = {1n+step : Nat}
      +lr = O.lr.at(Hp.lr(hp), step2, Hp.warm(hp), Hp.total(hp))
      +every = Hp.every(hp)
      do IO<Array<F32> & St>:
        +t0 : Nat <- IO.now()
        o : Array<F32> & F32 & F32 <- train.step(rn, hp, Tr.batch.at(ws, nw, step, Hp.batch(hp)), lr, step2, s)
        r2 : Array<F32> & St <- loop.print(hp, step2, lr, t0, st, o)
        r3 : Array<F32> & St <- report.valid.r(Bool.or(Nat.is_eq(step2, Hp.total(hp)),
          Bool.and(Nat.is_lt(0n, every), Nat.is_eq(Nat.mod(step2, Nat.max(every, 1n)), 0n))), rn, hp, vw, step2, scale,
          Nat.sub(Hp.total(hp), step2), r2)
        loop(p, rn, hp, ws, nw, vw, scale, step2, r3)

def params.fin(r: Array<F32> & List<&2, F32>) -> List<&2, F32>:
  (s, xs) = r
  xs

def finish.save(+c: C.Config, +tok: Tr.Tok, +steps: Nat, +out: String, +rn: Run, s: Array<F32>) -> IO(Unit):
  do IO<Unit>:
    save(out, c, Tr.Tok.id(tok), steps, params.fin(Io.get(U32.to_nat(L.Lay.params(Run.ly(rn))), s, 0)))
    say("wrote " ++ out)

# OUT empty: no checkpoint
def finish.if(skip: Bool, +c: C.Config, +tok: Tr.Tok, +steps: Nat, +out: String, +rn: Run, s: Array<F32>) -> IO(Unit):
  match skip:
    case True{}:
      IO.pure(Unit, Unit{})
    case False{}:
      finish.save(c, tok, steps, out, rn, s)

def finish(+c: C.Config, +tok: Tr.Tok, +steps: Nat, +out: String, +rn: Run, r: Array<F32> & St) -> IO(Unit):
  (s, st) = r
  finish.if(String.is_empty(out), c, tok, steps, out, rn, s)

# One Array<F32> holds the store, at most 2^31 floats; Lay.of's U32 offsets
# would wrap silently past 2^32, so the exact size (Lay.floats) is checked
# before anything is laid out in memory.
def store.check.if(ok: Bool, +floats: Nat, +mb: Nat) -> IO(Unit):
  match ok:
    case True{}:
      IO.pure(Unit, Unit{})
    case False{}:
      IO.die(Unit, 1, "train (dense): the store would be " ++ Nat.show(floats) ++ " floats at micro-batch " ++ Nat.show(mb)
        ++ "; one array holds at most 2^31 = 2147483648: lower TRAIN_MICRO")

def store.check(+c: C.Config, +mb: Nat, +chunk: Nat) -> IO(Unit):
  store.check.if(L.Lay.fits(c, mb, chunk), L.Lay.floats(c, mb, chunk), mb)

# The store, every cell 0.0: Array.new(F32, Lay.depth, 0.0), zeroed by the
# device that runs the steps (BulkIo.bend bk.zeros, 2026-12-09: on a GPU
# Array.new's writes from the CPU went through the driver's fault handler
# page by page, 2^31 cells at run 9's size, before step 1).
def store.new(+ly: L.Lay) -> IO(Array<F32>):
  BI.bk.zeros(U32.from_nat(L.Lay.depth(ly)))

# the micro-batches of a step are whole: a micro-batch that does not divide
# the batch would silently drop the windows past the last whole one
def micro.check.if(ok: Bool, +batch: Nat, +mb: Nat) -> IO(Unit):
  match ok:
    case True{}:
      IO.pure(Unit, Unit{})
    case False{}:
      IO.die(Unit, 1, "train (dense): the micro-batch (" ++ Nat.show(mb) ++ ") must divide the batch (" ++ Nat.show(batch) ++ ")")

def micro.check(+batch: Nat, +mb: Nat) -> IO(Unit):
  micro.check.if(Nat.is_eq(Nat.mod(batch, Nat.max(mb, 1n)), 0n), batch, mb)

# a micro-batch's backward: Step.bend's, its zeros deferred (Dense/Zero.bend),
# then rewritten by its live cells (Dense/Live.bend; tests/live.bend: every
# cell the trainer reads afterwards bit for bit)
def bwd.of(+m: L.Dm, +ly: L.Lay, +seed: F32) -> List<&2, P.Op>:
  Lv.opt(S.fwd(m, ly), L.Lay.g(ly), L.Lay.tin(ly), L.Lay.x0(ly), L.Lay.ws(ly), L.Lay.sc(ly), L.Lay.m(ly), L.Dm.v(m), Zr.defer(S.bwd(m, ly, seed)))

def run(+c: C.Config, +tok: Tr.Tok, +text: List<&2, U32>, +hp: Hp, +muon: Bool, +mu: F32, +wd: F32, +clip: F32,
        +steps: Nat, +out: String, +evals: Nat, +chunk: Nat) -> IO(Unit):
  +sp = D.split(D.encode.all(Tr.Tok.b(tok), D.documents(text)))
  +train = D.all.windows(C.Config.ctx(c), Tr.split.train(sp))
  +vw = List.take(&2, List<&2, U32>, D.all.windows(C.Config.ctx(c), Tr.split.valid(sp)), evals)
  +nw = List.length(&2, List<&2, U32>, train)
  +m = L.Dm.of.cc(c, Hp.mb(hp), U32.from_nat(chunk))
  +ly = L.Lay.of(c, m)
  +rn = {Run{m, ly, S.fwd(m, ly), bwd.of(m, ly, F32.div(1.0, F32.from_nat(Nat.div(Hp.batch(hp), Hp.mb(hp))))),
            Bt.update(muon, ly, S.Hy{Hp.b1(hp), Hp.b2(hp), Hp.eps(hp), wd, mu}, m, clip), Ms.MsOff{}} : Run}
  +scale = bpb.scale(Tr.Tok.b(tok), vw)
  do IO<Unit>:
    micro.check(Hp.batch(hp), Hp.mb(hp))
    store.check(c, Hp.mb(hp), chunk)
    say("train (dense): " ++ C.Config.model_id(c))
    say("tokenizer " ++ Tr.Tok.id(tok) ++ "; " ++ Nat.show(nw) ++ " training windows, " ++ Nat.show(List.length(&2, List<&2, U32>, vw))
      ++ " validation windows; micro-batch " ++ Nat.show(Hp.mb(hp)) ++ ", store " ++ U32.show(L.Lay.total(ly)) ++ " floats")
    s0 : Array<F32> <- store.new(ly)
    r0 : Array<F32> & St <- report.valid(True{}, rn, hp, vw, 0n, scale, steps, St.init(),
      Io.put(K.Weights.flat(I.init(c)), s0, 0))
    r1 : Array<F32> & St <- loop(steps, rn, hp, train, Nat.max(nw, 1n), vw, scale, 0n, r0)
    finish(c, tok, steps, out, rn, r1)

def start(+tokf: String, +pre: String, +steps_s: String, +batch_s: String, +micro_s: String, +lr_s: String, +wd_s: String,
          +warm_s: String, +opt: String, +mu_s: String, +clip_s: String, +every_s: String, +evals_s: String, +out: String,
          +chunk_s: String, +text: List<&2, U32>, +tb: List<&2, U32>) -> IO(Unit):
  +steps = Tr.nat.or(steps_s, 100n)
  +batch = Tr.nat.or(batch_s, 4n)
  +mb = Tr.nat.or(micro_s, Nat.min(batch, 32n))
  +c = Tr.preset(pre)
  +clip = Tr.f32.or(clip_s, 1.0)
  run(c, Tr.tok.of(tokf, tb), text,
      Hp{Tr.f32.or(lr_s, 3.0e-4), Nat.min(Tr.nat.or(warm_s, 100n), steps), steps, batch, Tr.nat.or(every_s, 0n), mb,
         clip, Nat.mul(batch, C.Config.ctx(c)), 0.9, 0.999, 1.0e-8},
      String.eq(opt, "muon"), Tr.f32.or(mu_s, 0.95), Tr.f32.or(wd_s, 0.01), clip,
      steps, out, Tr.nat.or(evals_s, 16n), Tr.nat.or(chunk_s, 16n))

# Hot start ----------------------------------------------------------------

type Hs is Data:
  Hs{src: Dk.Src, out: String, every: Nat, stop: Nat, dir: String, size: String, evals: Nat, tok: Tr.Tok, ctx: Nat, base: Nat}

def Hs.src(+h: Hs) -> Dk.Src:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      a

def Hs.out(+h: Hs) -> String:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      b

def Hs.every(+h: Hs) -> Nat:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      c

def Hs.stop(+h: Hs) -> Nat:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      d

def Hs.dir(+h: Hs) -> String:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      e

def Hs.size(+h: Hs) -> String:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      f

def Hs.evals(+h: Hs) -> Nat:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      g

def Hs.tok(+h: Hs) -> Tr.Tok:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      t

def Hs.ctx(+h: Hs) -> Nat:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      x

# the step the schedule counts from: 0, or the checkpoint's step when a run
# continues on a new plan (TRAIN_NEXT)
def Hs.base(+h: Hs) -> Nat:
  match h:
    case Hs{a, b, c, d, e, f, g, t, x, z}:
      z

def hot.path(+hs: Hs, +step: Nat) -> String:
  Hs.out(hs) ++ "-step" ++ Nat.show(step) ++ ".checkpoint"

def hot.save(+hs: Hs, +rn: Run, +muon: Bool, +step: Nat, s: Array<F32>) -> IO(Array<F32>):
  +path = hot.path(hs, step)
  do IO<Array<F32>>:
    +t0 : Nat <- IO.now()
    s2 : Array<F32> <- Dk.save(path, Hs.src(hs), step, Run.ly(rn), Run.m(rn), muon, s)
    +t1 : Nat <- IO.now()
    say("saved " ++ path ++ " (" ++ Nat.show(Nat.sub(t1, t0)) ++ " ms)")
    return s2

def hot.save.if(on: Bool, +hs: Hs, +rn: Run, +muon: Bool, +step: Nat, s: Array<F32>) -> IO(Array<F32>):
  match on:
    case True{}:
      hot.save(hs, rn, muon, step, s)
    case False{}:
      IO.pure(Array<F32>, s)

def hot.save.r(on: Bool, +hs: Hs, +rn: Run, +muon: Bool, +step: Nat, r: Array<F32> & St) -> IO(Array<F32> & St):
  (s, st) = r
  do IO<Array<F32> & St>:
    s2 : Array<F32> <- hot.save.if(on, hs, rn, muon, step, s)
    return (s2, st)

def every.at(+every: Nat, +step: Nat) -> Bool:
  Bool.and(Nat.is_lt(0n, every), Nat.is_eq(Nat.mod(step, Nat.max(every, 1n)), 0n))

def ws.put(+w: List<&2, U32>, r: List<&2, List<&2, U32>> & List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>> & List<&2, List<&2, U32>>:
  (a, b) = r
  (w <> a, b)

# the first k windows and the rest, in one pass
def ws.split(k: Nat, xs: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>> & List<&2, List<&2, U32>>:
  match k xs:
    case 0n _:
      (Nil{}, xs)
    case 1n+p Nil{}:
      (Nil{}, Nil{})
    case 1n+p +w <> t:
      ws.put(w, ws.split(p, t))

def batch.fill(short: Bool, +need: Nat, +head: List<&2, List<&2, U32>>, bt: List<&2, List<&2, U32>>,
               rest: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>> & List<&2, List<&2, U32>>:
  match short:
    case False{}:
      (bt, rest)
    case True{}:
      (List.append(&2, List<&2, U32>, bt, List.take(&2, List<&2, U32>, head, need)), Nil{})

def batch.fin(+b: Nat, +head: List<&2, List<&2, U32>>, r: List<&2, List<&2, U32>> & List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>> & List<&2, List<&2, U32>>:
  (+bt, rest) = r
  +k = List.length(&2, List<&2, U32>, bt)
  batch.fill(Nat.is_lt(k, b), Nat.sub(b, k), head, bt, rest)

# The next batch in epoch order: master's positions ((s - start - 1)·b + i)
# mod n are consecutive, so the windows are consumed in order; only the
# segment's last batch runs off the end and wraps to the first windows.
def batch.next(+b: Nat, +head: List<&2, List<&2, U32>>, rest: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>> & List<&2, List<&2, U32>>:
  batch.fin(b, head, ws.split(b, rest))

# n steps of one segment: br is this step's batch and the segment's windows
# after it, head the segment's first windows (for the final wrap)
def loop.hot(n: Nat, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +head: List<&2, List<&2, U32>>,
             +vw: List<&2, List<&2, U32>>, +scale: F32, +step: Nat, br: List<&2, List<&2, U32>> & List<&2, List<&2, U32>>,
             r: Array<F32> & St) -> IO(Array<F32> & St):
  match n:
    case 0n:
      IO.pure(Array<F32> & St, r)
    case 1n+p:
      (bw, rest) = br
      (s, st) = r
      +step2 = {1n+step : Nat}
      +lr = O.lr.at(Hp.lr(hp), Nat.sub(step2, Hs.base(hs)), Hp.warm(hp), Nat.sub(Hp.total(hp), Hs.base(hs)))
      do IO<Array<F32> & St>:
        +t0 : Nat <- IO.now()
        o : Array<F32> & F32 & F32 <- train.step(rn, hp, bw, lr, step2, s)
        r2 : Array<F32> & St <- loop.print(hp, step2, lr, t0, st, o)
        r3 : Array<F32> & St <- report.valid.r(every.at(Hp.every(hp), step2), rn, hp, vw, step2, scale, Nat.sub(Hs.stop(hs), step2), r2)
        r4 : Array<F32> & St <- hot.save.r(Bool.or(every.at(Hs.every(hs), step2), Nat.is_eq(step2, Hs.stop(hs))), hs, rn, muon, step2, r3)
        loop.hot(p, rn, hp, hs, muon, head, vw, scale, step2, batch.next(Hp.batch(hp), head, rest), r4)

def seg.check(ok: Bool, +why: String) -> IO(Unit):
  match ok:
    case True{}:
      IO.pure(Unit, Unit{})
    case False{}:
      Dk.fail.if(why)

def seg.fin(r: Array<F32> & St, +step: Nat) -> Array<F32> & St & Nat:
  (s, st) = r
  {(s, st, step) : Array<F32> & St & Nat}

# VALID_CORPUS (the user, 11-14: "A fixed validation set kept out of the
# corpus.  R6's readings during training come from whichever shard it's on,
# so they tell us nothing"): an FTCC corpus of one-context windows, as a
# shard is (bend-windows), whose text no shard holds; every segment's
# validation is its first EVALS windows, so each reading is on the same text
# and new_best means better on it.  Unset: the segment's own held-out windows
# (Pl.valid), as before.
def valid.fixed.of(+co: Cc.Corpus, +path: String, +ctx: Nat, +evals: Nat, +tid: String) -> IO(List<&2, List<&2, U32>>):
  +vw = List.take(&2, List<&2, U32>, D.all.windows(ctx, Cc.Corpus.docs(co)), evals)
  do IO<List<&2, List<&2, U32>>>:
    u : Unit <- Dk.fail.if(Cc.Corpus.problem(co, tid))
    u2 : Unit <- seg.check(Nat.is_lt(0n, List.length(&2, List<&2, U32>, vw)), "VALID_CORPUS has no window")
    say("validation: " ++ Nat.show(List.length(&2, List<&2, U32>, vw)) ++ " fixed windows of " ++ path)
    return vw

def valid.fixed.if(none: Bool, +path: String, +ctx: Nat, +evals: Nat, +tid: String, +own: List<&2, List<&2, U32>>) -> IO(List<&2, List<&2, U32>>):
  match none:
    case True{}:
      IO.pure(List<&2, List<&2, U32>>, own)
    case False{}:
      do IO<List<&2, List<&2, U32>>>:
        +xs : List<&2, U32> <- B.Bytes.read_all(path)
        valid.fixed.of(Cc.corpus(xs), path, ctx, evals, tid)

def valid.fixed(+path: String, +ctx: Nat, +evals: Nat, +tid: String, +own: List<&2, List<&2, U32>>) -> IO(List<&2, List<&2, U32>>):
  valid.fixed.if(String.is_empty(path), path, ctx, evals, tid, own)

# one segment's shard: its epoch windows, checked against the plan's count
# as master checks it, then the segment's steps up to the stop
# (vw: the validation windows)
def seg.train.v(+seg: Pl.Seg, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, +co: Cc.Corpus, +step: Nat,
                +vw: List<&2, List<&2, U32>>, r: Array<F32> & St) -> IO(Array<F32> & St & Nat):
  (s, st) = r
  +ctx = Hs.ctx(hs)
  +docs = Cc.Corpus.docs(co)
  +ws = Pl.epoch(ctx, Pl.Seg.offset(seg), docs)
  +nw = List.length(&2, List<&2, U32>, ws)
  +n = Nat.sub(Nat.min(Pl.Seg.end(seg), Hs.stop(hs)), step)
  +scale = bpb.scale(Tr.Tok.b(Hs.tok(hs)), vw)
  do IO<Array<F32> & St & Nat>:
    u0 : Unit <- Dk.fail.if(Cc.Corpus.problem(co, Tr.Tok.id(Hs.tok(hs))))
    u1 : Unit <- seg.check(String.eq(Cc.Corpus.dataset(co), Pl.Seg.id(seg)), "segment corpus identity does not match the run plan")
    u2 : Unit <- seg.check(Nat.is_eq(nw, Pl.Seg.tw(seg)), "segment training windows (" ++ Nat.show(nw) ++ ") differ from the plan's")
    say("shard " ++ Nat.show(Pl.Seg.index(seg)) ++ ": " ++ Nat.show(nw) ++ " training windows, global "
      ++ Nat.show(Pl.Seg.start(seg)) ++ ".." ++ Nat.show(Pl.Seg.end(seg)) ++ "; running " ++ Nat.show(step) ++ ".." ++ Nat.show(Nat.add(step, n)))
    r1 : Array<F32> & St <- report.valid(first, rn, hp, vw, step, scale, n, st, s)
    r2 : Array<F32> & St <- loop.hot(n, rn, hp, hs, muon, List.take(&2, List<&2, U32>, ws, Hp.batch(hp)), vw, scale, step,
      batch.next(Hp.batch(hp), List.take(&2, List<&2, U32>, ws, Hp.batch(hp)),
        List.drop(&2, List<&2, U32>, ws, Nat.mod(Nat.mul(Nat.sub(step, Pl.Seg.start(seg)), Hp.batch(hp)), Nat.max(nw, 1n)))), r1)
    return seg.fin(r2, Nat.add(step, n))

def seg.train(+seg: Pl.Seg, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, +co: Cc.Corpus, +step: Nat,
              r: Array<F32> & St) -> IO(Array<F32> & St & Nat):
  +ctx = Hs.ctx(hs)
  +own = Pl.valid(ctx, Pl.Seg.offset(seg), Hs.evals(hs), Cc.Corpus.docs(co))
  do IO<Array<F32> & St & Nat>:
    +vp : String <- Tr.env("VALID_CORPUS", "")
    +vw : List<&2, List<&2, U32>> <- valid.fixed(vp, ctx, Hs.evals(hs), Tr.Tok.id(Hs.tok(hs)), own)
    seg.train.v(seg, rn, hp, hs, muon, first, co, step, vw, r)

def shard.path(+hs: Hs, +seg: Pl.Seg) -> String:
  Hs.dir(hs) ++ "/shard-" ++ Nat.show(Pl.Seg.index(seg)) ++ "-" ++ Hs.size(hs) ++ ".corpus"

def seg.read(+seg: Pl.Seg, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, +t0: Nat, +co: Cc.Corpus, +step: Nat,
             r: Array<F32> & St) -> IO(Array<F32> & St & Nat):
  do IO<Array<F32> & St & Nat>:
    +t1 : Nat <- IO.now()
    say("parsed (" ++ Nat.show(Nat.sub(t1, t0)) ++ " ms)")
    seg.train(seg, rn, hp, hs, muon, first, co, step, r)

def seg.run.if(go: Bool, +seg: Pl.Seg, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, +step: Nat,
               r: Array<F32> & St) -> IO(Array<F32> & St & Nat):
  match go:
    case False{}:
      IO.pure(Array<F32> & St & Nat, seg.fin(r, step))
    case True{}:
      do IO<Array<F32> & St & Nat>:
        +t0 : Nat <- IO.now()
        say("reading " ++ shard.path(hs, seg))
        +xs : List<&2, U32> <- B.Bytes.read_all(shard.path(hs, seg))
        seg.read(seg, rn, hp, hs, muon, first, t0, Cc.corpus(xs), step, r)

def seg.run.at(+step: Nat, +seg: Pl.Seg, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, r: Array<F32> & St) -> IO(Array<F32> & St & Nat):
  seg.run.if(Nat.is_lt(step, Hs.stop(hs)), seg, rn, hp, hs, muon, first, step, r)

def seg.run(+seg: Pl.Seg, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, r: Array<F32> & St & Nat) -> IO(Array<F32> & St & Nat):
  (s, st, step) = r
  seg.run.at(step, seg, rn, hp, hs, muon, first, {(s, st) : Array<F32> & St})

def segs.go(ss: List<&2, Pl.Seg>, +rn: Run, +hp: Hp, +hs: Hs, +muon: Bool, +first: Bool, r: Array<F32> & St & Nat) -> IO(Array<F32> & St & Nat):
  match ss:
    case Nil{}:
      IO.pure(Array<F32> & St & Nat, r)
    case +seg <> t:
      do IO<Array<F32> & St & Nat>:
        r2 : Array<F32> & St & Nat <- seg.run(seg, rn, hp, hs, muon, first, r)
        segs.go(t, rn, hp, hs, muon, False{}, r2)

def hot.fin(r: Array<F32> & St & Nat) -> IO(Unit):
  (s, st, step) = r
  say("done at step " ++ Nat.show(step))

def run.hot.mk(+c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +hp: Hp, +muon: Bool, +mu: F32, +clip: F32, +wd: F32,
               +hs: Hs, +chunk: Nat, +mk: Ms.Mask, s: Array<F32>) -> IO(Unit):
  +m = L.Dm.of.cc(c, Hp.mb(hp), U32.from_nat(chunk))
  +ly = L.Lay.of(c, m)
  +rn = {Run{m, ly, S.fwd(m, ly), bwd.of(m, ly, F32.div(1.0, F32.from_nat(Nat.div(Hp.batch(hp), Hp.mb(hp))))),
            Bt.update(muon, ly, S.Hy{Hp.b1(hp), Hp.b2(hp), Hp.eps(hp), wd, mu}, m, clip), mk} : Run}
  +step0 = Dk.Src.step(Hs.src(hs))
  +ss = Pl.remaining(Pl.shift(Pl.parse(plan), Hs.base(hs)), step0)
  do IO<Unit>:
    say("train (dense, hot start): " ++ C.Config.model_id(c) ++ " from step " ++ Nat.show(step0) ++ " to " ++ Nat.show(Hs.stop(hs))
      ++ " of " ++ Nat.show(Hp.total(hp)) ++ "; lr " ++ F32.show(Hp.lr(hp)) ++ ", warmup " ++ Nat.show(Hp.warm(hp))
      ++ ", " ++ Bool.pick(String, muon, "Muon", "AdamW") ++ ", clip " ++ F32.show(clip)
      ++ ", micro-batch " ++ Nat.show(Hp.mb(hp)) ++ ", " ++ Nat.show(List.length(&2, Pl.Seg, ss)) ++ " segments left")
    r : Array<F32> & St & Nat <- segs.go(ss, rn, hp, hs, muon, True{}, {(s, St.init(), step0) : Array<F32> & St & Nat})
    hot.fin(r)

# announced when on, so a run without it logs as before
def mask.say(+mk: Ms.Mask) -> IO(Unit):
  match mk:
    case Ms.MsOff{}:
      IO.pure(Unit, Unit{})
    case Ms.MsOn{ids}:
      say("training targets: " ++ Ms.ms.name(mk))

# TRAIN_MASK (bend/Mask.bend): unset, every target weighs 1; `kinds`, a
# tool's echo and a given attempt weigh 0
def run.hot.mask(+c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +hp: Hp, +muon: Bool, +mu: F32, +clip: F32, +wd: F32,
                 +hs: Hs, +chunk: Nat, m: Maybe<&2, Ms.Mask>, s: Array<F32>) -> IO(Unit):
  match m:
    case None{}:
      IO.die(Unit, 1, "train (dense): TRAIN_MASK is unset or `kinds` (and `kinds` needs a tokenizer whose newline is one token)")
    case Some{+mk}:
      do IO<Unit>:
        mask.say(mk)
        run.hot.mk(c, tok, plan, hp, muon, mu, clip, wd, hs, chunk, mk, s)

def run.hot(+c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +hp: Hp, +muon: Bool, +mu: F32, +clip: F32, +wd: F32,
            +hs: Hs, +chunk: Nat, s: Array<F32>) -> IO(Unit):
  do IO<Unit>:
    +mk : String <- Tr.env("TRAIN_MASK", "")
    run.hot.mask(c, tok, plan, hp, muon, mu, clip, wd, hs, chunk, Ms.ms.of(mk, Tr.Tok.b(tok)), s)

# Evaluate (EVAL_CORPUS set): master's `evaluate` on the dense forward. Every
# document's full windows (no split) are scored; the loss is the mean over
# windows (all full, so the mean over predictions), and bits per byte scale
# it by predictions / (bytes the ordinary targets decode to · ln 2).

def pad.to(+mb: Nat, +ws: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  +n = List.length(&2, List<&2, U32>, ws)
  List.append(&2, List<&2, U32>, ws, List.replicate(List<&2, U32>, Nat.mod(Nat.sub(mb, Nat.mod(n, mb)), mb), [0]))

def real(ws: List<&2, List<&2, U32>>) -> Nat:
  match ws:
    case Nil{}:
      0n
    case +w <> t:
      Nat.add(Bool.pick(Nat, Nat.is_lt(1n, List.length(&2, U32, w)), 1n, 0n), real(t))

# The scores so far: the weighted sum of micro-batch losses, the weight
# (windows; under EVAL_MASK, weighted targets), each micro-batch's mean
# loss (newest first: EVAL_LINES prints them)
type Ea is Data:
  Ea{sum: F32, n: Nat, ls: List<&2, F32>}

def Ea.add(+k: Nat, +l: F32, a: Ea) -> Ea:
  match a:
    case Ea{+sum, +n, ls}:
      Ea{F32.add(sum, F32.mul(l, F32.from_nat(k))), Nat.add(n, k), l <> ls}

# a micro-batch whose weight is 0 (no target the mask keeps) adds nothing:
# its mean is 0/0
def eval.add.if(none: Bool, +k: Nat, +l: F32, a: Ea) -> Ea:
  match none:
    case True{}:
      a
    case False{}:
      Ea.add(k, l, a)

def eval.add(+k: Nat, +a: Ea, r: Array<F32> & F32) -> Array<F32> & Ea:
  (s, +l) = r
  (s, eval.add.if(Nat.is_eq(k, 0n), k, l, a))

# EVAL_MASK=kinds: only the targets a TRAIN_MASK=kinds run trains on count
# (a transcript's tool echoes, its given attempts and ana's rejected tries
# weigh 0, Mask.bend), so a masked run is not charged for text it never
# learned to write (run 2 is masked, run 1 was not). A micro-batch's loss is
# then the mean over its weighted targets and weighs their number; bits per
# byte scale the mean by those targets / the bytes they decode to.
def eval.wcount(ws: List<&2, F32>) -> Nat:
  match ws:
    case Nil{}:
      0n
    case +w <> t:
      Nat.add(Bool.pick(Nat, F32.is_eq(w, 1.0), 1n, 0n), eval.wcount(t))

def eval.wbytes(+b: Tk.Bpe, ys: List<&2, U32>, ws: List<&2, F32>) -> Nat:
  match ys ws:
    case +y <> yt +w <> wt:
      Nat.add(Bool.pick(Nat, F32.is_eq(w, 1.0), Ev.target.bytes.one(U32.is_ge(y, 2), b, y), 0n), eval.wbytes(b, yt, wt))
    case _ _:
      0n

# a micro-batch's weight: its real windows, or its weighted targets
def eval.weight(+mk: Ms.Mask, mw: List<&2, List<&2, U32>>) -> Nat:
  match mk:
    case Ms.MsOff{}:
      real(mw)
    case Ms.MsOn{+ids}:
      eval.wcount(List.concat(&2, F32, Ms.ms.weights.all(ids, mw)))

def eval.counts.on(+ids: Ms.Ids, +b: Tk.Bpe, ws: List<&2, List<&2, U32>>, +p: Nat, +y: Nat) -> Nat & Nat:
  match ws:
    case Nil{}:
      (p, y)
    case +w <> t:
      +wt = Ms.ms.weights(ids, w)
      eval.counts.on(ids, b, t, Nat.add(p, eval.wcount(wt)), Nat.add(y, eval.wbytes(b, List.drop(&2, U32, w, 1n), wt)))

# predictions and bytes the scale counts: all ordinary targets, or the
# weighted ones
def eval.counts(+mk: Ms.Mask, +b: Tk.Bpe, +ws: List<&2, List<&2, U32>>) -> Nat & Nat:
  match mk:
    case Ms.MsOff{}:
      (Ev.all.predictions(ws), Ev.all.bytes(b, ws))
    case Ms.MsOn{+ids}:
      eval.counts.on(ids, b, ws, 0n, 0n)

def eval.one(+mw: List<&2, List<&2, U32>>, +rn: Run, r: Array<F32> & Ea) -> IO(Array<F32> & Ea):
  (s, +a) = r
  +k = eval.weight(Run.mask(rn), mw)
  IO.bind(Array<F32> & F32, Array<F32> & Ea, run.get1(Run.fwd(rn), L.Lay.lmean(Run.ly(rn)), put.mask(mw, rn, Run.mask(rn), s)),
    (x: Array<F32> & F32) => IO.pure(Array<F32> & Ea, eval.add(k, a, x)))

def eval.go(ms: List<&2, List<&2, List<&2, U32>>>, +rn: Run, r: Array<F32> & Ea) -> IO(Array<F32> & Ea):
  match ms:
    case Nil{}:
      IO.pure(Array<F32> & Ea, r)
    case mw <> t:
      IO.bind(Array<F32> & Ea, Array<F32> & Ea, eval.one(mw, rn, r), (x: Array<F32> & Ea) => eval.go(t, rn, x))

# EVAL_LINES=1: each micro-batch's mean loss, in order (TRAIN_MICRO=1: each
# window's, for paired comparisons between checkpoints on one corpus)
def eval.lines(ls: List<&2, F32>, +i: Nat) -> IO(Unit):
  match ls:
    case Nil{}:
      IO.pure(Unit, Unit{})
    case +l <> t:
      do IO<Unit>:
        say("micro " ++ Nat.show(i) ++ " loss " ++ F32.show(l))
        eval.lines(t, 1n+i)

def eval.lines.if(on: Bool, ls: List<&2, F32>) -> IO(Unit):
  match on:
    case True{}:
      eval.lines(List.reverse(&2, F32, ls), 0n)
    case False{}:
      IO.pure(Unit, Unit{})

def eval.print(+lines: Bool, +masked: Bool, +scale: F32, +preds: Nat, +bytes: Nat, a: Ea) -> IO(Unit):
  match a:
    case Ea{+sum, +n, ls}:
      +loss = F32.div(sum, F32.from_nat(Nat.max(n, 1n)))
      do IO<Unit>:
        eval.lines.if(lines, ls)
        say(Bool.pick(String, masked, "weighted targets: ", "windows: ") ++ Nat.show(n) ++ "  predictions: " ++ Nat.show(preds) ++ "  bytes: " ++ Nat.show(bytes))
        say("loss: " ++ F32.show(loss) ++ " nats/token")
        say("bits_per_byte: " ++ F32.show(F32.mul(loss, scale)))

def eval.fin(+lines: Bool, +masked: Bool, +scale: F32, +preds: Nat, +bytes: Nat, r: Array<F32> & Ea) -> IO(Unit):
  (s, a) = r
  eval.print(lines, masked, scale, preds, bytes, a)

def eval.masked(+mk: Ms.Mask) -> Bool:
  match mk:
    case Ms.MsOff{}:
      False{}
    case Ms.MsOn{ids}:
      True{}

def eval.mask.of(m: Maybe<&2, Ms.Mask>) -> IO(Ms.Mask):
  match m:
    case Some{+mk}:
      IO.pure(Ms.Mask, mk)
    case None{}:
      IO.die(Ms.Mask, 1, "evaluate (dense): EVAL_MASK must be unset or kinds (and the tokenizer's newline one token)")

def eval.run.scored(+c: C.Config, +tok: Tr.Tok, +mb: Nat, +chunk: Nat, +path: String, +co: Cc.Corpus, +ws: List<&2, List<&2, U32>>,
                    +mk: Ms.Mask, +lines: Bool, s: Array<F32>, +src: Dk.Src, pb: Nat & Nat) -> IO(Unit):
  (+preds, +bytes) = pb
  +m = L.Dm.of.cc(c, mb, U32.from_nat(chunk))
  +ly = L.Lay.of(c, m)
  +rn = {Run{m, ly, S.fwd(m, ly), Nil{}, Nil{}, mk} : Run}
  +scale = F32.div(F32.from_nat(preds), F32.mul(F32.from_nat(Nat.max(bytes, 1n)), F32.log(2.0)))
  do IO<Unit>:
    u : Unit <- Dk.fail.if(Cc.Corpus.problem(co, Tr.Tok.id(tok)))
    say("evaluate (dense): step " ++ Nat.show(Dk.Src.step(src)) ++ " on " ++ path ++ " (" ++ Cc.Corpus.dataset(co) ++ ")" ++ Bool.pick(String, eval.masked(mk), ", " ++ Ms.ms.name(mk), ""))
    r : Array<F32> & Ea <- eval.go(micros(mb, pad.to(mb, ws)), rn, (s, Ea{0.0, 0n, Nil{}}))
    eval.fin(lines, eval.masked(mk), scale, preds, bytes, r)

def eval.run.go(+c: C.Config, +tok: Tr.Tok, +mb: Nat, +chunk: Nat, +path: String, +limit: Nat, +xs: List<&2, U32>,
                +mk: Ms.Mask, +lines: Bool, r: Array<F32> & Dk.Src) -> IO(Unit):
  (s, +src) = r
  +co = Cc.corpus(xs)
  +all = D.all.windows(C.Config.ctx(c), Cc.Corpus.docs(co))
  +ws = Bool.pick(List<&2, List<&2, U32>>, Nat.is_eq(limit, 0n), all, List.take(&2, List<&2, U32>, all, limit))
  eval.run.scored(c, tok, mb, chunk, path, co, ws, mk, lines, s, src, eval.counts(mk, Tr.Tok.b(tok), ws))

def eval.run(+c: C.Config, +tok: Tr.Tok, +mb: Nat, +chunk: Nat, +path: String, +limit: Nat, +xs: List<&2, U32>,
             r: Array<F32> & Dk.Src) -> IO(Unit):
  do IO<Unit>:
    +ms : String <- Tr.env("EVAL_MASK", "")
    +lines : String <- Tr.env("EVAL_LINES", "")
    +mk : Ms.Mask <- eval.mask.of(Ms.ms.of(ms, Tr.Tok.b(tok)))
    eval.run.go(c, tok, mb, chunk, path, limit, xs, mk, String.eq(lines, "1"), r)

def batch.check.if(ok: Bool, +pb: Nat, +batch: Nat) -> IO(Unit):
  match ok:
    case True{}:
      IO.pure(Unit, Unit{})
    case False{}:
      IO.die(Unit, 1, "train (dense): the plan's schedule was made for batch " ++ Nat.show(pb) ++ ", TRAIN_BATCH says " ++ Nat.show(batch))

# the plan's batch, when it records one
def batch.check(+pb: Nat, +batch: Nat) -> IO(Unit):
  batch.check.if(Bool.or(Nat.is_eq(pb, 0n), Nat.is_eq(pb, batch)), pb, batch)

# TRAIN_OPT unset: the checkpoint's optimizer (Muon when it carries momentum).
# src is the run the saves continue: the checkpoint's own, or (TRAIN_NEXT)
# one whose manifest names the new plan; base is where the schedule starts.
def start.hot.run(+c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +batch: Nat, +mb: Nat, +lr: F32, +warm: Nat,
                  +opt: String, +mu_s: String, +clip: F32, +wd: F32, +every: Nat, +evals: Nat, +out: String, +save: Nat,
                  +dir: String, +size: String, +chunk: Nat, +stop: Nat, +base: Nat, +src: Dk.Src, s: Array<F32>) -> IO(Unit):
  do IO<Unit>:
    u : Unit <- Dk.fail.if(Bool.pick(String, U32.is_eq(Dk.Manifest.version(Dk.Src.man(src)), 4), "",
      "training continues version-4 checkpoints only (this one can be evaluated)"))
    run.hot(c, tok, plan,
      Hp{lr, warm, Dk.Src.total(src), batch, every, mb, clip, Nat.mul(batch, C.Config.ctx(c)), Dk.Src.b1(src), Dk.Src.b2(src), Dk.Src.eps(src)},
      Bool.or(String.eq(opt, "muon"), Bool.and(String.is_empty(opt), Dk.Src.mom(src))),
      Tr.f32.or(mu_s, Dk.Src.mu(src)), clip, wd,
      Hs{src, out, save, stop, dir, size, evals, tok, C.Config.ctx(c), base}, chunk, s)

# the checkpoint's manifest with a new schedule and dataset: lr, warmup and
# weight decay as given, the total the old step plus the new plan's steps
def next.man(+m: Km.Manifest, +lr: F32, +warm: Nat, +wd: F32, +total: Nat, +did: String) -> Km.Manifest:
  match m:
    case Km.Manifest{v, c, n, l, lv, Km.AdamW{lr0, b1, b2, e, wd0, w0, t0}, mu, mi, ti, di, cl, nu}:
      Km.Manifest{v, c, n, l, lv, Km.AdamW{lr, b1, b2, e, wd, warm, total}, mu, mi, ti, did, cl, nu}

# where a run's schedule starts on its plan: the manifest's total less the
# plan's (0 for a run on its first plan, the step it moved at for a run that
# went on to a next plan), so resuming a continued run needs no flag. A plan
# with no total in its header gives 0.
def base.of(+src: Dk.Src, +plan: List<&2, U32>) -> Nat:
  +pt = Pl.total(plan)
  Bool.pick(Nat, Nat.is_eq(pt, 0n), 0n, Nat.sub(Dk.Src.total(src), pt))

def next.src(+src: Dk.Src, +man: Km.Manifest) -> Dk.Src:
  Dk.Src{Km.Save.header(man), Dk.Src.tail(src), Dk.Src.step(src), Dk.Src.mom(src), man}

def start.hot.next(next: Bool, +c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +steps_s: String, +batch: Nat, +mb: Nat,
                   +lr: F32, +warm: Nat, +opt: String, +mu_s: String, +clip: F32, +wd: F32, +every: Nat, +evals: Nat,
                   +out: String, +save: Nat, +dir: String, +size: String, +chunk: Nat, +src: Dk.Src, s: Array<F32>) -> IO(Unit):
  match next:
    case False{}:
      start.hot.run(c, tok, plan, batch, mb, lr, warm, opt, mu_s, clip, wd, every, evals, out, save, dir, size, chunk,
        Nat.min(Nat.add(Dk.Src.step(src), Tr.nat.or(steps_s, 100n)), Dk.Src.total(src)), base.of(src, plan), src, s)
    case True{}:
      +step0 = Dk.Src.step(src)
      +total = Nat.add(step0, Pl.total(plan))
      +src2 = next.src(src, next.man(Dk.Src.man(src), lr, warm, wd, total, Pl.identity(plan)))
      do IO<Unit>:
        batch.check(Pl.batch(plan), batch)
        say("train (dense, next plan): from step " ++ Nat.show(step0) ++ " of " ++ Dk.Src.dataset(src) ++ " onto "
          ++ Nat.show(Pl.total(plan)) ++ " steps of " ++ Pl.identity(plan) ++ "; the schedule restarts (warmup " ++ Nat.show(warm)
          ++ ", lr " ++ F32.show(lr) ++ "), the optimizer state carries over")
        start.hot.run(c, tok, plan, batch, mb, lr, warm, opt, mu_s, clip, wd, every, evals, out, save, dir, size, chunk,
          Nat.min(Nat.add(step0, Tr.nat.or(steps_s, Pl.total(plan))), total), step0, src2, s)

def start.hot.go(+next: Bool, +c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +steps_s: String, +batch: Nat, +mb: Nat, +lr_s: String,
                 +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String, +every: Nat, +evals: Nat,
                 +out: String, +save: Nat, +dir: String, +size: String, +chunk: Nat, r: Array<F32> & Dk.Src) -> IO(Unit):
  (s, +src) = r
  start.hot.next(next, c, tok, plan, steps_s, batch, mb, Tr.f32.or(lr_s, Dk.Src.lr(src)), Tr.nat.or(warm_s, Dk.Src.warm(src)), opt, mu_s,
    Tr.f32.or(clip_s, Dk.Src.clip(src)), Tr.f32.or(wd_s, Dk.Src.wd(src)), every, evals, out, save, dir, size, chunk, src, s)

def start.hot.pick(train: Bool, +next: Bool, +c: C.Config, +tok: Tr.Tok, +plan: List<&2, U32>, +steps_s: String, +batch: Nat, +mb: Nat,
                   +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String,
                   +every: Nat, +evals_s: String, +out: String, +save: Nat, +dir: String, +size: String, +chunk: Nat,
                   +evc: String, +xs: List<&2, U32>, r: Array<F32> & Dk.Src) -> IO(Unit):
  match train:
    case True{}:
      start.hot.go(next, c, tok, plan, steps_s, batch, mb, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every,
        Tr.nat.or(evals_s, 256n), out, save, dir, size, chunk, r)
    case False{}:
      eval.run(c, tok, mb, chunk, evc, Tr.nat.or(evals_s, 0n), xs, r)

def start.hot.man(+init: String, +tokf: String, +steps_s: String, +batch_s: String, +micro_s: String,
                  +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String,
                  +every_s: String, +evals_s: String, +out: String, +save_s: String, +dir: String, +size: String,
                  +chunk_s: String, +plan: List<&2, U32>, +tb: List<&2, U32>, +evc: String, +xs: List<&2, U32>,
                  +t0: Nat, mh: Km.Manifest & Nat) -> IO(Unit):
  (+man, +h) = mh
  +c = Km.Manifest.cfg(man)
  +tok = Tr.tok.of(tokf, tb)
  +batch = Tr.nat.or(batch_s, 64n)
  +mb = Tr.nat.or(micro_s, Nat.min(batch, 32n))
  +chunk = Tr.nat.or(chunk_s, 16n)
  +m = L.Dm.of.cc(c, mb, U32.from_nat(chunk))
  +ly = L.Lay.of(c, m)
  do IO<Unit>:
    micro.check(batch, mb)
    store.check(c, mb, chunk)
    s0 : Array<F32> <- store.new(ly)
    r : Array<F32> & Dk.Src <- Dk.load(init, man, h, Tr.Tok.id(tok), ly, m, s0)
    +t1 : Nat <- IO.now()
    say("loaded " ++ init ++ " (" ++ Nat.show(Nat.sub(t1, t0)) ++ " ms)")
    +nx : String <- Tr.env("TRAIN_NEXT", "")
    start.hot.pick(String.is_empty(evc), String.eq(nx, "1"), c, tok, plan, steps_s, batch, mb, lr_s, wd_s, warm_s, opt,
      mu_s, clip_s, Tr.nat.or(every_s, 0n), evals_s, out, Tr.nat.or(save_s, 1000n), dir, size, chunk, evc, xs, r)

# the model is the checkpoint's (its manifest's Config; PRESET is not read)
def start.hot(+init: String, +tokf: String, +steps_s: String, +batch_s: String, +micro_s: String,
              +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String,
              +every_s: String, +evals_s: String, +out: String, +save_s: String, +dir: String, +size: String,
              +chunk_s: String, +plan: List<&2, U32>, +tb: List<&2, U32>, +evc: String, +xs: List<&2, U32>) -> IO(Unit):
  do IO<Unit>:
    +t0 : Nat <- IO.now()
    mh : Km.Manifest & Nat <- Dk.header(init)
    start.hot.man(init, tokf, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s,
      out, save_s, dir, size, chunk_s, plan, tb, evc, xs, t0, mh)

# Plan start -----------------------------------------------------------------
#
# A run from fresh parameters on a plan's shards: the hot-start loop with a
# manifest written here (Checkpoint.Save) instead of one read from a file,
# so every save is an FTC2 checkpoint of this run that TRAIN_INIT continues.
# The schedule's total is the plan's global step count and the dataset
# identity the plan's; the tail (master's best loss and PRNG) is a zero
# Double and 16 zero bytes, which nothing here reads.

def muon.of(muon: Bool, +mu: F32) -> Maybe<&2, F32>:
  match muon:
    case True{}:
      Some{mu}
    case False{}:
      None{}

def start.plan(+tokf: String, +pre: String, +steps_s: String, +batch_s: String, +micro_s: String, +lr_s: String,
               +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String, +every_s: String,
               +evals_s: String, +out: String, +save_s: String, +dir: String, +size: String, +chunk_s: String,
               +plan: List<&2, U32>, +tb: List<&2, U32>) -> IO(Unit):
  +c = Tr.preset(pre)
  +tok = Tr.tok.of(tokf, tb)
  +total = Pl.total(plan)
  +pb = Pl.batch(plan)
  +batch = Tr.nat.or(batch_s, Nat.max(pb, 1n))
  +mb = Tr.nat.or(micro_s, Nat.min(batch, 32n))
  +chunk = Tr.nat.or(chunk_s, 16n)
  +muon = String.eq(opt, "muon")
  +lr = Tr.f32.or(lr_s, 3.0e-4)
  +warm = Nat.min(Tr.nat.or(warm_s, 100n), total)
  +wd = Tr.f32.or(wd_s, 0.01)
  +mu = Tr.f32.or(mu_s, 0.95)
  +clip = Tr.f32.or(clip_s, 1.0)
  +ly = L.Lay.of(c, L.Dm.of.cc(c, mb, U32.from_nat(chunk)))
  +man = {Km.Manifest{4, c, C.Config.params(c), "hybrid-gla-decoder-flat-parameters", 3,
            Km.AdamW{lr, 0.9, 0.999, 1.0e-8, wd, warm, total}, muon.of(muon, mu),
            C.Config.model_id(c), Tr.Tok.id(tok), Pl.identity(plan), clip, 0} : Km.Manifest}
  +src = {Dk.Src{Km.Save.header(man), List.append(&2, U32, Km.Save.double(0.0), List.replicate(U32, 16n, 0)), 0n, muon, man} : Dk.Src}
  do IO<Unit>:
    batch.check(pb, batch)
    micro.check(batch, mb)
    store.check(c, mb, chunk)
    say("train (dense, plan start): " ++ C.Config.model_id(c) ++ "; " ++ Nat.show(total) ++ " global steps at batch "
      ++ Nat.show(batch) ++ " on " ++ Pl.identity(plan))
    s0 : Array<F32> <- store.new(ly)
    run.hot(c, tok, plan,
      Hp{lr, warm, total, batch, Tr.nat.or(every_s, 0n), mb, clip, Nat.mul(batch, C.Config.ctx(c)), 0.9, 0.999, 1.0e-8},
      muon, mu, clip, wd,
      Hs{src, out, Tr.nat.or(save_s, 1000n), Nat.min(Tr.nat.or(steps_s, total), total), dir, size, Tr.nat.or(evals_s, 256n), tok, C.Config.ctx(c), 0n},
      chunk, Io.put(K.Weights.flat(I.init(c)), s0, 0))

def or.str(empty: Bool, +s: String, +d: String) -> String:
  match empty:
    case True{}:
      d
    case False{}:
      s

# EVAL_CORPUS set: evaluate the checkpoint on it (no plan is read)
def main.hot.data(ev: Bool, +plan_p: String, +evc: String) -> IO(List<&2, U32>):
  match ev:
    case True{}:
      B.Bytes.read_all(evc)
    case False{}:
      B.Bytes.read_all(plan_p)

def main.hot(+init: String, +tokf: String, +pre: String, +steps_s: String, +batch_s: String, +micro_s: String,
             +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String,
             +every_s: String, +evals_s: String, +out: String, +chunk_s: String) -> IO(Unit):
  do IO<Unit>:
    +plan_p : String <- Tr.env("PLAN", "run/mixed-bpe100m-s32000/plan-bpe100m-b64-s32000.tsv")
    +dir : String <- Tr.env("RUN_DIR", "run/mixed-bpe100m-s32000")
    +size : String <- Tr.env("SHARD_SIZE", "bpe100m")
    +save_s : String <- Tr.env("SAVE_EVERY", "1000")
    +evc : String <- Tr.env("EVAL_CORPUS", "")
    +data : List<&2, U32> <- main.hot.data(Bool.not(String.is_empty(evc)), plan_p, evc)
    +tb : List<&2, U32> <- Tr.tok.read(tokf)
    start.hot(init, tokf, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s,
      out, save_s, dir, size, chunk_s, data, tb, evc, data)

def main.cold(+corpus: String, +tokf: String, +pre: String, +steps_s: String, +batch_s: String, +micro_s: String,
              +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String,
              +every_s: String, +evals_s: String, +out: String, +chunk_s: String) -> IO(Unit):
  do IO<Unit>:
    +text : List<&2, U32> <- B.Bytes.read_all(corpus)
    +tb : List<&2, U32> <- Tr.tok.read(tokf)
    start(tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s, out, chunk_s, text, tb)

def main.plan(+plan_p: String, +tokf: String, +pre: String, +steps_s: String, +batch_s: String, +micro_s: String,
              +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String, +clip_s: String,
              +every_s: String, +evals_s: String, +out: String, +chunk_s: String) -> IO(Unit):
  do IO<Unit>:
    +dir : String <- Tr.env("RUN_DIR", "run/fp100m")
    +size : String <- Tr.env("SHARD_SIZE", "fp100m")
    +save_s : String <- Tr.env("SAVE_EVERY", "1000")
    +plan : List<&2, U32> <- B.Bytes.read_all(plan_p)
    +tb : List<&2, U32> <- Tr.tok.read(tokf)
    start.plan(tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s,
      or.str(String.is_empty(out), out, dir ++ "/ckpt"), save_s, dir, size, chunk_s, plan, tb)

# TRAIN_INIT empty: a plan start when PLAN is set, else the text corpus
def main.fresh(text: Bool, +plan_p: String, +corpus: String, +tokf: String, +pre: String, +steps_s: String, +batch_s: String,
               +micro_s: String, +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String,
               +clip_s: String, +every_s: String, +evals_s: String, +out: String, +chunk_s: String) -> IO(Unit):
  match text:
    case True{}:
      main.cold(corpus, tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s,
        or.str(String.is_empty(out), out, "run/bend-train.btc"), chunk_s)
    case False{}:
      main.plan(plan_p, tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s, out, chunk_s)

def main.pick(hot: Bool, +init: String, +plan_p: String, +corpus: String, +tokf: String, +pre: String, +steps_s: String, +batch_s: String,
              +micro_s: String, +lr_s: String, +wd_s: String, +warm_s: String, +opt: String, +mu_s: String,
              +clip_s: String, +every_s: String, +evals_s: String, +out: String, +chunk_s: String) -> IO(Unit):
  match hot:
    case True{}:
      main.hot(init, tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s, clip_s, every_s, evals_s,
        or.str(String.is_empty(out), out, "run/bend-hot"), chunk_s)
    case False{}:
      main.fresh(String.is_empty(plan_p), plan_p, corpus, tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt, mu_s,
        clip_s, every_s, evals_s, out, chunk_s)

def main() -> IO(Unit):
  do IO<Unit>:
    R.gpu.on()
    +init : String <- Tr.env("TRAIN_INIT", "")
    +plan_p : String <- Tr.env("PLAN", "")
    +corpus : String <- Tr.env("CORPUS", "README.md")
    +tokf : String <- Tr.env("TOKENIZER_FILE", "")
    +pre : String <- Tr.env("PRESET", "small4-v3")
    +steps_s : String <- Tr.env("TRAIN_STEPS", "")
    +batch_s : String <- Tr.env("TRAIN_BATCH", "")
    +micro_s : String <- Tr.env("TRAIN_MICRO", "")
    +lr_s : String <- Tr.env("TRAIN_LR", "")
    +wd_s : String <- Tr.env("TRAIN_WD", "")
    +warm_s : String <- Tr.env("TRAIN_WARMUP", "")
    +opt : String <- Tr.env("TRAIN_OPT", "")
    +mu_s : String <- Tr.env("TRAIN_MUON_BETA", "")
    +clip_s : String <- Tr.env("GRAD_CLIP", "")
    +every_s : String <- Tr.env("EVAL_EVERY", "")
    +evals_s : String <- Tr.env("EVAL_WINDOWS", "")
    +out : String <- Tr.env("OUT", "")
    +chunk_s : String <- Tr.env("TRAIN_CHUNK", "")
    main.pick(Bool.not(String.is_empty(init)), init, plan_p, corpus, tokf, pre, steps_s, batch_s, micro_s, lr_s, wd_s, warm_s, opt,
      mu_s, clip_s, every_s, evals_s, out, chunk_s)
