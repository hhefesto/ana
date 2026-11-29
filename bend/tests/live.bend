import Base
import ../Config.bend as C
import ../Train/Init.bend as I
import ../Train/Ckpt.bend as Ck
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Step.bend as S
import ../Dense/Zero.bend as Z
import ../Dense/Live.bend as Lv
import ../Dense/Io.bend as Io

# Live cells (Dense/Live.bend, bendbis's "ana's training twice as fast"; the
# user, 2026-11-28: "/goal ana's training with bendbis should be twice as
# fast as training with vanilla bend. Use the functor adjunction approach
# for insight and denotational design"), on the CPU, bit for bit: the model
# of tests/zero.bend (gggsgggs), two micro-batches (zero, forward, backward,
# forward, backward), the backward two ways:
#
#   deferred  Zero.defer of Step.bend's backward, what the trainer runs
#   live      Live.opt of the deferred one
#
# Every cell outside D (the tangents of what is not a parameter, [g + tin,
# mo): what the backward writes before it reads) and outside the forward's
# scratch ([ws, sc): the workspace's and the head's values, which a forward
# writes before it reads them) the same, the second backward starting from
# the D and scratch the first left, which differ. The model's head goes 32
# rows at a time (4 chunks, as fp100m's 8).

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

# n cells from i
def snap(+n: Nat, s: Array<F32>, +i: U32) -> List<&2, F32>:
  snap.fin(Io.get(n, s, i))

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

def two(+m: L.Dm, +ly: L.Lay, +b: List<&2, P.Op>) -> List<&2, P.Op>:
  S.cat([S.zero.grads(ly), S.fwd(m, ly), b, S.fwd(m, ly), b])

def counts(+name: String, +ops: List<&2, P.Op>) -> String:
  name ++ ": " ++ Nat.show(List.length(&2, P.Op, ops)) ++ " ops"

def verdict(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok live: the live backward leaves every cell outside D the deferred one does")
    case False{}:
      IO.die(Unit, 1, "live: a backward differs (see FAIL above)")

# Since 2026-11-29 the forward's scratch [ws, sc) (the workspace's and the
# head's values) is dead at the end too, so the cells compared are three
# runs: below the workspace, from the scalars up to D, from the moments on.
type Three is Data:
  Three{lo: List<&2, F32>, mid: List<&2, F32>, hi: List<&2, F32>}

def outside.hi(+hi: Nat, +mo: U32, lo: List<&2, F32>, r: Array<F32> & List<&2, F32>) -> Three:
  (s, mid) = r
  Three{lo, mid, snap(hi, s, mo)}

def outside.mid(+mid: Nat, +sc: U32, +hi: Nat, +mo: U32, r: Array<F32> & List<&2, F32>) -> Three:
  (s, lo) = r
  outside.hi(hi, mo, lo, Io.get(mid, s, sc))

def outside(+ws: U32, +sc: U32, +gt: U32, +mo: U32, +hi: Nat, s: Array<F32>) -> Three:
  outside.mid(U32.to_nat(U32.sub(gt, sc)), sc, hi, mo, Io.get(U32.to_nat(ws), s, 0))

def compare.three(+ws: U32, +sc: U32, +gt: U32, +hi: Nat, x: Three, y: Three) -> IO(Unit):
  match x y:
    case Three{xl, xm, xh} Three{yl, ym, yh}:
      do IO<Unit>:
        a : Bool <- same("below the workspace", U32.to_nat(ws), xl, yl)
        b : Bool <- same("scalars up to D", U32.to_nat(U32.sub(gt, sc)), xm, ym)
        c : Bool <- same("moments on", hi, xh, yh)
        verdict(Bool.and(a, Bool.and(b, c)))

# gt = g + tin, D's start
def compare(+ws: U32, +sc: U32, +gt: U32, +mo: U32, +n: Nat, x: Array<F32>, y: Array<F32>) -> IO(Unit):
  +hi = Nat.sub(n, U32.to_nat(mo))
  compare.three(ws, sc, gt, hi, outside(ws, sc, gt, mo, hi, x), outside(ws, sc, gt, mo, hi, y))

def main() -> IO(Unit):
  +c = cfg()
  +m = L.Dm.rows(L.Dm.of.cc(c, 2n, 16), 32)
  +ly = L.Lay.of(c, m)
  +n = Nat.pow(2n, L.Lay.depth(ly))
  +dfr = Z.defer(S.bwd(m, ly, 0.5))
  +liv = Lv.opt(S.fwd(m, ly), L.Lay.g(ly), L.Lay.tin(ly), L.Lay.x0(ly), L.Lay.ws(ly), L.Lay.sc(ly), L.Lay.m(ly), L.Dm.v(m), Z.defer(S.bwd(m, ly, 0.5)))
  do IO<Unit>:
    IO.print(counts("deferred", dfr))
    IO.print(counts("live", liv))
    x : Array<F32> <- R.run(two(m, ly, dfr), model.store(c, ly, m))
    y : Array<F32> <- R.run(two(m, ly, liv), model.store(c, ly, m))
    compare(L.Lay.ws(ly), L.Lay.sc(ly), U32.add(L.Lay.g(ly), L.Lay.tin(ly)), L.Lay.m(ly), n, x, y)
