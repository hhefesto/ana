import Base
import ../Bulk.bend as B
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Io.bend as Io
import ../Bang/Gemm.bend as G

# Bang/Gemm.bend's `!` matrix product against Bulk.bend's gemm (the
# definition, pure Bend): every cell of the store, bit for bit: both
# transposes, batches, α and β, 8×8 tiles, 4×4 tiles and single cells (the
# widest that m and n allow, and each narrower one forced), q in rounds of
# four with and without a rest, at 1, 8 and 32 leaves. The product as the
# trainer runs it (a P.Mm op through Dense/Run.bend) is held to the
# definition too, on the CPU (bulk.c's cores); with any argument (`gpu`:
# run with --gpu, where bulk.c hands it to cuBLAS, whose sums take another
# order) that comparison is only printed: the bangs are what this test is
# about. (On 11-18 the first version compared the bangs against bulk.c's
# result, so on the 5090 they "differed" wherever cuBLAS did.)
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

def bang(+wm: U32, +lv: Nat, +cs: Case, s: Array<F32>) -> Array<F32>:
  match cs:
    case Case{ta, tb, m, n, k, nb, al, be}:
      G.gemm.bang.w(wm, lv, ta, tb, m, n, k, nb, al, 0, 40, 1600, 5000, 40, 1600, be, 10000, 40, 1600, s)

def note(+gpu: Bool, +name: String, +n: Nat, xs: List<&2, F32>, ys: List<&2, F32>) -> IO(Bool):
  match gpu:
    case True{}:
      do IO<Bool>:
        ok : Bool <- same(name ++ " (on the GPU: printed, not counted)", n, xs, ys)
        return True{}
    case False{}:
      same(name, n, xs, ys)

def check(+gpu: Bool, +cs: Case, +seed: U32, +name: String) -> IO(Bool):
  do IO<Bool>:
    +rr : List<&2, F32> = snap(ref(cs, store(seed)))
    a : Array<F32> <- R.run([op(cs)], store(seed))
    ok0 : Bool <- note(gpu, name ++ ": Run (bulk.c) against Bulk.bend's gemm", 16384n, snap(a), rr)
    ok1 : Bool <- same(name ++ ": the bang, 1 leaf", 16384n, snap(bang(8, 0n, cs, store(seed))), rr)
    ok2 : Bool <- same(name ++ ": the bang, 8 leaves", 16384n, snap(bang(8, 3n, cs, store(seed))), rr)
    ok3 : Bool <- same(name ++ ": the bang, 32 leaves", 16384n, snap(bang(8, 5n, cs, store(seed))), rr)
    ok4 : Bool <- same(name ++ ": the bang, 4x4 tiles at most, 8 leaves", 16384n, snap(bang(4, 3n, cs, store(seed))), rr)
    ok5 : Bool <- same(name ++ ": the bang, single cells, 8 leaves", 16384n, snap(bang(1, 3n, cs, store(seed))), rr)
    return Bool.and(Bool.and(Bool.and(ok0, ok1), Bool.and(ok2, ok3)), Bool.and(ok4, ok5))

# any argument after the program's own name: running on a GPU
def on.gpu(xs: List<String>) -> Bool:
  match xs:
    case Nil{}:
      False{}
    case x <> t:
      match t:
        case Nil{}:
          False{}
        case y <> u:
          True{}

def verdict.if(ok: Bool) -> IO(Unit):
  match ok:
    case True{}:
      IO.print("ok bang-gemm, bit for bit")
    case False{}:
      IO.die(Unit, 1, "bang-gemm: a check differs (see FAIL above)")

def main() -> IO(Unit):
  do IO<Unit>:
    args : List<String> <- IO.args()
    +gpu : Bool = on.gpu(args)
    r1 : Bool <- check(gpu, Case{0, 0, 8, 12, 5, 1, 1.0, 0.0}, 1, "nn 8x12x5 (4x4)")
    r2 : Bool <- check(gpu, Case{1, 0, 4, 8, 7, 3, 0.5, 0.25}, 2, "tn 4x8x7 x3, beta 0.25 (4x4)")
    r3 : Bool <- check(gpu, Case{0, 1, 6, 5, 9, 2, 1.0, 1.0}, 3, "nt 6x5x9 x2, beta 1 (cells)")
    r4 : Bool <- check(gpu, Case{1, 1, 16, 16, 33, 1, F32.neg(1.0), 0.0}, 4, "tt 16x16x33 (8x8)")
    r5 : Bool <- check(gpu, Case{0, 0, 32, 36, 40, 2, 1.0, 0.0}, 5, "nn 32x36x40 x2 (4x4)")
    r6 : Bool <- check(gpu, Case{1, 0, 16, 24, 10, 2, 0.5, 0.25}, 6, "tn 16x24x10 x2, beta 0.25 (8x8)")
    r7 : Bool <- check(gpu, Case{0, 1, 24, 8, 13, 1, 1.0, 1.0}, 7, "nt 24x8x13, beta 1 (8x8)")
    r8 : Bool <- check(gpu, Case{0, 0, 8, 16, 3, 1, 2.0, 0.0}, 8, "nn 8x16x3 (8x8, under a round)")
    verdict.if(Bool.and(Bool.and(Bool.and(r1, r2), Bool.and(r3, r4)), Bool.and(Bool.and(r5, r6), Bool.and(r7, r8))))
