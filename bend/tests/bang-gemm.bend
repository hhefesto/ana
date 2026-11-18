import Base
import ../Bulk.bend as B
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Io.bend as Io
import ../Bang/Gemm.bend as G

# Bang/Gemm.bend's `!` matrix product against Bulk.bend's gemm (the
# definition, pure Bend) and against the product as the trainer runs it on
# the CPU (a P.Mm op through Dense/Run.bend: bulk.c's cores). Every cell of
# the store, bit for bit: both transposes, batches, α and β, 4×4 tiles and
# single cells (m or n not a multiple of 4), at 1, 8 and 32 leaves.
# A at 0, B at 5000, C at 10000, leading dimensions 40, batch strides 1600.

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

def snap(s: Array<F32>) -> List<&2, F32>:
  snap.fin(Io.get(16384n, s, 0))

def store(+seed: U32) -> Array<F32>:
  Io.put(rnd(16384n, seed), Array.new(F32, 14n, 0.0), 0)

# a case: (ta, tb, m, n, k, nb, alpha, beta)
type Case is Data:
  Case{ta: U32, tb: U32, m: U32, n: U32, k: U32, nb: U32, alpha: F32, beta: F32}

def ref.c(r: Array<F32> & Array<F32> & Array<F32>) -> Array<F32>:
  (c, a, b) = r
  c

def ref.go(+cs: Case, c2: Array<F32> & Array<F32>, s: Array<F32>) -> Array<F32>:
  match cs:
    case Case{ta, tb, m, n, k, nb, al, be}:
      (a, b) = c2
      ref.c(B.gemm(ta, tb, m, n, k, nb, al, a, 0, 40, 1600, b, 5000, 40, 1600, be, s, 10000, 40, 1600))

def ref.go2(+cs: Case, r: Array<F32> & Array<F32>) -> Array<F32>:
  (s, t) = r
  ref.go(cs, Array.clone(F32, t), s)

# the definition, on three copies of the store (A's, B's and C's)
def ref(+cs: Case, s: Array<F32>) -> Array<F32>:
  ref.go2(cs, Array.clone(F32, s))


def op(+cs: Case) -> P.Op:
  match cs:
    case Case{ta, tb, m, n, k, nb, al, be}:
      P.Mm{ta, tb, m, n, k, nb, al, 0, 40, 1600, 5000, 40, 1600, be, 10000, 40, 1600}

def bang(+lv: Nat, +cs: Case, s: Array<F32>) -> Array<F32>:
  match cs:
    case Case{ta, tb, m, n, k, nb, al, be}:
      G.gemm.bang(lv, ta, tb, m, n, k, nb, al, 0, 40, 1600, 5000, 40, 1600, be, 10000, 40, 1600, s)

def check(+cs: Case, +seed: U32, +name: String) -> IO(Bool):
  do IO<Bool>:
    a : Array<F32> <- R.run([op(cs)], store(seed))
    +ra : List<&2, F32> = snap(a)
    ok0 : Bool <- same(name ++ ": Run (bulk.c's cores) against Bulk.bend's gemm", 16384n, ra, snap(ref(cs, store(seed))))
    ok1 : Bool <- same(name ++ ": the bang, 1 leaf", 16384n, snap(bang(0n, cs, store(seed))), ra)
    ok2 : Bool <- same(name ++ ": the bang, 8 leaves", 16384n, snap(bang(3n, cs, store(seed))), ra)
    ok3 : Bool <- same(name ++ ": the bang, 32 leaves", 16384n, snap(bang(5n, cs, store(seed))), ra)
    return Bool.and(Bool.and(ok0, ok1), Bool.and(ok2, ok3))

def verdict.if(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok bang-gemm, bit for bit")
    case False{}:
      IO.die(Unit, 1, "bang-gemm: a check differs (see FAIL above)")

def main() -> IO(Unit):
  do IO<Unit>:
    r1 : Bool <- check(Case{0, 0, 8, 12, 5, 1, 1.0, 0.0}, 1, "nn 8x12x5")
    r2 : Bool <- check(Case{1, 0, 4, 8, 7, 3, 0.5, 0.25}, 2, "tn 4x8x7 x3, beta 0.25")
    r3 : Bool <- check(Case{0, 1, 6, 5, 9, 2, 1.0, 1.0}, 3, "nt 6x5x9 x2 (cells), beta 1")
    r4 : Bool <- check(Case{1, 1, 16, 16, 33, 1, F32.neg(1.0), 0.0}, 4, "tt 16x16x33")
    r5 : Bool <- check(Case{0, 0, 32, 36, 40, 2, 1.0, 0.0}, 5, "nn 32x36x40 x2")
    verdict.if(Bool.and(Bool.and(Bool.and(r1, r2), Bool.and(r3, r4)), r5))
