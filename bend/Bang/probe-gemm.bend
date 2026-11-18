import Base
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ./Gemm.bend as G

# A timing probe (2026-11-18): products of run 9's shapes (fp100m, a
# micro-batch of 16 windows of 2048: 32,768 rows), as the trainer runs
# them (Dense/Run.bend: bulk.c, cuBLAS on a GPU, its AVX2 cores on a CPU)
# and as Bang/Gemm.bend's `!` with 8×8 tiles (the default), 4×4 tiles
# (wm = 4) and 8×8 at fewer leaves. The clock counts milliseconds, so each
# is timed over many calls: bulk.c's in one queue, as the trainer runs a
# step's ops, and the bang's one after another (each `!` waits for the
# device). A at 0, B at 2^23, C at 2^24, in a store of 2^25;
# tests/bang-gemm.bend checks the bits.

type Mm is Data:
  Mm{ta: U32, tb: U32, m: U32, n: U32, k: U32, lda: U32, ldb: U32, ldc: U32}

def op(+c: Mm) -> P.Op:
  match c:
    case Mm{ta, tb, m, n, k, lda, ldb, ldc}:
      P.Mm{ta, tb, m, n, k, 1, 1.0, 0, lda, 0, 8388608, ldb, 0, 0.0, 16777216, ldc, 0}

def ops(n: Nat, +c: Mm) -> List<&2, P.Op>:
  match n:
    case 0n:
      Nil{}
    case 1n+p:
      op(c) <> ops(p, c)

def bang(+wm: U32, +lv: Nat, +c: Mm, s: Array<F32>) -> Array<F32>:
  match c:
    case Mm{ta, tb, m, n, k, lda, ldb, ldc}:
      G.gemm.bang.w(wm, lv, ta, tb, m, n, k, 1, 1.0, 0, lda, 0, 8388608, ldb, 0, 0.0, 16777216, ldc, 0, s)

def gflop(+c: Mm) -> F32:
  match c:
    case Mm{ta, tb, m, n, k, lda, ldb, ldc}:
      F32.div(F32.mul(2.0, F32.mul(U32.to_f32(m), F32.mul(U32.to_f32(n), U32.to_f32(k)))), 1000000000.0)

# a time over reps calls: microseconds a call, GFLOP/s, and C[0]
def report(+name: String, +reps: Nat, +gf: F32, +t0: Nat, r: Array<F32> & F32) -> IO(Array<F32>):
  (s, +x) = r
  do IO<Array<F32>>:
    +t1 : Nat <- IO.now()
    +ms : Nat = Nat.sub(t1, t0)
    +sec : F32 = F32.div(U32.to_f32(U32.max(U32.from_nat(ms), 1)), 1000.0)
    IO.print("  " ++ name ++ ": " ++ Nat.show(Nat.div(Nat.mul(ms, 1000n), reps)) ++ " us a call (" ++ Nat.show(ms) ++ " ms for " ++ Nat.show(reps) ++ "), "
      ++ F32.show(F32.div(F32.mul(gf, U32.to_f32(U32.from_nat(reps))), sec)) ++ " GFLOP/s (C[0] " ++ F32.show(x) ++ ")")
    return s

def run.time(+reps: Nat, +c: Mm, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    +t0 : Nat <- IO.now()
    s1 : Array<F32> <- R.run(ops(reps, c), s)
    r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, Array.get(F32, s1, 16777216))
    report("Run (bulk.c), " ++ Nat.show(reps) ++ " in one queue", reps, gflop(c), t0, r)

def bang.reps(n: Nat, +wm: U32, +lv: Nat, +c: Mm, s: Array<F32>) -> IO(Array<F32>):
  match n:
    case 0n:
      IO.pure(Array<F32>, s)
    case 1n+p:
      do IO<Array<F32>>:
        s1 : Array<F32> <- IO.pure(Array<F32>, bang(wm, lv, c, s))
        bang.reps(p, wm, lv, c, s1)

def bang.time(+reps: Nat, +wm: U32, +lv: Nat, +c: Mm, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    +t0 : Nat <- IO.now()
    s1 : Array<F32> <- bang.reps(reps, wm, lv, c, s)
    r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, Array.get(F32, s1, 16777216))
    report("bang, tiles " ++ U32.show(wm) ++ " at most, 2^" ++ Nat.show(lv) ++ " leaves", reps, gflop(c), t0, r)

def one(+name: String, +c: Mm, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    IO.print(name ++ " (" ++ F32.show(gflop(c)) ++ " GFLOP)")
    s1 : Array<F32> <- run.time(1n, c, s)
    s2 : Array<F32> <- run.time(50n, c, s1)
    s3 : Array<F32> <- bang.time(1n, 8, 14n, c, s2)
    s4 : Array<F32> <- bang.time(20n, 8, 14n, c, s3)
    s5 : Array<F32> <- bang.time(20n, 8, 13n, c, s4)
    s6 : Array<F32> <- bang.time(20n, 4, 14n, c, s5)
    run.time(50n, c, s6)

def main() -> IO(Unit):
  do IO<Unit>:
    R.gpu.on()
    s0 : Array<F32> <- IO.pure(Array<F32>, Array.new(F32, 25n, 0.001))
    s1 : Array<F32> <- one("nn 8192x768x768 (a projection, an eighth of the rows)", Mm{0, 0, 8192, 768, 768, 768, 768, 768}, s0)
    s2 : Array<F32> <- one("nn 8192x2048x768 (the MLP's up, an eighth of the rows)", Mm{0, 0, 8192, 2048, 768, 768, 2048, 2048}, s1)
    s3 : Array<F32> <- one("tn 768x768x8192 (a weight's gradient, an eighth of the rows)", Mm{1, 0, 768, 768, 8192, 768, 768, 768}, s2)
    IO.print("done")
