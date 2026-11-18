import Base
import ../Config.bend as C
import ../Dense/Op.bend as P
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Model.bend as M
import ./GlaScan.bend as G

# A timing probe (2026-11-18): GLA's state across chunks at run 9's
# setting (fp100m, a micro-batch of 16 windows of 2048, chunks of 64: 31
# steps of 786,432 lanes a layer), as the trainer runs it (Dense/Run.bend:
# bulk.c, its k4 kernel on a GPU, its cores on a CPU) and as
# Bang/GlaScan.bend's `!`: blocks of 16 lanes (version 2) and a lane a unit
# (the first version). The clock counts milliseconds, so each is timed
# over many calls: bulk.c's in one queue (as the trainer runs a step's ops)
# and one at a time, the bang's one after another (each `!` waits for the
# device). The op is the same every call (sin[0], u and B never change),
# so every call writes the same cells. The layer's workspace is placed so
# the op's cells start at 0; the store holds only them.
# tests/bang-glascan.bend checks the bits.

def region.lo(+w: L.Wg) -> U32:
  U32.min(L.Wg.sin(w), U32.min(L.Wg.u(w), L.Wg.bc(w)))

def region.hi(+m: L.Dm, +w: L.Wg) -> U32:
  +st = U32.mul(U32.mul(L.Dm.nc(m), L.Dm.h(m)), U32.mul(L.Dm.hd(m), L.Dm.hd(m)))
  U32.max(U32.add(L.Wg.sin(w), st), U32.max(U32.add(L.Wg.u(w), st), U32.add(L.Wg.bc(w), U32.mul(L.Dm.n(m), L.Dm.d(m)))))

def cell(+i: U32, s: Array<F32>) -> Array<F32> & F32:
  Array.get(F32, s, i)

# a time over reps calls: microseconds a call, and a cell
def report(+name: String, +reps: Nat, +t0: Nat, r: Array<F32> & F32) -> IO(Array<F32>):
  (s, +x) = r
  do IO<Array<F32>>:
    +t1 : Nat <- IO.now()
    +ms : Nat = Nat.sub(t1, t0)
    IO.print(name ++ ": " ++ Nat.show(Nat.div(Nat.mul(ms, 1000n), reps)) ++ " us a call (" ++ Nat.show(ms) ++ " ms for " ++ Nat.show(reps) ++ "; a cell: " ++ F32.show(x) ++ ")")
    return s

def ops(n: Nat, +m: L.Dm, +w: L.Wg) -> List<&2, P.Op>:
  match n:
    case 0n:
      Nil{}
    case 1n+p:
      M.gla.scan.op(m, w) <> ops(p, m, w)

def run.reps(n: Nat, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> IO(Array<F32>):
  match n:
    case 0n:
      IO.pure(Array<F32>, s)
    case 1n+p:
      do IO<Array<F32>>:
        s1 : Array<F32> <- R.run([M.gla.scan.op(m, w)], s)
        run.reps(p, m, w, s1)

def run.time(+q: Bool, +reps: Nat, +at: U32, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> IO(Array<F32>):
  match q:
    case True{}:
      do IO<Array<F32>>:
        +t0 : Nat <- IO.now()
        s1 : Array<F32> <- R.run(ops(reps, m, w), s)
        r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, cell(at, s1))
        report("Run (bulk.c), " ++ Nat.show(reps) ++ " in one queue", reps, t0, r)
    case False{}:
      do IO<Array<F32>>:
        +t0 : Nat <- IO.now()
        s1 : Array<F32> <- run.reps(reps, m, w, s)
        r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, cell(at, s1))
        report("Run (bulk.c), " ++ Nat.show(reps) ++ " one at a time", reps, t0, r)

def bang(bl: Bool, +k: Nat, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> Array<F32>:
  match bl:
    case True{}:
      G.gla.scan.bang(k, m, w, s)
    case False{}:
      G.gla.scan.lanes.bang(k, m, w, s)

def bang.reps(n: Nat, +bl: Bool, +k: Nat, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> IO(Array<F32>):
  match n:
    case 0n:
      IO.pure(Array<F32>, s)
    case 1n+p:
      do IO<Array<F32>>:
        s1 : Array<F32> <- IO.pure(Array<F32>, bang(bl, k, m, w, s))
        bang.reps(p, bl, k, m, w, s1)

def bang.time(+reps: Nat, +bl: Bool, +k: Nat, +at: U32, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    +t0 : Nat <- IO.now()
    s1 : Array<F32> <- bang.reps(reps, bl, k, m, w, s)
    r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, cell(at, s1))
    report("bang (" ++ Bool.pick(String, bl, "blocks of 16", "a lane a unit") ++ "), 2^" ++ Nat.show(k) ++ " leaves", reps, t0, r)

def main() -> IO(Unit):
  +c = C.Config.fp100m()
  +m = L.Dm.of.cc(c, 16n, 64)
  +w = L.Wg.at(m, U32.sub(0, region.lo(L.Wg.at(m, 0))))
  +hi = region.hi(m, w)
  +dp = Nat.add(1n, U32.log2(hi))
  +at = U32.add(L.Wg.sin(w), U32.mul(U32.mul(L.Dm.hd(m), L.Dm.hd(m)), 31))
  do IO<Unit>:
    R.gpu.on()
    IO.print("cells " ++ U32.show(hi) ++ ", store 2^" ++ Nat.show(dp) ++ ", lanes " ++ U32.show(U32.mul(U32.mul(L.Dm.b(m), L.Dm.h(m)), U32.mul(L.Dm.hd(m), L.Dm.hd(m)))) ++ ", steps " ++ U32.show(U32.sub(L.Dm.j(m), 1)))
    s0 : Array<F32> <- IO.pure(Array<F32>, Array.new(F32, dp, 0.001))
    s1 : Array<F32> <- run.time(False{}, 1n, at, m, w, s0)
    s2 : Array<F32> <- run.time(True{}, 50n, at, m, w, s1)
    s3 : Array<F32> <- run.time(False{}, 50n, at, m, w, s2)
    s4 : Array<F32> <- bang.time(1n, True{}, 14n, at, m, w, s3)
    s5 : Array<F32> <- bang.time(50n, True{}, 14n, at, m, w, s4)
    s6 : Array<F32> <- bang.time(50n, True{}, 12n, at, m, w, s5)
    s7 : Array<F32> <- bang.time(50n, True{}, 13n, at, m, w, s6)
    s8 : Array<F32> <- bang.time(10n, False{}, 14n, at, m, w, s7)
    s9 : Array<F32> <- run.time(True{}, 50n, at, m, w, s8)
    IO.print("done")
