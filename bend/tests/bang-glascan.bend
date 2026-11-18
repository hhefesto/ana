import Base
import ../Bulk.bend as B
import ../Config.bend as C
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Model.bend as M
import ../Dense/Io.bend as Io
import ../Bang/GlaScan.bend as G

# Bang/GlaScan.bend's `!` kernel (GLA's state across chunks) against the
# op it replaces, gla.scan.op (Dense/Model.bend): its slices as Bulk.bend's
# definitions take them (einsum.ref, pure Bend), and the op as the trainer
# runs it on the CPU (Dense/Run.bend, bulk.c's cores). Every cell of the
# region the op reads and writes, bit for bit, at fp_tiny's dimensions, two
# windows, chunks of 16 (eight a window) and 64 (two), and three fork
# depths (one leaf, 8, 64: the same cells whatever the cut).

def rnd.next(s: U32) -> U32:
  U32.add(U32.mul(s, 1664525), 1013904223)

# n values in (-0.5, 0.5), a pseudo-random walk from seed s
def rnd(n: Nat, +s: U32) -> List<&2, F32>:
  match n:
    case 0n:
      Nil{}
    case 1n+p:
      F32.sub(F32.div(U32.to_f32(U32.shrn(s, 8n)), 16777216.0), 0.5) <> rnd(p, rnd.next(s))

# the first index where two lists of F32 differ in their bits (n when none)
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

def snap(+n: Nat, +at: U32, s: Array<F32>) -> List<&2, F32>:
  snap.fin(Io.get(n, s, at))

# the slices of a Seq, each its definition (einsum.ref)
def ref.run(ops: List<&2, P.Op>, s: Array<F32>) -> Array<F32>:
  match ops:
    case Nil{}:
      s
    case P.Ein{es, spec, g} <> t:
      ref.run(t, B.einsum.ref(es, s))
    case op <> t:
      ref.run(t, s)

def ref.slices(op: P.Op) -> List<&2, P.Op>:
  match op:
    case P.Seq{es, k, rev, c, spec, sl, g}:
      sl
    case _:
      Nil{}

# the region the op touches: [lo, hi)
def region.lo(+m: L.Dm, +w: L.Wg) -> U32:
  U32.min(L.Wg.sin(w), U32.min(L.Wg.u(w), L.Wg.bc(w)))

def region.hi(+m: L.Dm, +w: L.Wg) -> U32:
  +st = U32.mul(U32.mul(L.Dm.nc(m), L.Dm.h(m)), U32.mul(L.Dm.hd(m), L.Dm.hd(m)))
  U32.max(U32.add(L.Wg.sin(w), st), U32.max(U32.add(L.Wg.u(w), st), U32.add(L.Wg.bc(w), U32.mul(L.Dm.n(m), L.Dm.d(m)))))

def store(+depth: Nat, +lo: U32, +n: Nat) -> Array<F32>:
  Io.put(rnd(n, 4242), Array.new(F32, depth, 0.0), lo)

def check(+cc: U32, +name: String) -> IO(Bool):
  +c = C.Config.fp_tiny()
  +m = L.Dm.of.cc(c, 2n, cc)
  +ly = L.Lay.of(c, m)
  +w = L.Wg.at(m, L.Lay.ws(ly))
  +lo = region.lo(m, w)
  +n = U32.to_nat(U32.sub(region.hi(m, w), lo))
  +dp = L.Lay.depth(ly)
  do IO<Bool>:
    a : Array<F32> <- R.run([M.gla.scan.op(m, w)], store(dp, lo, n))
    +ra : List<&2, F32> = snap(n, lo, a)
    rb : List<&2, F32> = snap(n, lo, ref.run(ref.slices(M.gla.scan.op(m, w)), store(dp, lo, n)))
    ok0 : Bool <- same(name ++ ": Run (bulk.c's cores) against einsum.ref", n, ra, rb)
    ok1 : Bool <- same(name ++ ": the bang, 1 leaf", n, snap(n, lo, G.gla.scan.bang(0n, m, w, store(dp, lo, n))), ra)
    ok2 : Bool <- same(name ++ ": the bang, 8 leaves", n, snap(n, lo, G.gla.scan.bang(3n, m, w, store(dp, lo, n))), ra)
    ok3 : Bool <- same(name ++ ": the bang, 64 leaves", n, snap(n, lo, G.gla.scan.bang(6n, m, w, store(dp, lo, n))), ra)
    return Bool.and(Bool.and(ok0, ok1), Bool.and(ok2, ok3))

def verdict.if(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok bang-glascan, bit for bit")
    case False{}:
      IO.die(Unit, 1, "bang-glascan: a check differs (see FAIL above)")

def main() -> IO(Unit):
  do IO<Unit>:
    r1 : Bool <- check(16, "chunk 16")
    r2 : Bool <- check(64, "chunk 64")
    verdict.if(Bool.and(r1, r2))
