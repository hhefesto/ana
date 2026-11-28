import Base
import ../Bulk.bend as B
import ../Config.bend as C
import ../Train/Init.bend as I
import ../Train/Ckpt.bend as Ck
import ../Dense/Ex.bend as X
import ../Dense/Op.bend as P
import ../Dense/Kern.bend as K
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Step.bend as S
import ../Dense/Io.bend as Io

# Kernel programs (Dense/Kern.bend) against the programs they come from, on
# the CPU, bit for bit (2026-11-28, the user: "/goal ana's training with
# bendbis should be twice as fast as training with vanilla bend. Use the
# functor adjunction approach for insight and denotational design"):
#
# maps   a few maps over a 1024-cell store: a chain that fuses into one
#        group (a lane written then read, a value accumulated, a fixed
#        cell read), and maps that must not fuse (a lane read one cell off
#        from where the group writes it; a fixed cell the group writes; a
#        map reading its own lane one cell back);
#        the kernel program run launch by launch, a group point by point,
#        against the program's ops one by one.
# model  a small model's whole step (zero, forward, backward, update), the
#        same way: every cell of the store.
#
# Kern.bend's laws say the kernel program holds the same ops in the same
# order (low ∘ C is the identity); these say a group run point by point
# leaves the store its ops leave, which is what fuse must guarantee.

# Bits ---------------------------------------------------------------------

def rnd.next(s: U32) -> U32:
  U32.add(U32.mul(s, 1664525), 1013904223)

def rnd(n: Nat, +s: U32) -> List<&2, F32>:
  match n:
    case 0n:
      Nil{}
    case 1n+p:
      F32.sub(F32.div(U32.to_f32(U32.shrn(s, 8n)), 16777216.0), 0.5) <> rnd(p, rnd.next(s))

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

# The kernel program, run --------------------------------------------------

# a launch: one op as the trainer runs it (its BulkIo.bend effect, whose
# bits are its definition's), a group point by point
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
  name ++ ": " ++ Nat.show(List.length(&2, P.Op, ops)) ++ " ops, " ++ Nat.show(K.launches(ks)) ++ " launches, "
    ++ Nat.show(K.groups(ks)) ++ " groups holding " ++ Nat.show(K.fused(ks)) ++ " ops"

def check(+name: String, +len: U32, +n: Nat, +ops: List<&2, P.Op>, a: Array<F32>, b: Array<F32>) -> IO(Bool):
  do IO<Bool>:
    IO.print(counts(name, len, ops))
    x : Array<F32> <- R.run(ops, a)
    y : Array<F32> <- exec.io(K.C(len, ops), b)
    same(name, n, snap(n, x), snap(n, y))

# maps ---------------------------------------------------------------------
#
# x at 0 (64 cells, [8 × 8]), w at 100 (8, one a column), c at 200 (one
# cell); y at 300, z at 400, u at 500.

def v(off: U32, st: List<&2, U32>) -> B.View:
  P.view(off, st)

def store0() -> Array<F32>:
  Io.put(rnd(1024n, 7), Array.new(F32, 10n, 0.0), 0)

def m(+out: U32, ins: List<&2, B.View>, e: B.Ex) -> P.Op:
  P.ein(B.Es{[8, 8], 0, 0, 0, v(out, [8, 1]), ins, e}, False{})

def m.acc(+out: U32, ins: List<&2, B.View>, e: B.Ex) -> P.Op:
  P.ein(B.Es{[8, 8], 0, 0, 1, v(out, [8, 1]), ins, e}, False{})

# y = x·w[col] + c; z = exp(y) - x; z += y·y; u = z / (1 + |y|): one group
def fuses() -> List<&2, P.Op>:
  [m(300, [v(0, [8, 1]), v(100, [0, 1]), v(200, [0, 0])], X.add(X.mul(X.x(0), X.x(1)), X.x(2))),
   m(400, [v(300, [8, 1]), v(0, [8, 1])], X.sub(X.exp(X.x(0)), X.x(1))),
   m.acc(400, [v(300, [8, 1])], X.mul(X.x(0), X.x(0))),
   m(500, [v(400, [8, 1]), v(300, [8, 1])], X.div(X.x(0), X.add(X.k(1.0), X.abs(X.x(1)))))]

# y = x + 1; z = 3·(y one cell on: it reads y at the next point, so it must
# not join y's launch); x·2 into the lane from 190, which holds the cell 200
# a fourth map reads at every point (must not join); a map reading its own
# lane one cell back (each op reads the store as it was before it, so it
# must not run point by point), beside a map that would join it
def hazards() -> List<&2, P.Op>:
  [m(300, [v(0, [8, 1])], X.add(X.x(0), X.k(1.0))),
   m(400, [v(301, [8, 1])], X.mul(X.x(0), X.k(3.0))),
   m(190, [v(0, [8, 1])], X.mul(X.x(0), X.k(2.0))),
   m(500, [v(200, [0, 0]), v(0, [8, 1])], X.add(X.x(0), X.x(1))),
   m(701, [v(700, [8, 1])], X.mul(X.x(0), X.k(2.0))),
   m(800, [v(0, [8, 1])], X.neg(X.x(0)))]

# model --------------------------------------------------------------------

def window(n: Nat, +s: U32) -> List<&2, U32>:
  match n:
    case 0n:
      [0]
    case 1n+p:
      U32.add(2, U32.and(U32.shrn(s, 16n), 255)) <> window(p, rnd.next(s))

def model.store(+c: C.Config, +ly: L.Lay, +m: L.Dm) -> Array<F32>:
  Io.put.windows([window(63n, 7), window(63n, 12345)], Io.put(Ck.Weights.flat(I.init(c)), Array.new(F32, L.Lay.depth(ly), 0.0), 0),
    L.Lay.tin(ly), L.Lay.ttg(ly), L.Lay.tw(ly), L.Dm.t(m))

def model.ops(+mu: Bool, +m: L.Dm, +ly: L.Lay) -> List<&2, P.Op>:
  +h = {S.Hy{0.9, 0.95, 1.0e-8, 0.01, 0.95} : S.Hy}
  S.cat([S.zero.grads(ly), S.fwd(m, ly), S.bwd(m, ly, 1.0), S.update(mu, ly, h, m, 1.0)])

def model(+mu: Bool, +name: String) -> IO(Bool):
  +c = C.Config.small4_v3()
  +m = L.Dm.of.cc(c, 2n, 16)
  +ly = L.Lay.of(c, m)
  +len = K.store.len(L.Lay.depth(ly))
  +n = Nat.pow(2n, L.Lay.depth(ly))
  check(name, len, n, model.ops(mu, m, ly), model.store(c, ly, m), model.store(c, ly, m))

# --------------------------------------------------------------------------

def all(xs: List<&2, Bool>) -> Bool:
  match xs:
    case Nil{}:
      True{}
    case x <> t:
      Bool.and(x, all(t))

def verdict.if(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok kern: every kernel program leaves the store its program does, bit for bit")
    case False{}:
      IO.die(Unit, 1, "kern: a check differs (see FAIL above)")

def main() -> IO(Unit):
  do IO<Unit>:
    r1 : Bool <- check("maps that fuse", 1024, 1024n, fuses(), store0(), store0())
    r2 : Bool <- check("maps that must not fuse", 1024, 1024n, hazards(), store0(), store0())
    r3 : Bool <- model(True{}, "small4 step, Muon")
    r4 : Bool <- model(False{}, "small4 step, AdamW")
    verdict.if(all([r1, r2, r3, r4]))
