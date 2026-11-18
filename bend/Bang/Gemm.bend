import Base

# The matrix product as a Bend `!` kernel (2026-11-18; the user: "I want it
# all in bend", "and make it even faster"): Bulk.bend's gemm over one store,
#
#   C[b, i, j] ← α·Σ_q op(A)[b, i, q]·op(B)[b, q, j]  (+ β·C[b, i, j] when β ≠ 0)
#
# with the definition's F32 steps (the sum from 0.0, in order of q, then
# α times it, then β's blend), so every cell comes out with its bits
# (tests/bang-gemm.bend). A view is Bulk.bend's ArrayView: op(A)[b, i, q]
# lies at ao + b·sa + i·lda + q, or + q·lda + i when transposed; C is
# never transposed. C must not overlap A or B (as bulk.c's fast path asks).
#
# A unit is a 4×4 tile of C (or one cell, when m or n is not a multiple of
# 4): a flat loop over q reads four of op(A)'s column and four of op(B)'s
# row and does the 16 products into 16 sums in registers. The `!` deals
# 2^k leaves of consecutive units over the GPU's cube; the lanes share the
# store through Base's @unsafe Array.fork, each writing only its own tile.

type F4 is Data:
  F4{x0: F32, x1: F32, x2: F32, x3: F32}

type A16 is Data:
  A16{c00: F32, c01: F32, c02: F32, c03: F32, c10: F32, c11: F32, c12: F32, c13: F32,
      c20: F32, c21: F32, c22: F32, c23: F32, c30: F32, c31: F32, c32: F32, c33: F32}

# acc + x·y, the definition's step
def mac1(+acc: F32, +x: F32, +y: F32) -> F32:
  F32.add(acc, F32.mul(x, y))

# four cells from p, st apart
def ld4.d(+x0: F32, +x1: F32, +x2: F32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x3) = r
  (s, F4{x0, x1, x2, x3})

def ld4.c(+p: U32, +st: U32, +x0: F32, +x1: F32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x2) = r
  ld4.d(x0, x1, x2, Array.get(F32, s, U32.add(p, U32.mul(3, st))))

def ld4.b(+p: U32, +st: U32, +x0: F32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x1) = r
  ld4.c(p, st, x0, x1, Array.get(F32, s, U32.add(p, U32.mul(2, st))))

def ld4.a(+p: U32, +st: U32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x0) = r
  ld4.b(p, st, x0, Array.get(F32, s, U32.add(p, st)))

def ld4(+p: U32, +st: U32, s: Array<F32>) -> Array<F32> & F4:
  ld4.a(p, st, Array.get(F32, s, p))

# the 16 sums, one step of q further
def mac(fa: F4, fb: F4, acc: A16) -> A16:
  match fa fb acc:
    case F4{+a0, +a1, +a2, +a3} F4{+b0, +b1, +b2, +b3} A16{c00, c01, c02, c03, c10, c11, c12, c13, c20, c21, c22, c23, c30, c31, c32, c33}:
      A16{mac1(c00, a0, b0), mac1(c01, a0, b1), mac1(c02, a0, b2), mac1(c03, a0, b3),
          mac1(c10, a1, b0), mac1(c11, a1, b1), mac1(c12, a1, b2), mac1(c13, a1, b3),
          mac1(c20, a2, b0), mac1(c21, a2, b1), mac1(c22, a2, b2), mac1(c23, a2, b3),
          mac1(c30, a3, b0), mac1(c31, a3, b1), mac1(c32, a3, b2), mac1(c33, a3, b3)}

# The loop's strides: op(A) along i (ais) and q (aqs), op(B) along q (bqs) and j (bjs)
type St is Data:
  St{ais: U32, aqs: U32, bqs: U32, bjs: U32}

def tile.mac(fa: F4, acc: A16, r: Array<F32> & F4) -> Array<F32> & A16:
  (s, fb) = r
  (s, mac(fa, fb, acc))

def tile.ldb(+pb: U32, +bjs: U32, acc: A16, r: Array<F32> & F4) -> Array<F32> & A16:
  (s, fa) = r
  tile.mac(fa, acc, ld4(pb, bjs, s))

# one step of q: four of op(A)'s column at pa, four of op(B)'s row at pb
def tile.step(+pa: U32, +pb: U32, +ais: U32, +bjs: U32, r: Array<F32> & A16) -> Array<F32> & A16:
  (s, acc) = r
  tile.ldb(pb, bjs, acc, ld4(pa, ais, s))

# n steps of q of a tile from op(A)'s cell pa and op(B)'s cell pb
def tile.go(n: Nat, +pa: U32, +pb: U32, +ais: U32, +aqs: U32, +bqs: U32, +bjs: U32, r: Array<F32> & A16) -> Array<F32> & A16:
  match n:
    case 0n:
      r
    case 1n+p:
      tile.go(p, U32.add(pa, aqs), U32.add(pb, bqs), ais, aqs, bqs, bjs, tile.step(pa, pb, ais, bjs, r))

# C's cell: α·sum, blended with the old value by β (Bulk.bend's gemm.blend)
def blend(z: Bool, +s: F32, +beta: F32, +old: F32) -> F32:
  match z:
    case True{}:
      s
    case False{}:
      F32.add(s, F32.mul(beta, old))

def put.fin(+i: U32, +v: F32, +beta: F32, r: Array<F32> & F32) -> Array<F32>:
  (s, +old) = r
  Array.set(F32, s, i, blend(F32.is_eq(beta, 0.0), v, beta, old))

def put(+i: U32, +alpha: F32, +beta: F32, +sum: F32, s: Array<F32>) -> Array<F32>:
  put.fin(i, F32.mul(alpha, sum), beta, Array.get(F32, s, i))

def put4(+c: U32, +alpha: F32, +beta: F32, +y0: F32, +y1: F32, +y2: F32, +y3: F32, s: Array<F32>) -> Array<F32>:
  put(U32.add(c, 3), alpha, beta, y3, put(U32.add(c, 2), alpha, beta, y2,
    put(U32.inc(c), alpha, beta, y1, put(c, alpha, beta, y0, s))))

def tile.put(+c: U32, +ldc: U32, +alpha: F32, +beta: F32, r: Array<F32> & A16) -> Array<F32>:
  (s, acc) = r
  match acc:
    case A16{c00, c01, c02, c03, c10, c11, c12, c13, c20, c21, c22, c23, c30, c31, c32, c33}:
      +l2 = U32.mul(2, ldc)
      put4(U32.add(c, U32.add(l2, ldc)), alpha, beta, c30, c31, c32, c33,
        put4(U32.add(c, l2), alpha, beta, c20, c21, c22, c23,
          put4(U32.add(c, ldc), alpha, beta, c10, c11, c12, c13,
            put4(c, alpha, beta, c00, c01, c02, c03, s))))

def a16.zero() -> A16:
  A16{0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0}

# The product's shape: tiles tm×tn of 4×4 (or 1×1: w = 1) a batch
type Gm is Data:
  Gm{w: U32, tm: U32, tn: U32, k: U32, alpha: F32, beta: F32,
     ao: U32, sa: U32, bo: U32, sb: U32, co: U32, ldc: U32, sc: U32, st: St}

def Gm.units(+g: Gm) -> U32:
  match g:
    case Gm{w, tm, tn, k, al, be, ao, sa, bo, sb, co, ldc, sc, st}:
      U32.mul(tm, tn)

# a 1×1 unit: one cell's sum, in order of q
def cell.y(+acc: F32, +x: F32, r: Array<F32> & F32) -> Array<F32> & F32:
  (s, +y) = r
  (s, mac1(acc, x, y))

def cell.x(+pb: U32, +acc: F32, r: Array<F32> & F32) -> Array<F32> & F32:
  (s, +x) = r
  cell.y(acc, x, Array.get(F32, s, pb))

def cell.step(+pa: U32, +pb: U32, r: Array<F32> & F32) -> Array<F32> & F32:
  (s, +acc) = r
  cell.x(pb, acc, Array.get(F32, s, pa))

def cell.go(n: Nat, +pa: U32, +pb: U32, +aqs: U32, +bqs: U32, r: Array<F32> & F32) -> Array<F32> & F32:
  match n:
    case 0n:
      r
    case 1n+p:
      cell.go(p, U32.add(pa, aqs), U32.add(pb, bqs), aqs, bqs, cell.step(pa, pb, r))

def cell.put(+c: U32, +alpha: F32, +beta: F32, r: Array<F32> & F32) -> Array<F32>:
  (s, +y) = r
  put(c, alpha, beta, y, s)

# unit u of the batch: bi = u / (tm·tn) of the whole, its tile (ti, tj)
def unit.do(z: Bool, +k: U32, +pa: U32, +pb: U32, +pc: U32, +ldc: U32, +al: F32, +be: F32, +st: St, s: Array<F32>) -> Array<F32>:
  match z st:
    case True{} St{ais, aqs, bqs, bjs}:
      tile.put(pc, ldc, al, be, tile.go(U32.to_nat(k), pa, pb, ais, aqs, bqs, bjs, (s, a16.zero())))
    case False{} St{ais, aqs, bqs, bjs}:
      cell.put(pc, al, be, cell.go(U32.to_nat(k), pa, pb, aqs, bqs, (s, 0.0)))

def unit.if(z: Bool, +ti: U32, +tj: U32, +bi: U32, +g: Gm, s: Array<F32>) -> Array<F32>:
  match g:
    case Gm{w, tm, tn, k, al, be, ao, sa, bo, sb, co, ldc, sc, st}:
      match st:
        case St{ais, aqs, bqs, bjs}:
          +i = U32.mul(ti, w)
          +j = U32.mul(tj, w)
          unit.do(z, k, U32.add(ao, U32.add(U32.mul(bi, sa), U32.mul(i, ais))),
            U32.add(bo, U32.add(U32.mul(bi, sb), U32.mul(j, bjs))),
            U32.add(co, U32.add(U32.mul(bi, sc), U32.add(U32.mul(i, ldc), j))),
            ldc, al, be, St{ais, aqs, bqs, bjs}, s)

def unit(+u: U32, +g: Gm, s: Array<F32>) -> Array<F32>:
  match g:
    case Gm{w, tm, tn, k, al, be, ao, sa, bo, sb, co, ldc, sc, st}:
      +tt = U32.mul(tm, tn)
      +r = U32.mod(u, tt)
      unit.if(U32.is_eq(w, 4), U32.div(r, tn), U32.mod(r, tn), U32.div(u, tt),
        Gm{w, tm, tn, k, al, be, ao, sa, bo, sb, co, ldc, sc, st}, s)

# a leaf: n units from u
def leaf.go(n: Nat, +u: U32, +g: Gm, s: Array<F32>) -> Array<F32>:
  match n:
    case 0n:
      s
    case 1n+p:
      leaf.go(p, U32.inc(u), g, unit(u, g, s))

def leaf.n(+lo: U32, +w: U32, +nu: U32) -> U32:
  Bool.pick(U32, U32.is_lt(lo, nu), U32.min(w, U32.sub(nu, lo)), 0)

def tree.join(x: Array<F32>, y: Array<F32>) -> Array<F32>:
  Array.join(F32, x, y)

# k fork levels over units [lo, lo + w·2^k) of nu; fs: two handles to the store
def tree(+k: Nat, +lo: U32, +w: U32, +nu: U32, +g: Gm, fs: Array<F32> & Array<F32>) -> Array<F32>:
  match k:
    case 0n:
      (s, s2) = fs
      tree.join(leaf.go(U32.to_nat(leaf.n(lo, w, nu)), lo, g, s), s2)
    case 1n+p:
      (s0, s1) = fs
      +h = U32.shln(w, p)
      x y = tree(p, lo, w, nu, g, Array.fork(F32, s0)) tree(p, U32.add(lo, h), w, nu, g, Array.fork(F32, s1))
      tree.join(x, y)

def leaf.w(+k: Nat, +nu: U32) -> U32:
  +n = U32.shln(1, k)
  U32.div(U32.add(nu, U32.sub(n, 1)), n)

def gemm.run(+k: Nat, +nu: U32, +g: Gm, s: Array<F32>) -> Array<F32>:
  tree(k, 0, leaf.w(k, nu), nu, g, Array.fork(F32, s))

# 4×4 tiles when m and n allow
def Gm.of(+ta: U32, +tb: U32, +m: U32, +n: U32, +k: U32, +alpha: F32,
  +ao: U32, +lda: U32, +sa: U32, +bo: U32, +ldb: U32, +sb: U32,
  +beta: F32, +co: U32, +ldc: U32, +sc: U32) -> Gm:
  +w = Bool.pick(U32, Bool.and(U32.is_eq(U32.and(m, 3), 0), U32.is_eq(U32.and(n, 3), 0)), 4, 1)
  +t = U32.is_eq(ta, 0)
  +u = U32.is_eq(tb, 0)
  Gm{w, U32.div(m, w), U32.div(n, w), k, alpha, beta, ao, sa, bo, sb, co, ldc, sc,
     St{Bool.pick(U32, t, lda, 1), Bool.pick(U32, t, 1, lda), Bool.pick(U32, u, ldb, 1), Bool.pick(U32, u, 1, ldb)}}

# C ← α·op(A)·op(B) + β·C, nb matrices, at 2^lv leaves, on the GPU
def gemm.bang(+lv: Nat, +ta: U32, +tb: U32, +m: U32, +n: U32, +k: U32, +nb: U32, +alpha: F32,
  +ao: U32, +lda: U32, +sa: U32, +bo: U32, +ldb: U32, +sb: U32,
  +beta: F32, +co: U32, +ldc: U32, +sc: U32, s: Array<F32>) -> Array<F32>:
  +g = Gm.of(ta, tb, m, n, k, alpha, ao, lda, sa, bo, ldb, sb, beta, co, ldc, sc)
  gemm.run!(lv, U32.mul(nb, Gm.units(g)), g, s)
