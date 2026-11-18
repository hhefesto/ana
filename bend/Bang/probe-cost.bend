import Base
import ../Dense/Run.bend as R

# A timing probe (2026-11-18): what a `!` call costs with no work in it,
# to tell the runtime's share of a bang's time from the kernel's. A bang
# with no fork (gpu.one, a U32 through and back), and a fork tree of 2^k
# leaves over a store of 2^27 cells (as Bang/GlaScan.bend's), each leaf
# doing nothing, at 2^10, 2^12 and 2^14 leaves. The clock counts
# milliseconds, so each is timed over 50 calls.

def nil.tree(+k: Nat, fs: Array<F32> & Array<F32>) -> Array<F32>:
  match k:
    case 0n:
      (s, s2) = fs
      Array.join(F32, s, s2)
    case 1n+p:
      (s0, s1) = fs
      x y = nil.tree(p, Array.fork(F32, s0)) nil.tree(p, Array.fork(F32, s1))
      Array.join(F32, x, y)

def nil.run(+k: Nat, s: Array<F32>) -> Array<F32>:
  nil.tree(k, Array.fork(F32, s))

def one.reps(n: Nat, +x: U32) -> IO(U32):
  match n:
    case 0n:
      IO.pure(U32, x)
    case 1n+p:
      do IO<U32>:
        y : U32 <- IO.pure(U32, R.gpu.one!(x))
        one.reps(p, y)

def nil.reps(n: Nat, +k: Nat, s: Array<F32>) -> IO(Array<F32>):
  match n:
    case 0n:
      IO.pure(Array<F32>, s)
    case 1n+p:
      do IO<Array<F32>>:
        s1 : Array<F32> <- IO.pure(Array<F32>, nil.run!(k, s))
        nil.reps(p, k, s1)

def show(+name: String, +reps: Nat, +t0: Nat, +t1: Nat) -> IO(Unit):
  +ms = Nat.sub(t1, t0)
  IO.print(name ++ ": " ++ Nat.show(Nat.div(Nat.mul(ms, 1000n), reps)) ++ " us a call (" ++ Nat.show(ms) ++ " ms for " ++ Nat.show(reps) ++ ")")

def nil.time(+k: Nat, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    +t0 : Nat <- IO.now()
    s1 : Array<F32> <- nil.reps(50n, k, s)
    +t1 : Nat <- IO.now()
    show("a fork tree of 2^" ++ Nat.show(k) ++ " empty leaves over the store", 50n, t0, t1)
    return s1

def main() -> IO(Unit):
  do IO<Unit>:
    R.gpu.on()
    +t0 : Nat <- IO.now()
    y : U32 <- one.reps(50n, 7)
    +t1 : Nat <- IO.now()
    show("a bang with no fork (gpu.one)", 50n, t0, t1)
    s0 : Array<F32> <- IO.pure(Array<F32>, Array.new(F32, 27n, 0.001))
    s1 : Array<F32> <- IO.pure(Array<F32>, nil.run!(14n, s0))
    s2 : Array<F32> <- nil.time(10n, s1)
    s3 : Array<F32> <- nil.time(12n, s2)
    s4 : Array<F32> <- nil.time(14n, s3)
    s5 : Array<F32> <- nil.time(14n, s4)
    IO.print("done " ++ U32.show(y))
