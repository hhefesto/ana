import Base
import ../Config.bend as C
import ../Train/Init.bend as I
import ../Train/Ckpt.bend as Ck
import ../Bulk.bend as B
import ../Dense/Ex.bend as X
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Step.bend as S
import ../Dense/Zero.bend as Z
import ../Dense/Io.bend as Io

# Deferred zeros (Dense/Zero.bend, K4 of bendbis's "ana's training twice as
# fast"; the user, 2026-11-28: "/goal ana's training with bendbis should be
# twice as fast as training with vanilla bend. Use the functor adjunction
# approach for insight and denotational design"), on the CPU, bit for bit:
# a small model with both kinds of layer, a softmax one in the middle
# (gggsgggs), two micro-batches (zero, forward, backward, forward,
# backward), the backward three ways:
#
#   whole     the backward as it was until 2026-11-28, one zero from x0 to
#             the scalars at its start, and its replays whole (until
#             2026-11-29: Step.bend's bwd.replays)
#   trimmed   Step.bend's backward now (bwd.tz: the workspace and the logit
#             rows left to the zeros of each layer and each head chunk)
#   deferred  Zero.defer of the trimmed one
#
# Every cell of the store the same, each against whole.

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

def rnd.next(s: U32) -> U32:
  U32.add(U32.mul(s, 1664525), 1013904223)

def window(n: Nat, +s: U32) -> List<&2, U32>:
  match n:
    case 0n:
      [0]
    case 1n+p:
      U32.add(2, U32.and(U32.shrn(s, 16n), 255)) <> window(p, rnd.next(s))

# small4-v3's sizes with eight layers: GLA, GLA, GLA, softmax, twice
def cfg() -> C.Config:
  C.Config{U32.to_nat(258), 64n, 64n, U32.to_nat(192), 4n, 8n, True{}, True{}, True{}, True{}}

def model.store(+c: C.Config, +ly: L.Lay, +m: L.Dm) -> Array<F32>:
  Io.put.windows([window(63n, 7), window(63n, 12345)], Io.put(Ck.Weights.flat(I.init(c)), Array.new(F32, L.Lay.depth(ly), 0.0), 0),
    L.Lay.tin(ly), L.Lay.ttg(ly), L.Lay.tw(ly), L.Dm.t(m))

# the backward as it was: one zero from x0 to the scalars, then the rest
def bwd.whole(+m: L.Dm, +ly: L.Lay, +seed: F32) -> List<&2, P.Op>:
  S.tz(ly, L.Lay.x0(ly), U32.add(L.Lay.sc(ly), 16)) <> List.drop(&2, P.Op, S.bwd.replays(m, ly, seed), 3n)

def two(+m: L.Dm, +ly: L.Lay, +b: List<&2, P.Op>) -> List<&2, P.Op>:
  S.cat([S.zero.grads(ly), S.fwd(m, ly), b, S.fwd(m, ly), b])

def counts(+name: String, +ops: List<&2, P.Op>) -> String:
  name ++ ": " ++ Nat.show(List.length(&2, P.Op, ops)) ++ " ops, zeros " ++ Nat.show(Z.zero.cells(ops))
    ++ " cells, accumulating ops read " ++ Nat.show(Z.acc.cells(ops)) ++ " cells"

# Small programs over a store of 4,096 cells that the backward does not
# exercise, each run as it is and deferred, every cell compared: the region
# [100, 164) holds 7.0 first, so a zero that goes missing shows.
#   alone    a zero and nothing after it (it must still happen, at the end)
#   strided  a zero, then a map that overwrites every other cell of its
#            start (not dense: the cells between must still be zeroed)
#   apart    a zero, then a product adding into two matrices apart inside it
#            (each matrix flipped to overwrite; the gap still zeroed)
#   overlap  a zero, then a product adding into two matrices that overlap
#            (never flipped: the second adds onto the first)
#   strided, long: strided with a zero of 2^21 cells (big.store)
#   side by side (2026-11-29): a zero, then a product adding into two
#            matrices of 2 columns side by side, rows of 4 (one interval:
#            flipped to overwrite)
#   head-major: a zero, then a map adding into 8 cells through strides
#            [1, 2] over [2, 4] (dense in another order: flipped)
#   overlapping: a zero, then a map writing cells 104..106 through strides
#            [1, 1] over [2, 2] (not dense: 107 must still be zeroed)
def small.store() -> Array<F32>:
  P.run([P.fill(64, 100, 7.0), P.fill(8, 300, 1.5), P.fill(8, 310, 2.0)], Array.new(F32, 12n, 0.0))

def small.mm(+nb: U32, +sc: U32) -> P.Op:
  P.Mm{0, 0, 2, 2, 1, nb, 1.0, 300, 1, 2, 310, 2, 2, 1.0, 104, 2, sc}

def small(+name: String, +ops: List<&2, P.Op>) -> IO(Bool):
  do IO<Bool>:
    IO.print(counts(name ++ ", deferred", Z.defer(ops)))
    x : Array<F32> <- R.run(ops, small.store())
    y : Array<F32> <- R.run(Z.defer(ops), small.store())
    same(name, 4096n, snap(4096n, x), snap(4096n, y))

# strided again, the zero 2^21 cells long (past the 2^20 under which the
# rest of a pending interval is zeroed with the part an op needs)
def big.store() -> Array<F32>:
  P.run([P.fill(2097152, 1024, 7.0)], Array.new(F32, 22n, 0.0))

def big(+name: String, +ops: List<&2, P.Op>) -> IO(Bool):
  do IO<Bool>:
    x : Array<F32> <- R.run(ops, big.store())
    y : Array<F32> <- R.run(Z.defer(ops), big.store())
    same(name, 4194304n, snap(4194304n, x), snap(4194304n, y))

def smalls() -> IO(Bool):
  do IO<Bool>:
    a : Bool <- small("alone", [P.zero(64, 100)])
    b : Bool <- small("strided", [P.zero(64, 100), P.ein(B.Es{[8], 0, 0, 0, P.view(100, [2]), Nil{}, X.k(1.0)}, False{})])
    c : Bool <- small("apart", [P.zero(64, 100), small.mm(2, 10)])
    d : Bool <- small("overlap", [P.zero(64, 100), small.mm(2, 2)])
    e : Bool <- big("strided, long", [P.zero(2097152, 1024), P.ein(B.Es{[8], 0, 0, 0, P.view(1024, [2]), Nil{}, X.k(1.0)}, False{})])
    f : Bool <- small("side by side", [P.zero(64, 100), P.Mm{0, 0, 2, 2, 1, 2, 1.0, 300, 1, 2, 310, 2, 2, 1.0, 104, 4, 2}])
    g : Bool <- small("head-major", [P.zero(64, 100), P.ein(B.Es{[2, 4], 0, 0, 1, P.view(104, [1, 2]), [P.view(300, [1, 0])], X.x(0)}, False{})])
    h : Bool <- small("overlapping", [P.zero(64, 100), P.ein(B.Es{[2, 2], 0, 0, 0, P.view(104, [1, 1]), Nil{}, X.k(1.0)}, False{})])
    return Bool.and(Bool.and(Bool.and(Bool.and(a, b), Bool.and(c, d)), e), Bool.and(f, Bool.and(g, h)))

def verdict(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok zero: the trimmed and the deferred backward leave every cell the whole one does")
    case False{}:
      IO.die(Unit, 1, "zero: a backward differs (see FAIL above)")

def compare(+n: Nat, +xs: List<&2, F32>, ys: List<&2, F32>, zs: List<&2, F32>) -> IO(Unit):
  do IO<Unit>:
    a : Bool <- same("trimmed against whole", n, xs, ys)
    b : Bool <- same("deferred against whole", n, xs, zs)
    c : Bool <- smalls()
    verdict(Bool.and(Bool.and(a, b), c))

def main() -> IO(Unit):
  +c = cfg()
  +m = L.Dm.rows(L.Dm.of.cc(c, 2n, 16), 32)
  +ly = L.Lay.of(c, m)
  +n = Nat.pow(2n, L.Lay.depth(ly))
  +whole = bwd.whole(m, ly, 0.5)
  +trim = S.bwd(m, ly, 0.5)
  +dfr = Z.defer(S.bwd(m, ly, 0.5))
  do IO<Unit>:
    IO.print(counts("whole", whole))
    IO.print(counts("trimmed", trim))
    IO.print(counts("deferred", dfr))
    x : Array<F32> <- R.run(two(m, ly, whole), model.store(c, ly, m))
    y : Array<F32> <- R.run(two(m, ly, trim), model.store(c, ly, m))
    z : Array<F32> <- R.run(two(m, ly, dfr), model.store(c, ly, m))
    compare(n, snap(n, x), snap(n, y), snap(n, z))
