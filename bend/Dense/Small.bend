import Base
import ../Bulk.bend as B
import ./Ex.bend as X
import ./Op.bend as P

# Small products as einsums: a program rewrite (bendbis's DESIGN.md, "ana's
# training twice as fast", K4; the user, 2026-11-28: "/goal ana's training
# with bendbis should be twice as fast as training with vanilla bend. Use the
# functor adjunction approach for insight and denotational design").
#
# GLA's chunk products are thousands of tiny matrices at once (16x64x64,
# 64x64x16, 16x64x16, each 6,144 of them at run 9's setting). cuBLAS runs
# them at 4.3 TFLOP/s on the 5090 (60.6 ms of run 9's 886 ms step, against
# 75 TFLOP/s for the big products), so they go to bulk.c's einsum kernels
# instead, which take any batch of any shape.
#
# The law (Bulk.bend's definitions): for α = 1 and β 0 or 1,
#   mm(A, B, C)  =  einsum over (b, i, j, q), q reduced, of op(A)(b, i, q) ·
#                   op(B)(b, q, j), into C(b, i, j), adding to C when β = 1
# term for term: gemm.dot sums q in order from 0.0 with the F32 steps
# acc + a·b, as Es.red does (its one reduced index, in order, from
# Es.init 0 = 0.0, by Es.comb r + t); α = 1 scales nothing (1·s = s);
# β = 1 adds C as s + 1·c = s + c, as Es.put adds c + s (a float sum is
# commutative); β = 0 writes s, as acc 0 does. So the bits are the same on
# the CPU (tests/small.bend). On a GPU the product was cuBLAS's (TF32 by
# default) and the einsum is bulk.c's kernel (F32): other bits, closer to
# the definition.
#
# Measured, and not used (run/v9/speed/s8, one rented 5090, 2026-11-28):
# bulk.c's einsum kernels run these 432 einsums a step in 532 ms, against
# cuBLAS's 60.6 ms for the products (a thread an output, the inputs read
# from memory term by term): run 9's step 1,313 ms against 826 without the
# rewrite. The trainer keeps the products. The rewrite stays, with its law
# and its test, for an einsum kernel that tiles (one block a matrix in
# shared memory), which would make it pay.

# op(X)(b, r, c)'s strides over (b, i, j, q) for A (rows i, columns q) and B
# (rows q, columns j); stored transposed when t is not 0
def a.st(+t: U32, +s: U32, +ld: U32) -> List<&2, U32>:
  Bool.pick(List<&2, U32>, U32.is_eq(t, 0), [s, ld, 0, 1], [s, 1, 0, ld])

def b.st(+t: U32, +s: U32, +ld: U32) -> List<&2, U32>:
  Bool.pick(List<&2, U32>, U32.is_eq(t, 0), [s, 0, 1, ld], [s, 0, ld, 1])

def es(+ta: U32, +tb: U32, +m: U32, +n: U32, +k: U32, +nb: U32, +ao: U32, +lda: U32, +sa: U32,
       +bo: U32, +ldb: U32, +sb: U32, +acc: U32, +co: U32, +ldc: U32, +sc: U32) -> B.Es:
  B.Es{[nb, m, n, k], 8, 0, acc, P.view(co, [sc, ldc, 1, 0]),
    [P.view(ao, a.st(ta, sa, lda)), P.view(bo, b.st(tb, sb, ldb))], X.mul(X.x(0), X.x(1))}

# small: every side at most 64, at least lo of them (256 in the trainer)
def small(+lo: U32, +m: U32, +n: U32, +k: U32, +nb: U32) -> Bool:
  Bool.and(Bool.and(U32.is_le(m, 64), U32.is_le(n, 64)), Bool.and(U32.is_le(k, 64), U32.is_le(lo, nb)))

def one.if(z: Bool, op: P.Op, e: P.Op) -> P.Op:
  match z:
    case True{}:
      e
    case False{}:
      op

def one(+lo: U32, op: P.Op) -> P.Op:
  match op:
    case P.Mm{+ta, +tb, +m, +n, +k, +nb, +al, +ao, +lda, +sa, +bo, +ldb, +sb, +be, +co, +ldc, +sc}:
      one.if(Bool.and(small(lo, m, n, k, nb), Bool.and(F32.is_eq(al, 1.0), Bool.or(F32.is_eq(be, 0.0), F32.is_eq(be, 1.0)))),
        P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc},
        P.ein(es(ta, tb, m, n, k, nb, ao, lda, sa, bo, ldb, sb, Bool.pick(U32, F32.is_eq(be, 0.0), 0, 1), co, ldc, sc), True{}))
    case P.Ein{es, spec, g}:
      P.Ein{es, spec, g}
    case P.Seq{es, k, rev, c, spec, sl, g}:
      P.Seq{es, k, rev, c, spec, sl, g}

# the rewrite: each small product (at least lo matrices) an einsum, every
# other op as it is
def einsums.at(+lo: U32, ops: List<&2, P.Op>) -> List<&2, P.Op>:
  match ops:
    case Nil{}:
      Nil{}
    case op <> t:
      one(lo, op) <> einsums.at(lo, t)

# the trainer's: products of at least 256 matrices
def einsums(ops: List<&2, P.Op>) -> List<&2, P.Op>:
  einsums.at(256, ops)

def mm.one(op: P.Op) -> Nat:
  match op:
    case P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc}:
      1n
    case P.Ein{es, spec, g}:
      0n
    case P.Seq{es, k, rev, c, spec, sl, g}:
      0n

# the products a program has, and those einsums.at(lo) turns into einsums
def mms(ops: List<&2, P.Op>) -> Nat:
  match ops:
    case Nil{}:
      0n
    case op <> t:
      Nat.add(mm.one(op), mms(t))

