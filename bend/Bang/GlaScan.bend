import Base
import ../Dense/Layout.bend as L

# GLA's state across chunks as a Bend `!` kernel (2026-11-18; the user:
# "I want it all in bend", "and make it even faster"): the first of the
# trainer's GPU programs moved out of bulk.c. It is gla.scan.op
# (Dense/Model.bend), a Seq along jj, written out: for every lane
# (b, h, r, c) of a micro-batch's windows, heads and state cells, and jj
# from 0 to J-2,
#
#   sin[jj+1] = 0.0 + (exp(B_last[jj]) · sin[jj] + u[jj])
#
# the very F32 steps of the Seq's slices as Bulk.bend's einsum.ref takes
# them (its sum starts at 0.0 and adds the one term; tests/bang-glascan.bend
# compares every cell's bits). Where they lie (Dense/Layout.bend, Wg):
#
#   sin[jj] of (b, h, r, c)  at sin + jj·hd² + b·J·hd² + h·NC·hd² + r·hd + c
#   u[jj]                    at u + (the same)
#   B_last[jj] of (b, h, r)  at bc + (cc-1)·d + jj·cc·d + b·t·d + h·hd + r
#
# A lane reads and writes only its own cells, and B, which no lane writes,
# so the lanes share the store through Base's @unsafe Array.fork (as
# upstream's bench/runtime/histogram does).
#
# Version 2 (11-18, after the first run on the 5090: 3-7 ms against
# bulk.c's 1): a unit is a block of 16 lanes side by side in c (when hd is
# a multiple of 16; else one lane, the first version's loop). The block's
# 16 lanes share their decay, so a step reads B once and takes one exp;
# it keeps the 16 states in registers (the cell it reads is the one it
# wrote a step before, so the bits are the same), reads its 16 u cells
# (64 contiguous bytes) before it writes anything, then writes the 16 new
# states.

# One step of a lane: s[a + hh2] = 0.0 + (exp(e) · s[a] + s[a + du])
def lane.put(+a: U32, +hh2: U32, +e: F32, +x: F32, r: Array<F32> & F32) -> Array<F32>:
  (s, y) = r
  Array.set(F32, s, U32.add(a, hh2), F32.add(0.0, F32.add(F32.mul(F32.exp(e), x), y)))

def lane.x(+a: U32, +du: U32, +hh2: U32, +e: F32, r: Array<F32> & F32) -> Array<F32>:
  (s, x) = r
  lane.put(a, hh2, e, x, Array.get(F32, s, U32.add(a, du)))

def lane.e(+a: U32, +du: U32, +hh2: U32, r: Array<F32> & F32) -> Array<F32>:
  (s, e) = r
  lane.x(a, du, hh2, e, Array.get(F32, s, a))

# n steps of one lane from its state cell a and its decay cell bb
def lane.go(n: Nat, +a: U32, +bb: U32, +du: U32, +hh2: U32, +bst: U32, s: Array<F32>) -> Array<F32>:
  match n:
    case 0n:
      s
    case 1n+p:
      lane.go(p, U32.add(a, hh2), U32.add(bb, bst), du, hh2, bst, lane.e(a, du, hh2, Array.get(F32, s, bb)))

# Four cells side by side
type F4 is Data:
  F4{x0: F32, x1: F32, x2: F32, x3: F32}

def ld4.d(+x0: F32, +x1: F32, +x2: F32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x3) = r
  (s, F4{x0, x1, x2, x3})

def ld4.c(+p: U32, +x0: F32, +x1: F32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x2) = r
  ld4.d(x0, x1, x2, Array.get(F32, s, U32.add(p, 3)))

def ld4.b(+p: U32, +x0: F32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x1) = r
  ld4.c(p, x0, x1, Array.get(F32, s, U32.add(p, 2)))

def ld4.a(+p: U32, r: Array<F32> & F32) -> Array<F32> & F4:
  (s, x0) = r
  ld4.b(p, x0, Array.get(F32, s, U32.inc(p)))

def ld4(+p: U32, s: Array<F32>) -> Array<F32> & F4:
  ld4.a(p, Array.get(F32, s, p))

# Sixteen cells side by side, as four F4
def ld16.d(f0: F4, f1: F4, f2: F4, r: Array<F32> & F4) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, f3) = r
  (s, f0, f1, f2, f3)

def ld16.c(+p: U32, f0: F4, f1: F4, r: Array<F32> & F4) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, f2) = r
  ld16.d(f0, f1, f2, ld4(U32.add(p, 12), s))

def ld16.b(+p: U32, f0: F4, r: Array<F32> & F4) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, f1) = r
  ld16.c(p, f0, f1, ld4(U32.add(p, 8), s))

def ld16.a(+p: U32, r: Array<F32> & F4) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, f0) = r
  ld16.b(p, f0, ld4(U32.add(p, 4), s))

def ld16(+p: U32, s: Array<F32>) -> Array<F32> & F4 & F4 & F4 & F4:
  ld16.a(p, ld4(p, s))

# the step's arithmetic, a lane's (lane.put's) with ex = exp(e)
def upd1(+ex: F32, +x: F32, +y: F32) -> F32:
  F32.add(0.0, F32.add(F32.mul(ex, x), y))

def upd4(+ex: F32, x: F4, y: F4) -> F4:
  match x y:
    case F4{+x0, +x1, +x2, +x3} F4{+y0, +y1, +y2, +y3}:
      F4{upd1(ex, x0, y0), upd1(ex, x1, y1), upd1(ex, x2, y2), upd1(ex, x3, y3)}

def st4(+p: U32, +x0: F32, +x1: F32, +x2: F32, +x3: F32, s: Array<F32>) -> Array<F32>:
  Array.set(F32, Array.set(F32, Array.set(F32, Array.set(F32, s, p, x0), U32.inc(p), x1), U32.add(p, 2), x2), U32.add(p, 3), x3)

# the 16 new states written at o, and kept
def blk.put(+o: U32, n0: F4, n1: F4, n2: F4, n3: F4, s: Array<F32>) -> Array<F32> & F4 & F4 & F4 & F4:
  match n0 n1 n2 n3:
    case F4{+v0, +v1, +v2, +v3} F4{+v4, +v5, +v6, +v7} F4{+v8, +v9, +v10, +v11} F4{+v12, +v13, +v14, +v15}:
      (st4(U32.add(o, 12), v12, v13, v14, v15, st4(U32.add(o, 8), v8, v9, v10, v11,
         st4(U32.add(o, 4), v4, v5, v6, v7, st4(o, v0, v1, v2, v3, s)))),
       F4{v0, v1, v2, v3}, F4{v4, v5, v6, v7}, F4{v8, v9, v10, v11}, F4{v12, v13, v14, v15})

def blk.y(+o: U32, +ex: F32, x0: F4, x1: F4, x2: F4, x3: F4, r: Array<F32> & F4 & F4 & F4 & F4) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, y0, y1, y2, y3) = r
  blk.put(o, upd4(ex, x0, y0), upd4(ex, x1, y1), upd4(ex, x2, y2), upd4(ex, x3, y3), s)

def blk.e(+a: U32, +du: U32, +hh2: U32, x0: F4, x1: F4, x2: F4, x3: F4, r: Array<F32> & F32) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, e) = r
  blk.y(U32.add(a, hh2), F32.exp(e), x0, x1, x2, x3, ld16(U32.add(a, du), s))

# one step of a block: its decay, its 16 u cells, its 16 new states
def blk.step(+a: U32, +bb: U32, +du: U32, +hh2: U32, r: Array<F32> & F4 & F4 & F4 & F4) -> Array<F32> & F4 & F4 & F4 & F4:
  (s, x0, x1, x2, x3) = r
  blk.e(a, du, hh2, x0, x1, x2, x3, Array.get(F32, s, bb))

def blk.fin(r: Array<F32> & F4 & F4 & F4 & F4) -> Array<F32>:
  (s, x0, x1, x2, x3) = r
  s

# n steps of a block from its first state cell a and its decay cell bb; r:
# the store and the block's states at a
def blk.go(n: Nat, +a: U32, +bb: U32, +du: U32, +hh2: U32, +bst: U32, r: Array<F32> & F4 & F4 & F4 & F4) -> Array<F32>:
  match n:
    case 0n:
      blk.fin(r)
    case 1n+p:
      blk.go(p, U32.add(a, hh2), U32.add(bb, bst), du, hh2, bst, blk.step(a, bb, du, hh2, r))

# The geometry, as gla.scan.op reads it from the layout; bl: blocks of 16
# lanes (hd a multiple of 16), units: blocks or lanes
type Gs is Data:
  Gs{so: U32, bo: U32, du: U32, hh2: U32, bst: U32, hd: U32, h: U32,
     sb: U32, sh: U32, tb: U32, steps: U32, bl: Bool, units: U32}

def Gs.of(+m: L.Dm, +w: L.Wg, +bl: Bool) -> Gs:
  +hd = L.Dm.hd(m)
  +d = L.Dm.d(m)
  +cc = L.Dm.cc(m)
  +hh2 = U32.mul(hd, hd)
  +so = L.Wg.sin(w)
  +lanes = U32.mul(U32.mul(L.Dm.b(m), L.Dm.h(m)), hh2)
  Gs{so, U32.add(L.Wg.bc(w), U32.mul(U32.sub(cc, 1), d)), U32.sub(L.Wg.u(w), so), hh2,
     U32.mul(cc, d), hd, L.Dm.h(m), U32.mul(L.Dm.j(m), hh2), U32.mul(L.Dm.nc(m), hh2),
     U32.mul(L.Dm.t(m), d), U32.sub(L.Dm.j(m), 1), bl, Bool.pick(U32, bl, U32.shrn(lanes, 4n), lanes)}

# blocks when hd allows
def Gs.auto(+m: L.Dm, +w: L.Wg) -> Gs:
  Gs.of(m, w, U32.is_eq(U32.and(L.Dm.hd(m), 15), 0))

# unit x: lane l = x (or the block's first lane l = 16·x), l = ((b·H + h)·hd + r)·hd + c
def unit.go(bl: Bool, +n: Nat, +a: U32, +bb: U32, +du: U32, +hh2: U32, +bst: U32, s: Array<F32>) -> Array<F32>:
  match bl:
    case True{}:
      blk.go(n, a, bb, du, hh2, bst, ld16(a, s))
    case False{}:
      lane.go(n, a, bb, du, hh2, bst, s)

def unit(+x: U32, +g: Gs, s: Array<F32>) -> Array<F32>:
  match g:
    case Gs{so, bo, du, hh2, bst, hd, h, sb, sh, tb, steps, bl, units}:
      +l = Bool.pick(U32, bl, U32.shln(x, 4n), x)
      +c = U32.mod(l, hd)
      +q = U32.div(l, hd)
      +r = U32.mod(q, hd)
      +q2 = U32.div(q, hd)
      +hh = U32.mod(q2, h)
      +b = U32.div(q2, h)
      unit.go(bl, U32.to_nat(steps),
        U32.add(so, U32.add(U32.mul(b, sb), U32.add(U32.mul(hh, sh), U32.add(U32.mul(r, hd), c)))),
        U32.add(bo, U32.add(U32.mul(b, tb), U32.add(U32.mul(hh, hd), r))),
        du, hh2, bst, s)

# a leaf: n units from x
def leaf.go(n: Nat, +x: U32, +g: Gs, s: Array<F32>) -> Array<F32>:
  match n:
    case 0n:
      s
    case 1n+p:
      leaf.go(p, U32.inc(x), g, unit(x, g, s))

def Gs.units(+g: Gs) -> U32:
  match g:
    case Gs{so, bo, du, hh2, bst, hd, h, sb, sh, tb, steps, bl, units}:
      units

# the units of [lo, lo + w) that exist
def leaf.n(+lo: U32, +w: U32, +nu: U32) -> U32:
  Bool.pick(U32, U32.is_lt(lo, nu), U32.min(w, U32.sub(nu, lo)), 0)

def tree.join(x: Array<F32>, y: Array<F32>) -> Array<F32>:
  Array.join(F32, x, y)

# k fork levels over the units [lo, lo + w·2^k); fs: two handles to the store
def tree(+k: Nat, +lo: U32, +w: U32, +g: Gs, fs: Array<F32> & Array<F32>) -> Array<F32>:
  match k:
    case 0n:
      (s, s2) = fs
      tree.join(leaf.go(U32.to_nat(leaf.n(lo, w, Gs.units(g))), lo, g, s), s2)
    case 1n+p:
      (s0, s1) = fs
      +h = U32.shln(w, p)
      x y = tree(p, lo, w, g, Array.fork(F32, s0)) tree(p, U32.add(lo, h), w, g, Array.fork(F32, s1))
      tree.join(x, y)

# units a leaf, for 2^k leaves over nu units
def leaf.w(+k: Nat, +nu: U32) -> U32:
  +n = U32.shln(1, k)
  U32.div(U32.add(nu, U32.sub(n, 1)), n)

# the state across chunks of every window in the store, on the GPU: 2^k
# leaves (a window of one chunk has no steps: every unit runs none)
def gla.scan(+k: Nat, +g: Gs, s: Array<F32>) -> Array<F32>:
  tree(k, 0, leaf.w(k, Gs.units(g)), g, Array.fork(F32, s))

def gla.scan.bang(+k: Nat, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> Array<F32>:
  gla.scan!(k, Gs.auto(m, w), s)

# the first version's loop (a lane a unit), kept for the probes
def gla.scan.lanes.bang(+k: Nat, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> Array<F32>:
  gla.scan!(k, Gs.of(m, w, False{}), s)
