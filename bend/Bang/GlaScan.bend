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
# upstream's bench/runtime/histogram does). The `!` deals 2^k leaves of
# consecutive lanes over the GPU's cube; a leaf and a lane are flat loops.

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

# The geometry, as gla.scan.op reads it from the layout
type Gs is Data:
  Gs{so: U32, bo: U32, du: U32, hh2: U32, bst: U32, hd: U32, h: U32,
     sb: U32, sh: U32, tb: U32, steps: U32, lanes: U32}

def Gs.of(+m: L.Dm, +w: L.Wg) -> Gs:
  +hd = L.Dm.hd(m)
  +d = L.Dm.d(m)
  +cc = L.Dm.cc(m)
  +hh2 = U32.mul(hd, hd)
  +so = L.Wg.sin(w)
  Gs{so, U32.add(L.Wg.bc(w), U32.mul(U32.sub(cc, 1), d)), U32.sub(L.Wg.u(w), so), hh2,
     U32.mul(cc, d), hd, L.Dm.h(m), U32.mul(L.Dm.j(m), hh2), U32.mul(L.Dm.nc(m), hh2),
     U32.mul(L.Dm.t(m), d), U32.sub(L.Dm.j(m), 1), U32.mul(U32.mul(L.Dm.b(m), L.Dm.h(m)), hh2)}

# lane l = ((b·H + h)·hd + r)·hd + c: its state cell and its decay cell
def lane.at(+l: U32, +g: Gs, s: Array<F32>) -> Array<F32>:
  match g:
    case Gs{so, bo, du, hh2, bst, hd, h, sb, sh, tb, steps, lanes}:
      +c = U32.mod(l, hd)
      +q = U32.div(l, hd)
      +r = U32.mod(q, hd)
      +q2 = U32.div(q, hd)
      +hh = U32.mod(q2, h)
      +b = U32.div(q2, h)
      lane.go(U32.to_nat(steps),
        U32.add(so, U32.add(U32.mul(b, sb), U32.add(U32.mul(hh, sh), U32.add(U32.mul(r, hd), c)))),
        U32.add(bo, U32.add(U32.mul(b, tb), U32.add(U32.mul(hh, hd), r))),
        du, hh2, bst, s)

# a leaf: n lanes from l
def leaf.go(n: Nat, +l: U32, +g: Gs, s: Array<F32>) -> Array<F32>:
  match n:
    case 0n:
      s
    case 1n+p:
      leaf.go(p, U32.inc(l), g, lane.at(l, g, s))

def Gs.lanes(+g: Gs) -> U32:
  match g:
    case Gs{so, bo, du, hh2, bst, hd, h, sb, sh, tb, steps, lanes}:
      lanes

# the lanes of [lo, lo + w) that exist
def leaf.n(+lo: U32, +w: U32, +nl: U32) -> U32:
  Bool.pick(U32, U32.is_lt(lo, nl), U32.min(w, U32.sub(nl, lo)), 0)

def tree.join(x: Array<F32>, y: Array<F32>) -> Array<F32>:
  Array.join(F32, x, y)

# k fork levels over the lanes [lo, lo + w·2^k); fs: two handles to the store
def tree(+k: Nat, +lo: U32, +w: U32, +g: Gs, fs: Array<F32> & Array<F32>) -> Array<F32>:
  match k:
    case 0n:
      (s, s2) = fs
      tree.join(leaf.go(U32.to_nat(leaf.n(lo, w, Gs.lanes(g))), lo, g, s), s2)
    case 1n+p:
      (s0, s1) = fs
      +h = U32.shln(w, p)
      x y = tree(p, lo, w, g, Array.fork(F32, s0)) tree(p, U32.add(lo, h), w, g, Array.fork(F32, s1))
      tree.join(x, y)

# lanes a leaf, for 2^k leaves over nl lanes
def leaf.w(+k: Nat, +nl: U32) -> U32:
  +n = U32.shln(1, k)
  U32.div(U32.add(nl, U32.sub(n, 1)), n)

# the state across chunks of every window in the store, on the GPU: 2^k
# leaves (a window of one chunk has no steps: every lane runs none)
def gla.scan(+k: Nat, +g: Gs, s: Array<F32>) -> Array<F32>:
  tree(k, 0, leaf.w(k, Gs.lanes(g)), g, Array.fork(F32, s))

def gla.scan.bang(+k: Nat, +m: L.Dm, +w: L.Wg, s: Array<F32>) -> Array<F32>:
  gla.scan!(k, Gs.of(m, w), s)
