import Base
import ../Config.bend as C
import ../Dense/Run.bend as R
import ../Dense/Layout.bend as L
import ../Dense/Model.bend as M
import ./GlaScan.bend as G

# A timing probe (2026-11-18): GLA's state across chunks at run 9's
# setting (fp100m, a micro-batch of 16 windows of 2048, chunks of 64: 31
# steps of 786,432 lanes a layer), as the trainer runs it (Dense/Run.bend:
# bulk.c, its k4 kernel on a GPU, its cores on a CPU) and as
# Bang/GlaScan.bend's `!` at 2^10, 2^12 and 2^14 leaves. The layer's
# workspace is placed so the op's cells start at 0; the store holds only
# them. tests/bang-glascan.bend checks the bits; this prints the times
# and one cell of each result.

def region.lo(+w: L.Wg) -> U32:
  U32.min(L.Wg.sin(w), U32.min(L.Wg.u(w), L.Wg.bc(w)))

def region.hi(+m: L.Dm, +w: L.Wg) -> U32:
  +st = U32.mul(U32.mul(L.Dm.nc(m), L.Dm.h(m)), U32.mul(L.Dm.hd(m), L.Dm.hd(m)))
  U32.max(U32.add(L.Wg.sin(w), st), U32.max(U32.add(L.Wg.u(w), st), U32.add(L.Wg.bc(w), U32.mul(L.Dm.n(m), L.Dm.d(m)))))

def cell.fin(r: Array<F32> & F32) -> Array<F32> & F32:
  r

def cell(+i: U32, s: Array<F32>) -> Array<F32> & F32:
  Array.get(F32, s, i)

def show.ms(+name: String, +t0: Nat, +t1: Nat, +x: F32) -> IO(Unit):
  IO.print(name ++ ": " ++ Nat.show(Nat.sub(t1, t0)) ++ " ms (a cell: " ++ F32.show(x) ++ ")")

def time.fin(+name: String, +t0: Nat, r: Array<F32> & F32) -> IO(Array<F32>):
  (s, +x) = r
  do IO<Array<F32>>:
    +t1 : Nat <- IO.now()
    show.ms(name, t0, t1, x)
    return s

def bang.time(+k: Nat, +at: U32, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> IO(Array<F32>):
  do IO<Array<F32>>:
    +t0 : Nat <- IO.now()
    r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, cell(at, G.gla.scan.bang(k, m, w, s)))
    time.fin("bang, 2^" ++ Nat.show(k) ++ " leaves", t0, r)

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
    +t0 : Nat <- IO.now()
    s1 : Array<F32> <- R.run([M.gla.scan.op(m, w)], s0)
    r : Array<F32> & F32 <- IO.pure(Array<F32> & F32, cell(at, s1))
    s2 : Array<F32> <- time.fin("Run (bulk.c)", t0, r)
    +t2 : Nat <- IO.now()
    s2b : Array<F32> <- R.run([M.gla.scan.op(m, w)], s2)
    rb : Array<F32> & F32 <- IO.pure(Array<F32> & F32, cell(at, s2b))
    s2c : Array<F32> <- time.fin("Run (bulk.c), again", t2, rb)
    s3 : Array<F32> <- bang.time(10n, at, m, w, s2c)
    s4 : Array<F32> <- bang.time(12n, at, m, w, s3)
    s5 : Array<F32> <- bang.time(14n, at, m, w, s4)
    s6 : Array<F32> <- bang.time(14n, at, m, w, s5)
    IO.print("done")
