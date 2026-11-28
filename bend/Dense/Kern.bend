import Base
import ../Bulk.bend as B
import ./Op.bend as P

# Kernel programs: what a faster executor runs in place of a program
# (2026-11-28, the user: "/goal ana's training with bendbis should be twice
# as fast as training with vanilla bend. Use the functor adjunction
# approach for insight and denotational design"; bendbis's DESIGN.md, "ana's
# training twice as fast", step K0).
#
# The denotation is Op.bend's: a program is a list of ops, and P.run gives
# it its meaning, a function from the store to the store. P.run is a monoid
# homomorphism (run.app below): the empty program means the identity, and
# p ++ q means q after p.
#
# Programs are the free monoid on ops, so a compiler into kernel programs is
# fixed by what one op becomes and by how two kernel programs compose:
#
#   L      a launch, one GPU kernel: LOne runs one op as Op.bend defines it;
#          LMap runs a group of pointwise maps (einsums over the same n
#          cells, no reduction) point by point, every op of the group at
#          cell 0, then at cell 1, ..., so a value one map writes is read
#          by the next one from the same lane, not from a second pass over
#          memory.
#   low    G, back to plain programs: a kernel program's ops in order. Its
#          meaning, run, is the reference every executor is checked against.
#   C      the compiler: foldr of push, which puts an op in front of the
#          kernel program after it, fusing it into the first launch when
#          fuse allows. F, vanilla's one launch an op, is C with fuse always
#          False.
#   join   the composition ⊗ of kernel programs: C of the two programs' ops.
#
# The laws below (checked with --verdict) are the adjunction's part that
# needs no floats: low is a monoid homomorphism (low.app), low ∘ C is the
# identity (low.C: compiling keeps every op, in order), C is a homomorphism
# into (kernel programs, join) (C.hom), and so run ∘ C = P.run (run.C).
#
# What fuse must guarantee, and the tests check (tests/kern.bend, bit for
# bit, on the CPU; three mutants of fuse and of the executor fail them):
# running a group point by point gives the store that running its ops one
# after another does, L.exec(LMap{ops}, s) == P.run(ops, s). It holds when
# the group's ops share one loop (the same sizes, no reduced index), each
# writes a lane (at the loop's i-th point, in order, the cell off + i: the
# row-major strides), and every cell written is either outside every
# region the group reads or writes (a lane, or the box any other view
# spans), or in a lane with the very same offset: then at point i each op
# reads exactly the values the ops before it left there, and nothing it
# reads is written at another point. The values are computed by Bulk.bend's
# own steps (Es.red, Es.init, the same F32 adds), so the bits are the same,
# not just close.
#
# On run 9's step (kern-perf fp100m 4 16, 2026-11-28) this one rule takes
# the launches from 9,747 to 9,319: zero 1 → 1, forward 443 → 434, backward
# 1,262 → 1,253 (each run 4 times a step), update 2,926 → 2,570. Most of the
# forward's maps sit between a reduction and a product, so the rules that
# matter next are the ones that join those (a row's reduction with the maps
# around it; same-shape products batched; a product's epilogue).

# Launches -------------------------------------------------------------------

type L is Data:
  LOne{op: P.Op}
  LMap{ops: List<&2, P.Op>}

def L.ops(l: L) -> List<&2, P.Op>:
  match l:
    case LOne{op}:
      [op]
    case LMap{ops}:
      ops

# G: a kernel program's ops, in order
def low(ks: List<&2, L>) -> List<&2, P.Op>:
  match ks:
    case Nil{}:
      Nil{}
    case k <> t:
      List.append(&2, P.Op, L.ops(k), low(t))

# the meaning of a kernel program: its ops' meaning
def run(ks: List<&2, L>, s: Array<F32>) -> Array<F32>:
  P.run(low(ks), s)

# Regions ------------------------------------------------------------------

# the cells a view touches in a map over the loop sizes ns: a lane (at the
# loop's i-th point, in order, the cell off + i; w is the point count) or a
# box (any other view: the cells from off to the farthest it reaches, w of
# them)
type Rg is Data:
  Rg{lane: Bool, o: U32, w: U32}

def Rg.lane(+r: Rg) -> Bool:
  match r:
    case Rg{lane, o, w}:
      lane

def Rg.o(+r: Rg) -> U32:
  match r:
    case Rg{lane, o, w}:
      o

def Rg.w(+r: Rg) -> U32:
  match r:
    case Rg{lane, o, w}:
      w

# the loop's point count
def size(ns: List<&2, U32>) -> U32:
  match ns:
    case Nil{}:
      1
    case n <> t:
      U32.mul(n, size(t))

# a lane's strides: row-major over ns
def lane.st(ns: List<&2, U32>) -> List<&2, U32>:
  match ns:
    case Nil{}:
      Nil{}
    case n <> +t:
      size(t) <> lane.st(t)

def st.eq(a: List<&2, U32>, b: List<&2, U32>) -> Bool:
  match a b:
    case Nil{} Nil{}:
      True{}
    case x <> at y <> bt:
      Bool.and(U32.is_eq(x, y), st.eq(at, bt))
    case _ _:
      False{}

# how far past its offset a view reaches over the loop
def reach(st: List<&2, U32>, ns: List<&2, U32>) -> U32:
  match st ns:
    case s <> st2 n <> ns2:
      U32.add(U32.mul(s, U32.sub(n, 1)), reach(st2, ns2))
    case _ _:
      0

def rg.of(+lane: Bool, +off: U32, +ns: List<&2, U32>, +st: List<&2, U32>) -> Rg:
  Rg{lane, off, Bool.pick(U32, lane, size(ns), U32.inc(reach(st, ns)))}

def rg(+ns: List<&2, U32>, v: B.View) -> Rg:
  match v:
    case B.View{+off, +st, ix}:
      rg.of(st.eq(st, lane.st(ns)), off, ns, st)

def rgs(+ns: List<&2, U32>, vs: List<&2, B.View>) -> List<&2, Rg>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      rg(ns, v) <> rgs(ns, t)

# a view read straight, not through an index stored in the store
def direct.ix(ix: B.Ix) -> Bool:
  match ix:
    case B.IxNo{}:
      True{}
    case B.IxAt{off, st, mul}:
      False{}

def direct(v: B.View) -> Bool:
  match v:
    case B.View{off, st, ix}:
      direct.ix(ix)

def all.direct(vs: List<&2, B.View>) -> Bool:
  match vs:
    case Nil{}:
      True{}
    case v <> t:
      Bool.and(direct(v), all.direct(t))

# the cells of a store of depth d (Array.new: 2^d cells; compiled, d <= 31)
def store.len(+d: Nat) -> U32:
  Bool.pick(U32, Nat.is_lt(d, 32n), U32.shln(1, d), 4294967295)

# inside a store of len cells (Array.get wraps an index past the end)
def in.range(+len: U32, rs: List<&2, Rg>) -> Bool:
  match rs:
    case Nil{}:
      True{}
    case +r <> t:
      Bool.and(Bool.and(U32.is_le(Rg.o(r), len), U32.is_le(Rg.w(r), U32.sub(len, Rg.o(r)))),
        in.range(len, t))

# two regions share no cell (both in range, so no sum overflows)
def dj(+a: Rg, +b: Rg) -> Bool:
  Bool.or(U32.is_le(U32.add(Rg.o(a), Rg.w(a)), Rg.o(b)), U32.is_le(U32.add(Rg.o(b), Rg.w(b)), Rg.o(a)))

# a written lane w beside a region x: x is the same lane, or apart from it
def compat(+w: Rg, +x: Rg) -> Bool:
  Bool.or(Bool.and(Rg.lane(x), U32.is_eq(Rg.o(w), Rg.o(x))), dj(w, x))

def compat.all(+w: Rg, xs: List<&2, Rg>) -> Bool:
  match xs:
    case Nil{}:
      True{}
    case +x <> t:
      Bool.and(compat(w, x), compat.all(w, t))

# Maps ---------------------------------------------------------------------

# an op as a pointwise map: ok, its loop sizes, the lane it writes, the
# regions it reads
type Mp is Data:
  Mp{ok: Bool, ns: List<&2, U32>, w: Rg, rs: List<&2, Rg>}

def Mp.ok(+a: Mp) -> Bool:
  match a:
    case Mp{ok, ns, w, rs}:
      ok

def Mp.ns(+a: Mp) -> List<&2, U32>:
  match a:
    case Mp{ok, ns, w, rs}:
      ns

def Mp.w(+a: Mp) -> Rg:
  match a:
    case Mp{ok, ns, w, rs}:
      w

def Mp.rs(+a: Mp) -> List<&2, Rg>:
  match a:
    case Mp{ok, ns, w, rs}:
      rs

def Mp.no() -> Mp:
  Mp{False{}, Nil{}, Rg{False{}, 0, 0}, Nil{}}

# no reduction, at least one point, written straight into a lane, read
# straight, everything inside the store
def mp.ok(+len: U32, +ns: List<&2, U32>, +red: U32, +out: B.View, +ins: List<&2, B.View>) -> Bool:
  Bool.and(Bool.and(Bool.and(U32.is_eq(red, 0), U32.is_ne(size(ns), 0)), Bool.and(direct(out), Rg.lane(rg(ns, out)))),
    Bool.and(all.direct(ins), in.range(len, rg(ns, out) <> rgs(ns, ins))))

def mp.es(+len: U32, es: B.Es) -> Mp:
  match es:
    case B.Es{+ns, +red, op, acc, +out, +ins, ex}:
      Mp{mp.ok(len, ns, red, out, ins), ns, rg(ns, out), rgs(ns, ins)}

def mp(+len: U32, op: P.Op) -> Mp:
  match op:
    case P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc}:
      Mp.no()
    case P.Ein{es, spec, g}:
      mp.es(len, es)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      Mp.no()

# a map's write beside its own reads (each op reads the store as it was
# before it, so a point-by-point run must not let it see its own writes)
def self(+a: Mp) -> Bool:
  compat.all(Mp.w(a), Mp.rs(a))

# two maps of one group, either order: the same loop, and each one's write
# beside the other's reads and write
def pair(+a: Mp, +b: Mp) -> Bool:
  Bool.and(Bool.and(st.eq(Mp.ns(a), Mp.ns(b)), compat.all(Mp.w(a), Mp.w(b) <> Mp.rs(b))),
    compat.all(Mp.w(b), Mp.w(a) <> Mp.rs(a)))

def group(+len: U32, +a: Mp, ops: List<&2, P.Op>) -> Bool:
  match ops:
    case Nil{}:
      True{}
    case +op <> t:
      Bool.and(Bool.and(Mp.ok(mp(len, op)), pair(a, mp(len, op))), group(len, a, t))

def fuse.mp(+len: U32, +a: Mp, k: L) -> Bool:
  match k:
    case LOne{+y}:
      Bool.and(Bool.and(Mp.ok(mp(len, y)), self(mp(len, y))), pair(a, mp(len, y)))
    case LMap{ops}:
      group(len, a, ops)

# may op x run in one launch with the launch k after it
def fuse(+len: U32, +x: P.Op, +k: L) -> Bool:
  Bool.and(Bool.and(Mp.ok(mp(len, x)), self(mp(len, x))), fuse.mp(len, mp(len, x), k))

# The compiler -------------------------------------------------------------

def push.at(b: Bool, +x: P.Op, +k: L, t: List<&2, L>) -> List<&2, L>:
  match b:
    case True{}:
      LMap{x <> L.ops(k)} <> t
    case False{}:
      LOne{x} <> k <> t

# op x in front of the kernel program ks
def push(+len: U32, +x: P.Op, ks: List<&2, L>) -> List<&2, L>:
  match ks:
    case Nil{}:
      [LOne{x}]
    case +k <> t:
      push.at(fuse(len, x, k), x, k, t)

# C: a program as a kernel program, for a store of len cells
def C(+len: U32, p: List<&2, P.Op>) -> List<&2, L>:
  match p:
    case Nil{}:
      Nil{}
    case op <> t:
      push(len, op, C(len, t))

# ⊗: two kernel programs, one after the other, fused where they meet
def join(+len: U32, k: List<&2, L>, l: List<&2, L>) -> List<&2, L>:
  C(len, List.append(&2, P.Op, low(k), low(l)))

# Laws ---------------------------------------------------------------------

law app.assoc:
  for +a: List<&2, P.Op>
  for +b: List<&2, P.Op>
  for +c: List<&2, P.Op>
  {List.append(&2, P.Op, List.append(&2, P.Op, a, b), c) == List.append(&2, P.Op, a, List.append(&2, P.Op, b, c)) : List<&2, P.Op>}

def app.assoc(a, b, c):
  match a:
    case Nil{}:
      {==}
    case +x <> +t:
      %app.assoc(t, b, c) : {x <> List.append(&2, P.Op, List.append(&2, P.Op, t, b), c) == x <> _ : List<&2, P.Op>}
      {==}

# the denotation is a monoid homomorphism: p ++ q means q after p
law run.app:
  for +p: List<&2, P.Op>
  for +q: List<&2, P.Op>
  for s: Array<F32>
  {P.run(List.append(&2, P.Op, p, q), s) == P.run(q, P.run(p, s)) : Array<F32>}

def run.app(p, q, s):
  match p:
    case Nil{}:
      {==}
    case +op <> +t:
      run.app(t, q, P.Op.run(op, s))

# G is a monoid homomorphism
law low.app:
  for +k: List<&2, L>
  for +l: List<&2, L>
  {low(List.append(&2, L, k, l)) == List.append(&2, P.Op, low(k), low(l)) : List<&2, P.Op>}

def low.app(k, l):
  match k:
    case Nil{}:
      {==}
    case +h <> +t:
      %Equal.sym(List<&2, P.Op>, List.append(&2, P.Op, List.append(&2, P.Op, L.ops(h), low(t)), low(l)), List.append(&2, P.Op, L.ops(h), List.append(&2, P.Op, low(t), low(l))), app.assoc(L.ops(h), low(t), low(l))) : {List.append(&2, P.Op, L.ops(h), low(List.append(&2, L, t, l))) == _ : List<&2, P.Op>}
      %low.app(t, l) : {List.append(&2, P.Op, L.ops(h), low(List.append(&2, L, t, l))) == List.append(&2, P.Op, L.ops(h), _) : List<&2, P.Op>}
      {==}

law push.at.low:
  for b: Bool
  for +x: P.Op
  for +k: L
  for +t: List<&2, L>
  {low(push.at(b, x, k, t)) == x <> low(k <> t) : List<&2, P.Op>}

def push.at.low(b, x, k, t):
  match b:
    case True{}:
      {==}
    case False{}:
      {==}

# pushing an op puts it first, whether or not it fuses
law push.low:
  for +len: U32
  for +x: P.Op
  for +ks: List<&2, L>
  {low(push(len, x, ks)) == x <> low(ks) : List<&2, P.Op>}

def push.low(len, x, ks):
  match ks:
    case Nil{}:
      {==}
    case +k <> +t:
      push.at.low(fuse(len, x, k), x, k, t)

# G ∘ C is the identity: compiling keeps every op, in order
law low.C:
  for +len: U32
  for +p: List<&2, P.Op>
  {low(C(len, p)) == p : List<&2, P.Op>}

def low.C(len, p):
  match p:
    case Nil{}:
      {==}
    case +op <> +t:
      %low.C(len, t) : {low(C(len, op <> t)) == op <> _ : List<&2, P.Op>}
      push.low(len, op, C(len, t))

# C is a homomorphism into kernel programs under ⊗
law C.hom:
  for +len: U32
  for +p: List<&2, P.Op>
  for +q: List<&2, P.Op>
  {C(len, List.append(&2, P.Op, p, q)) == join(len, C(len, p), C(len, q)) : List<&2, L>}

def C.hom(len, p, q):
  %low.C(len, q) : {C(len, List.append(&2, P.Op, p, _)) == join(len, C(len, p), C(len, q)) : List<&2, L>}
  %low.C(len, p) : {C(len, List.append(&2, P.Op, _, low(C(len, q)))) == join(len, C(len, p), C(len, q)) : List<&2, L>}
  {==}

# ⊗ keeps both programs' ops, in order
law join.low:
  for +len: U32
  for +k: List<&2, L>
  for +l: List<&2, L>
  {low(join(len, k, l)) == List.append(&2, P.Op, low(k), low(l)) : List<&2, P.Op>}

def join.low(len, k, l):
  low.C(len, List.append(&2, P.Op, low(k), low(l)))

# so a compiled program means what the program does
law run.C:
  for +len: U32
  for +p: List<&2, P.Op>
  for s: Array<F32>
  {run(C(len, p), s) == P.run(p, s) : Array<F32>}

def run.C(len, p, s):
  %low.C(len, p) : {P.run(low(C(len, p)), s) == P.run(_, s) : Array<F32>}
  {==}

# Executing ----------------------------------------------------------------

# one map at the point pt: Bulk.bend's einsum.ref at that one point (the
# reduction over its reduced points, none for a map, then the write)
def at.put(+acc: U32, +r: F32, +a: U32, so: Array<F32> & F32) -> Array<F32>:
  (s, old) = so
  Array.set(F32, s, a, Bool.pick(F32, U32.is_eq(acc, 0), r, F32.add(old, r)))

def at.idx(+acc: U32, +r: F32, sa: Array<F32> & U32) -> Array<F32>:
  (s, +a) = sa
  at.put(acc, r, a, Array.get(F32, s, a))

def at.out(+acc: U32, +out: B.View, +pt: List<&2, U32>, sr: Array<F32> & F32) -> Array<F32>:
  (s, +r) = sr
  at.idx(acc, r, B.View.at(out, pt, s))

def at.es(es: B.Es, +pt: List<&2, U32>, s: Array<F32>) -> Array<F32>:
  match es:
    case B.Es{ns, red, +op, acc, out, ins, ex}:
      at.out(acc, out, pt, B.Es.red(B.Es.pts(ns, red), pt, op, ins, ex, (s, B.Es.init(op))))

def at(op: P.Op, +pt: List<&2, U32>, s: Array<F32>) -> Array<F32>:
  match op:
    case P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc}:
      s
    case P.Ein{es, spec, g}:
      at.es(es, pt, s)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      s

def at.ops(ops: List<&2, P.Op>, +pt: List<&2, U32>, s: Array<F32>) -> Array<F32>:
  match ops:
    case Nil{}:
      s
    case op <> t:
      at.ops(t, pt, at(op, pt, s))

def at.pts(pts: List<&2, List<&2, U32>>, +ops: List<&2, P.Op>, s: Array<F32>) -> Array<F32>:
  match pts:
    case Nil{}:
      s
    case +pt <> t:
      at.pts(t, ops, at.ops(ops, pt, s))

def ops.ns(ops: List<&2, P.Op>) -> List<&2, U32>:
  match ops:
    case Nil{}:
      Nil{}
    case op <> t:
      Mp.ns(mp(4294967295, op))

# a launch, the way a kernel runs it: one op by its definition, a group
# point by point, in the loop's order
def L.exec(l: L, s: Array<F32>) -> Array<F32>:
  match l:
    case LOne{op}:
      P.Op.run(op, s)
    case LMap{+ops}:
      at.pts(B.Es.pts(ops.ns(ops), 63), ops, s)

def exec(ks: List<&2, L>, s: Array<F32>) -> Array<F32>:
  match ks:
    case Nil{}:
      s
    case k <> t:
      exec(t, L.exec(k, s))

# Counting -----------------------------------------------------------------

def launches(ks: List<&2, L>) -> Nat:
  List.length(&2, L, ks)

def groups.one(k: L) -> Nat:
  match k:
    case LOne{op}:
      0n
    case LMap{ops}:
      1n

def groups(ks: List<&2, L>) -> Nat:
  match ks:
    case Nil{}:
      0n
    case k <> t:
      Nat.add(groups.one(k), groups(t))

def fused.one(k: L) -> Nat:
  match k:
    case LOne{op}:
      0n
    case LMap{ops}:
      List.length(&2, P.Op, ops)

def fused(ks: List<&2, L>) -> Nat:
  match ks:
    case Nil{}:
      0n
    case k <> t:
      Nat.add(fused.one(k), fused(t))
