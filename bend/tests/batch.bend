import Base
import ../Config.bend as C
import ../Train/Init.bend as I
import ../Train/Ckpt.bend as Ck
import ../Dense/Op.bend as P
import ../Dense/Kern.bend as K
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Step.bend as S
import ../Dense/Batch.bend as Bt
import ../Dense/Io.bend as Io

# Muon batched (Dense/Batch.bend, K1 of bendbis's "ana's training twice as
# fast"; the user, 2026-11-28: "/goal ana's training with bendbis should be
# twice as fast as training with vanilla bend. Use the functor adjunction
# approach for insight and denotational design") against Step.bend's
# update, on the CPU, bit for bit:
#
# steps  a small model's two whole steps (zero, forward, backward, update,
#        twice; a learning rate in its cell, so the second step's forward
#        reads parameters the first update wrote), Step.bend's update one
#        way, Batch.bend's the other, each run op by op: every cell of the
#        store but [ws, sc) (the workspace and the head, where the scratch
#        lives) the same. With chunks of 2 and of 3 matrices too, so runs
#        cross chunks and a chunk reuses the last one's scratch.
# kern   the batched steps compiled into a kernel program (Dense/Kern.bend)
#        and run launch by launch against the same steps op by op: every
#        cell.
# shapes runs and chunks as numbers (a batching that merges nothing leaves
#        the same bits).
#
# Mutants of Batch.bend (2026-11-28): six fail (a run's or a chunk's end,
# its offsets, a run that merges nothing: shapes), one survives and is
# equivalent: the norms' g cells moved from after PX into PX itself, which
# the products write before anything reads it, after the norms are read.

def rnd.next(s: U32) -> U32:
  U32.add(U32.mul(s, 1664525), 1013904223)

def first.diff(xs: List<&2, F32>, ys: List<&2, F32>, +i: Nat) -> Nat:
  match xs ys:
    case +x <> xt +y <> yt:
      Bool.pick(Nat, U32.is_eq(F32.bits(x), F32.bits(y)), first.diff(xt, yt, 1n+i), i)
    case Nil{} Nil{}:
      i
    case _ _:
      i

def same(+name: String, +n: Nat, xs: List<&2, F32>, ys: List<&2, F32>) -> IO(Bool):
  +at = first.diff(xs, ys, 0n)
  +ok = Nat.is_eq(at, n)
  do IO<Bool>:
    IO.print(Bool.pick(String, ok, "ok ", "FAIL ") ++ name ++ Bool.pick(String, ok,
      ": " ++ Nat.show(n) ++ " cells, bit for bit", ": first differing cell " ++ Nat.show(at) ++ " of " ++ Nat.show(n)))
    return ok

def snap.fin(r: Array<F32> & List<&2, F32>) -> List<&2, F32>:
  (x, xs) = r
  xs

def snap(+n: Nat, s: Array<F32>) -> List<&2, F32>:
  snap.fin(Io.get(n, s, 0))

def launch.io(k: K.L, s: Array<F32>) -> IO(Array<F32>):
  match k:
    case K.LOne{op}:
      R.run([op], s)
    case K.LMap{ops}:
      IO.pure(Array<F32>, K.L.exec(K.LMap{ops}, s))

def exec.io(ks: List<&2, K.L>, s: Array<F32>) -> IO(Array<F32>):
  match ks:
    case Nil{}:
      IO.pure(Array<F32>, s)
    case k <> t:
      IO.bind(Array<F32>, Array<F32>, launch.io(k, s), (x: Array<F32>) => exec.io(t, x))

def counts(+name: String, +len: U32, +ops: List<&2, P.Op>) -> String:
  +ks = K.C(len, ops)
  name ++ ": " ++ Nat.show(List.length(&2, P.Op, ops)) ++ " ops, " ++ Nat.show(K.launches(ks)) ++ " launches"

# The model ------------------------------------------------------------------

def window(n: Nat, +s: U32) -> List<&2, U32>:
  match n:
    case 0n:
      [0]
    case 1n+p:
      U32.add(2, U32.and(U32.shrn(s, 16n), 255)) <> window(p, rnd.next(s))

# the initial weights, two windows, and the step's scalars: a learning rate
# of 0.02 and the first step's bias corrections
def model.store(+c: C.Config, +ly: L.Lay, +m: L.Dm) -> Array<F32>:
  Io.put([0.02, 0.1, 0.05],
    Io.put.windows([window(63n, 7), window(63n, 12345)], Io.put(Ck.Weights.flat(I.init(c)), Array.new(F32, L.Lay.depth(ly), 0.0), 0),
      L.Lay.tin(ly), L.Lay.ttg(ly), L.Lay.tw(ly), L.Dm.t(m)),
    S.cell.lr(ly))

def hy() -> S.Hy:
  S.Hy{0.9, 0.95, 1.0e-8, 0.01, 0.95}

def step(+m: L.Dm, +ly: L.Lay, upd: List<&2, P.Op>) -> List<&2, P.Op>:
  S.cat([S.zero.grads(ly), S.fwd(m, ly), S.bwd(m, ly, 1.0), upd])

def two(+m: L.Dm, +ly: L.Lay, +upd: List<&2, P.Op>) -> List<&2, P.Op>:
  List.append(&2, P.Op, step(m, ly, upd), step(m, ly, upd))

# every cell but [ws, sc) after the ops
def masked(+ly: L.Lay, +ops: List<&2, P.Op>, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    x : Array<F32> <- R.run(ops, s)
    R.run([P.zero(U32.sub(L.Lay.sc(ly), L.Lay.ws(ly)), L.Lay.ws(ly))], x)

def steps(+name: String, +lim: Nat) -> IO(Bool):
  +c = C.Config.small4_v3()
  +m = L.Dm.of.cc(c, 2n, 16)
  +ly = L.Lay.of(c, m)
  +len = K.store.len(L.Lay.depth(ly))
  +n = Nat.pow(2n, L.Lay.depth(ly))
  +old = S.update(True{}, ly, hy(), m, 1.0)
  +new = Bt.update.lim(lim, ly, hy(), m, 1.0)
  do IO<Bool>:
    IO.print(counts(name ++ ", Step.bend's update", len, old))
    IO.print(counts(name ++ ", batched", len, new))
    x : Array<F32> <- masked(ly, two(m, ly, old), model.store(c, ly, m))
    y : Array<F32> <- masked(ly, two(m, ly, new), model.store(c, ly, m))
    same(name ++ ", two steps", n, snap(n, x), snap(n, y))

def kern(+name: String) -> IO(Bool):
  +c = C.Config.small4_v3()
  +m = L.Dm.of.cc(c, 2n, 16)
  +ly = L.Lay.of(c, m)
  +len = K.store.len(L.Lay.depth(ly))
  +n = Nat.pow(2n, L.Lay.depth(ly))
  +ops = two(m, ly, Bt.update(True{}, ly, hy(), m, 1.0))
  do IO<Bool>:
    IO.print(counts(name, len, ops))
    x : Array<F32> <- R.run(ops, model.store(c, ly, m))
    y : Array<F32> <- exec.io(K.C(len, ops), model.store(c, ly, m))
    same(name, n, snap(n, x), snap(n, y))

# Runs and chunks on their own: the bits above cannot see a batching that
# merges nothing (each matrix its own run gives the same cells, only more
# ops), so here what runs and chunks answer, as numbers.

def runs.flat(rs: List<&2, Bt.Run>) -> List<&2, U32>:
  match rs:
    case Nil{}:
      Nil{}
    case Bt.Run{o, j, t} <> rest:
      o <> j <> t <> runs.flat(rest)

def chunks.flat(cs: List<&2, List<&2, U32>>) -> List<&2, U32>:
  match cs:
    case Nil{}:
      Nil{}
    case +c <> rest:
      List.append(&2, U32, U32.from_nat(List.length(&2, U32, c)) <> c, chunks.flat(rest))

def nums.eq(xs: List<&2, U32>, ys: List<&2, U32>) -> Bool:
  match xs ys:
    case +x <> xt +y <> yt:
      Bool.and(U32.is_eq(x, y), nums.eq(xt, yt))
    case Nil{} Nil{}:
      True{}
    case _ _:
      False{}

def nums.show(xs: List<&2, U32>) -> String:
  match xs:
    case Nil{}:
      ""
    case x <> t:
      U32.show(x) ++ " " ++ nums.show(t)

def expect(+name: String, +got: List<&2, U32>, +want: List<&2, U32>) -> IO(Bool):
  +ok = nums.eq(got, want)
  do IO<Bool>:
    IO.print(Bool.pick(String, ok, "ok ", "FAIL ") ++ name ++ ": " ++ nums.show(got))
    return ok

# matrices of 10 cells at 0, 10, 20 (one run of 3), 50, 60 (a run of 2), 90
def shapes() -> IO(Bool):
  do IO<Bool>:
    a : Bool <- expect("runs of adjacent matrices", runs.flat(Bt.runs(10, [0, 10, 20, 50, 60, 90])),
      [0, 0, 3, 50, 3, 2, 90, 5, 1])
    b : Bool <- expect("runs, none adjacent", runs.flat(Bt.runs(10, [0, 20, 40])), [0, 0, 1, 20, 1, 1, 40, 2, 1])
    c : Bool <- expect("chunks of 2", chunks.flat(Bt.chunks(2n, [1, 2, 3, 4, 5])), [2, 1, 2, 2, 3, 4, 1, 5])
    d : Bool <- expect("chunks of 3, whole", chunks.flat(Bt.chunks(3n, [1, 2, 3])), [3, 1, 2, 3])
    return Bool.and(Bool.and(a, b), Bool.and(c, d))

def all(xs: List<&2, Bool>) -> Bool:
  match xs:
    case Nil{}:
      True{}
    case x <> t:
      Bool.and(x, all(t))

def verdict.if(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok batch: the batched update leaves every parameter and moment the update does, bit for bit")
    case False{}:
      IO.die(Unit, 1, "batch: a check differs (see FAIL above)")

def main() -> IO(Unit):
  do IO<Unit>:
    r1 : Bool <- steps("small4, Muon, one chunk a shape", 4294967295n)
    r2 : Bool <- steps("small4, Muon, chunks of 2", 2n)
    r3 : Bool <- steps("small4, Muon, chunks of 3", 3n)
    r4 : Bool <- kern("small4, Muon batched, as a kernel program")
    r5 : Bool <- shapes()
    verdict.if(all([r1, r2, r3, r4, r5]))
