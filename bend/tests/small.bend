import Base
import ../Config.bend as C
import ../Train/Init.bend as I
import ../Train/Ckpt.bend as Ck
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Step.bend as S
import ../Dense/Small.bend as Sm
import ../Dense/Zero.bend as Z
import ../Dense/Io.bend as Io

# Small products as einsums (Dense/Small.bend, K4 of bendbis's "ana's
# training twice as fast"; the user, 2026-11-28: "/goal ana's training with
# bendbis should be twice as fast as training with vanilla bend. Use the
# functor adjunction approach for insight and denotational design"), on the
# CPU, bit for bit: a small model with both kinds of layer (gggsgggs), two
# micro-batches (zero, forward, backward, forward, backward), as they are
# and with every product of sides at most 64 an einsum (Sm.einsums.at 1:
# GLA's chunk products here; run 9's are the same shapes, 6,144 at once),
# the backward deferred too (Dense/Zero.bend, as the trainer runs it). Every
# cell of the store the same.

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

def cfg() -> C.Config:
  C.Config{U32.to_nat(258), 64n, 64n, U32.to_nat(192), 4n, 8n, True{}, True{}, True{}, True{}}

def model.store(+c: C.Config, +ly: L.Lay, +m: L.Dm) -> Array<F32>:
  Io.put.windows([window(63n, 7), window(63n, 12345)], Io.put(Ck.Weights.flat(I.init(c)), Array.new(F32, L.Lay.depth(ly), 0.0), 0),
    L.Lay.tin(ly), L.Lay.ttg(ly), L.Lay.tw(ly), L.Dm.t(m))

def two(+zg: List<&2, P.Op>, +f: List<&2, P.Op>, +b: List<&2, P.Op>) -> List<&2, P.Op>:
  S.cat([zg, f, b, f, b])

def verdict(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok small: the products as einsums leave every cell the products do")
    case False{}:
      IO.die(Unit, 1, "small: the stores differ (see FAIL above)")

def main() -> IO(Unit):
  +c = cfg()
  +m = L.Dm.of.cc(c, 2n, 16)
  +ly = L.Lay.of(c, m)
  +n = Nat.pow(2n, L.Lay.depth(ly))
  +f = S.fwd(m, ly)
  +b = Z.defer(S.bwd(m, ly, 0.5))
  +f2 = Sm.einsums.at(1, f)
  +b2 = Sm.einsums.at(1, b)
  do IO<Unit>:
    IO.print("products: forward " ++ Nat.show(Sm.mms(f)) ++ " -> " ++ Nat.show(Sm.mms(f2)) ++ ", backward "
      ++ Nat.show(Sm.mms(b)) ++ " -> " ++ Nat.show(Sm.mms(b2)))
    x : Array<F32> <- R.run(two(S.zero.grads(ly), f, b), model.store(c, ly, m))
    y : Array<F32> <- R.run(two(S.zero.grads(ly), f2, b2), model.store(c, ly, m))
    ok : Bool <- same("einsums against products", n, snap(n, x), snap(n, y))
    verdict(ok)
