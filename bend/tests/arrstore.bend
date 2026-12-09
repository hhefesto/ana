import Base
import ../Bulk.bend as B
import ../BulkIo.bend as BI
import ../../../pb/lib/Arr.bend as A

# ana's bulk ops on bendbis's array (bendbis DESIGN.md, "ana-fit", the
# array type; lib/Arr.bend, its laws lib/ana/ARR.bend). Needs the bendbis
# tree beside this one (../../../pb, the scratch layout of the ana-fit work).
#
# The law tested: an op whose cells all lie in one leaf of an Arr, run on
# that leaf (Arr.on.io) at its offsets minus the leaf's first cell, leaves
# the Arr's cells (its list) what the same op leaves in one Base array
# holding the same cells, at the op's own offsets. So an Arr store past
# 2^31 cells runs ana's products and einsums leaf by leaf, with the bits
# they have on a Base store. Each case: a store of 2^16 random cells, as a
# Base array and as an Arr of 4 leaves of 2^14; an einsum and a product in
# a leaf picked by the seed; then every cell's bits compared. With `ref`
# among the arguments the ops are Bulk.bend's definitions, else the
# effects (bulk.c). Prints one line per case and the count that differ.

def nx(s: U32) -> U32:
  U32.add(U32.mul(s, 1664525), 1013904223)

def cell(+s: U32) -> F32:
  F32.sub(F32.div(U32.to_f32(U32.shrn(s, 8n)), 16777216.0), 0.5)

def fill.b(n: Nat, a: Array<F32>, +i: U32, +s: U32) -> Array<F32>:
  match n:
    case 0n:
      a
    case 1n+p:
      fill.b(p, Array.set(F32, a, i, cell(s)), U32.inc(i), nx(s))

def fill.x(n: Nat, a: A.Arr<F32>, +i: U32, +s: U32) -> A.Arr<F32>:
  match n:
    case 0n:
      a
    case 1n+p:
      fill.x(p, A.set(~F32, a, i, cell(s)), U32.inc(i), nx(s))

# 2^16 cells, 4 leaves of 2^14
def L() -> U32:
  16384

def v(o: U32, st: List<&2, U32>) -> B.View:
  B.View{o, st, B.IxNo{}}

def expr() -> B.Ex:
  B.E2{0, B.E2{2, B.EIn{0}, B.EIn{1}}, B.E1{4, B.EIn{0}}}

# an einsum over rows x cols, its views at base + offsets
def es(+base: U32, +rows: U32, +cols: U32, +op: U32) -> B.Es:
  B.Es{[rows, cols], 2, op, 1, v(U32.add(base, 9000), [1, 0]), [v(base, [cols, 1]), v(U32.add(base, 4000), [cols, 1])], expr()}

# a product of m x k by k x n into C, all in the leaf at base
def mm(+by: Bool, +base: U32, +m: U32, +n: U32, +k: U32, x: Array<F32>) -> IO(Array<F32>):
  BI.mm.by(by, 0, 1, m, n, k, 1, 0.75, U32.add(base, 100), k, 0, U32.add(base, 3000), k, 0, F32.neg(0.25), U32.add(base, 12000), n, 0, x)

def ops(+by: Bool, +base: U32, +s: U32, x: Array<F32>) -> IO(Array<F32>):
  +rows = U32.add(3, U32.mod(s, 9))
  +cols = U32.add(17, U32.mod(nx(s), 61))
  do IO<Array<F32>>:
    y : Array<F32> <- BI.einsum.by(by, es(base, rows, cols, U32.mod(s, 2)), x)
    mm(by, base, U32.add(1, U32.mod(s, 7)), U32.add(5, U32.mod(nx(s), 23)), U32.add(3, U32.mod(nx(nx(s)), 29)), y)

def tr.list(t: A.Tr<F32>) -> List<F32>:
  match t:
    case A.Lf{a}:
      Array.to_list(~F32, a)
    case A.Br{lo, hi}:
      List.append(&1, F32, tr.list(lo), tr.list(hi))

def x.list(x: A.Arr<F32>) -> List<F32>:
  match x:
    case A.One{a}:
      Array.to_list(~F32, a)
    case A.Big{n, hs, t}:
      tr.list(t)

def diff(xs: List<F32>, ys: List<F32>, +k: U32) -> U32:
  match xs ys:
    case Con{x, xr} Con{y, yr}:
      diff(xr, yr, U32.add(k, Bool.to_u32(Bool.not(U32.is_eq(F32.bits(x), F32.bits(y))))))
    case Nil{} Nil{}:
      k
    case _ _:
      U32.add(k, 1000000)

def same(b: Array<F32>, x: A.Arr<F32>) -> U32:
  diff(Array.to_list(~F32, b), x.list(x), 0)

def case.say(+c: U32, +s: U32, +bad: U32) -> IO(U32):
  do IO<U32>:
    IO.print("seed " ++ U32.show(s) ++ " leaf " ++ U32.show(c) ++ ": " ++ U32.show(bad) ++ " cells differ")
    return bad

def one(+by: Bool, +s: U32) -> IO(U32):
  +c = U32.mod(U32.shrn(s, 4n), 4)
  +base = U32.mul(c, L())
  do IO<U32>:
    b : Array<F32> <- ops(by, base, s, fill.b(65536n, Array.new(F32, 16n, 0.0), 0, s))
    x : A.Arr<F32> <- A.on.io(~F32, fill.x(65536n, A.new(~F32, 16n, 14n, 0.0), 0, s), U32.to_nat(base), a => ops(by, 0, s, a))
    case.say(c, s, same(b, x))

def cases(+by: Bool, n: Nat, +s: U32, +bad: U32) -> IO(U32):
  match n:
    case 0n:
      IO.pure(U32, bad)
    case 1n+p:
      do IO<U32>:
        k : U32 <- one(by, s)
        cases(by, p, nx(s), U32.add(bad, k))

def main() -> IO(Unit):
  do IO<Unit>:
    +by : Bool <- BI.ref()
    bad : U32 <- cases(by, 24n, 20261208, 0)
    IO.print(Bool.pick(String, by, "ref", "effects") ++ ": " ++ U32.show(bad) ++ " cells differ in all")
