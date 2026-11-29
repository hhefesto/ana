import Base
import ../Bulk.bend as B
import ./Op.bend as P
import ./Kern.bend as K

# Deferred zeros: a program rewrite (bendbis's DESIGN.md, "ana's training
# twice as fast", K4; the user, 2026-11-28: "/goal ana's training with
# bendbis should be twice as fast as training with vanilla bend. Use the
# functor adjunction approach for insight and denotational design").
#
# The backward zeroes a whole region of tangents (a layer's workspace, 228M
# floats for a GLA layer of run 9, 529M for a softmax one) and then its
# transposes add into it. On run 9's 5090 those fills take 44 ms a step,
# and every transpose that adds into a zero also reads it. rw moves each
# zero as late as it can go and drops it where an op overwrites the cells
# instead, by four laws of the meaning (Op.bend's P.run), each a fact about
# one op and one region R of cells:
#
#   commute  zero R ; op  =  op ; zero R      op neither reads nor writes R
#   split    zero (R ∪ R')  =  zero R ; zero R'
#   absorb   zero R ; op+  =  op=             op+ adds into exactly the cells
#                                              of R (acc 1, or β 1) and reads
#                                              nothing else of R; op= is op+
#                                              overwriting (acc 0, β 0)
#   kill     zero R ; op=  =  op=             op= overwrites every cell of R
#                                              and reads none of them
#
# So rw keeps a set of pending zeros (disjoint intervals of cells) and, op by
# op: a zero joins the set; the pending cells an op reads become real zeros
# just before it; an op that adds into a dense interval wholly pending is
# flipped to overwrite (absorb) and its cells leave the set; an op that
# overwrites a dense interval takes its cells out of the set (kill); any
# other write makes the pending cells under it real first. Whatever is still
# pending at the end becomes real zeros there, so the rewritten program
# leaves every cell of the store as the original does.
#
# "As": absorb trades 0 + x for x, the same float except for x = -0.0 (0 +
# -0 is +0). tests/zero.bend compares every cell of the store after a
# small model's backward, both ways, bit for bit.
#
# What it buys (kern-perf fp100m 4 16; run/v9/speed/s8, one rented 5090,
# 2026-11-28): a micro-batch's backward zeroes 4.00G floats instead of
# 4.56G (Step.bend's bwd.tz) and 1.50G deferred, and its accumulating ops
# read back 3.32G instead of 5.82G; the profiled step's zero fills take
# 15.6 ms instead of 44; run 9's step 878 ms vanilla, 826 ms with this
# (1.06x), the losses the same to 1e-6 (GPU rounding).
#
# The regions are boxes: a view's cells from its offset to the farthest it
# reaches (all of the store when it reads through an index), a product's
# matrices likewise; an output is dense when its cells are one interval
# (then exactly those cells are written): in row-major order, or since
# 2026-11-29 in any (ein.out's dense.any, mm.out's matrices side by side).

# Intervals -----------------------------------------------------------------

# the cells o, o + 1, ..., o + w - 1
type Iv is Data:
  Iv{o: U32, w: U32}

def Iv.o(+v: Iv) -> U32:
  match v:
    case Iv{o, w}:
      o

def Iv.w(+v: Iv) -> U32:
  match v:
    case Iv{o, w}:
      w

def Iv.end(+v: Iv) -> U32:
  U32.add(Iv.o(v), Iv.w(v))

# every cell (a view through an index may read any)
def every() -> Iv:
  Iv{0, 4294967295}

# the cells from a up to b, if any
def piece(+a: U32, +b: U32) -> List<&2, Iv>:
  Bool.pick(List<&2, Iv>, U32.is_lt(a, b), [Iv{a, U32.sub(b, a)}], Nil{})

# p's cells outside x: the part before x and the part after it
def minus(+p: Iv, +x: Iv) -> List<&2, Iv>:
  List.append(&2, Iv, piece(Iv.o(p), U32.min(Iv.end(p), Iv.o(x))),
    piece(U32.max(Iv.o(p), Iv.end(x)), Iv.end(p)))

def cut(ps: List<&2, Iv>, +x: Iv) -> List<&2, Iv>:
  match ps:
    case Nil{}:
      Nil{}
    case +p <> t:
      List.append(&2, Iv, minus(p, x), cut(t, x))

def meet(ps: List<&2, Iv>, +x: Iv) -> List<&2, Iv>:
  match ps:
    case Nil{}:
      Nil{}
    case +p <> t:
      List.append(&2, Iv, piece(U32.max(Iv.o(p), Iv.o(x)), U32.min(Iv.end(p), Iv.end(x))), meet(t, x))

def width(ps: List<&2, Iv>) -> U32:
  match ps:
    case Nil{}:
      0
    case +p <> t:
      U32.add(Iv.w(p), width(t))

# x lies wholly in the pending set (its intervals are disjoint, so their
# parts inside x add up to x's width exactly when they cover it)
def covered(+ps: List<&2, Iv>, +x: Iv) -> Bool:
  Bool.and(U32.is_lt(0, Iv.w(x)), U32.is_eq(width(meet(ps, x)), Iv.w(x)))

def zeros(ps: List<&2, Iv>) -> List<&2, P.Op>:
  match ps:
    case Nil{}:
      Nil{}
    case +p <> t:
      P.zero(Iv.w(p), Iv.o(p)) <> zeros(t)

# Regions --------------------------------------------------------------------

def box(+ns: List<&2, U32>, v: B.View) -> Iv:
  match v:
    case B.View{off, st, ix}:
      Bool.pick(Iv, K.direct.ix(ix), Iv{off, U32.inc(K.reach(st, ns))}, every())

def boxes(+ns: List<&2, U32>, vs: List<&2, B.View>) -> List<&2, Iv>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      box(ns, v) <> boxes(ns, t)

# an output view's cells over the indices from here on: dense when every
# index that is not reduced and has more than one point strides by the
# product of the later such sizes; the product is the cells' count
def dense.fin(ok: Bool, +w: U32, skip: Bool, +n: U32, +s: U32) -> Bool & U32:
  match skip:
    case True{}:
      (ok, w)
    case False{}:
      (Bool.and(ok, U32.is_eq(s, w)), U32.mul(w, n))

def dense.step(r: Bool & U32, skip: Bool, +n: U32, +s: U32) -> Bool & U32:
  (ok, w) = r
  dense.fin(ok, w, skip, n, s)

def skip(+red: U32, +n: U32) -> Bool:
  Bool.or(U32.is_eq(U32.and(red, 1), 1), U32.is_eq(n, 1))

def dense(ns: List<&2, U32>, st: List<&2, U32>, +red: U32) -> Bool & U32:
  match ns st:
    case Nil{} _:
      (True{}, 1)
    case +n <> nt Nil{}:
      dense.step(dense(nt, Nil{}, U32.shr(red)), skip(red, n), n, 0)
    case +n <> nt s <> stt:
      dense.step(dense(nt, stt, U32.shr(red)), skip(red, n), n, s)

def ein.out.fin(r: Bool & U32, d: Bool, +off: U32) -> Bool & Iv:
  (ok, w) = r
  (Bool.and(ok, d), Iv{off, w})

# Dense in any order (2026-11-29): the cells are one interval too when the
# kept indices (not reduced, more than one point), taken by stride, each
# stride by the product of the sizes before them (a mixed radix: a
# head-major view, or a product's heads side by side, writes every cell of
# its interval once, in another order than its loop's). An axis: a kept
# index's size and stride.
type Ax is Data:
  Ax{n: U32, s: U32}

def kept.if(sk: Bool, +n: U32, +s: U32, rest: List<&2, Ax>) -> List<&2, Ax>:
  match sk:
    case True{}:
      rest
    case False{}:
      Ax{n, s} <> rest

def kept(ns: List<&2, U32>, st: List<&2, U32>, +red: U32) -> List<&2, Ax>:
  match ns st:
    case Nil{} _:
      Nil{}
    case +n <> nt Nil{}:
      kept.if(skip(red, n), n, 0, kept(nt, Nil{}, U32.shr(red)))
    case +n <> nt s <> stt:
      kept.if(skip(red, n), n, s, kept(nt, stt, U32.shr(red)))

# the axis striding by w taken out of the list: (found, its size, the
# others); r is the take of the list's tail
type Tk is Data:
  Tk{ok: Bool, n: U32, rest: List<&2, Ax>}

def Tk.cons(x: Ax, r: Tk) -> Tk:
  match r:
    case Tk{ok, n, rest}:
      Tk{ok, n, x <> rest}

def take.if(hit: Bool, +n: U32, +s: U32, t: List<&2, Ax>, r: Tk) -> Tk:
  match hit:
    case True{}:
      Tk{True{}, n, t}
    case False{}:
      Tk.cons(Ax{n, s}, r)

def take.ax(x: Ax, t: List<&2, Ax>, r: Tk, +w: U32) -> Tk:
  match x:
    case Ax{+n, +s}:
      take.if(U32.is_eq(s, w), n, s, t, r)

def take(xs: List<&2, Ax>, +w: U32) -> Tk:
  match xs:
    case Nil{}:
      Tk{False{}, 1, Nil{}}
    case x <> +t:
      take.ax(x, t, take(t, w), w)

def nil(xs: List<&2, Ax>) -> Bool:
  match xs:
    case Nil{}:
      True{}
    case _ <> _:
      False{}

# (dense, the cells' count)
type Dn is Data:
  Dn{ok: Bool, w: U32}

# r the last take (its axis found, its size, the axes left), w the cells of
# the axes taken before it; fuel: one an index
def span(fuel: Nat, r: Tk, +w: U32) -> Dn:
  match fuel r:
    case 0n Tk{ok, +n, rest}:
      Dn{Bool.and(ok, nil(rest)), U32.mul(w, n)}
    case 1n+p Tk{+ok, +n, +rest}:
      +w2 = U32.mul(w, n)
      Bool.pick(Dn, Bool.or(Bool.not(ok), nil(rest)), Dn{Bool.and(ok, nil(rest)), w2}, span(p, take(rest, w2), w2))

def Dn.pair(r: Dn) -> Bool & U32:
  match r:
    case Dn{ok, w}:
      (ok, w)

def dense.any(ns: List<&2, U32>, st: List<&2, U32>, +red: U32) -> Bool & U32:
  Dn.pair(span(6n, Tk{True{}, 1, kept(ns, st, red)}, 1))

# an einsum's output: (dense, its cells)
def ein.out(+ns: List<&2, U32>, +red: U32, v: B.View) -> Bool & Iv:
  match v:
    case B.View{off, st, ix}:
      ein.out.fin(dense.any(ns, st, red), K.direct.ix(ix), off)

# op(X)'s cells (r × c, stored transposed when t is not 0), first to last
def mat.ext(+t: U32, +r: U32, +c: U32, +ld: U32) -> U32:
  Bool.pick(U32, U32.is_eq(t, 0), U32.add(U32.mul(U32.sub(r, 1), ld), c),
    U32.add(U32.mul(U32.sub(c, 1), ld), r))

def mat.box(+t: U32, +r: U32, +c: U32, +nb: U32, +o: U32, +ld: U32, +s: U32) -> Iv:
  Iv{o, U32.add(U32.mul(U32.sub(nb, 1), s), mat.ext(t, r, c, ld))}

# nb matrices of w cells each, s apart
def mats(n: Nat, +o: U32, +w: U32, +s: U32) -> List<&2, Iv>:
  match n:
    case 0n:
      Nil{}
    case 1n+p:
      Iv{o, w} <> mats(p, U32.add(o, s), w, s)

def mm.out.rows(+m: U32, +n: U32, +nb: U32, +co: U32, +ldc: U32, +sc: U32) -> Bool & List<&2, Iv>:
  +w = U32.mul(m, n)
  +flat = Bool.or(U32.is_eq(nb, 1), U32.is_eq(sc, w))
  (Bool.and(Bool.or(U32.is_eq(m, 1), U32.is_eq(ldc, n)), Bool.or(flat, Bool.and(U32.is_le(nb, 64), U32.is_le(w, sc)))),
   Bool.pick(List<&2, Iv>, flat, [Iv{co, U32.mul(w, nb)}], mats(U32.to_nat(U32.min(nb, 64)), co, w, sc)))

def mm.out.if(side: Bool, +m: U32, +n: U32, +nb: U32, +co: U32, +ldc: U32, +sc: U32) -> Bool & List<&2, Iv>:
  match side:
    case True{}:
      (True{}, [Iv{co, U32.mul(m, ldc)}])
    case False{}:
      mm.out.rows(m, n, nb, co, ldc, sc)

# a product's C: exact when its rows lie end to end, as one interval when
# its matrices do too, else (up to 64 of them, apart) an interval each; or
# (2026-11-29) when its matrices lie side by side, n columns each, nb of
# them filling rows of ldc = nb·n (a window's heads): m rows, one interval
def mm.out(+m: U32, +n: U32, +nb: U32, +co: U32, +ldc: U32, +sc: U32) -> Bool & List<&2, Iv>:
  mm.out.if(Bool.and(U32.is_lt(1, nb), Bool.and(U32.is_eq(sc, n), U32.is_eq(U32.mul(nb, n), ldc))), m, n, nb, co, ldc, sc)

# The rewrite ----------------------------------------------------------------
#
# Each step takes one op and the pending set and gives the ops to run in its
# place (zeros made real, then the op, flipped or not) and the new pending
# set; rw strings the steps along the program.

def covered.all(+ps: List<&2, Iv>, os: List<&2, Iv>) -> Bool:
  match os:
    case Nil{}:
      True{}
    case +o <> t:
      Bool.and(covered(ps, o), covered.all(ps, t))

def cut.all(os: List<&2, Iv>, ps: List<&2, Iv>) -> List<&2, Iv>:
  match os:
    case Nil{}:
      ps
    case o <> t:
      cut.all(t, cut(ps, o))

# ops to run, and the pending set after them
type Out is Data:
  Out{ops: List<&2, P.Op>, ps: List<&2, Iv>}

def Out.pre(zs: List<&2, P.Op>, r: Out) -> Out:
  match r:
    case Out{ops, ps}:
      Out{List.append(&2, P.Op, zs, ops), ps}

def Out.cat(a: Out, b: Out) -> Out:
  match a b:
    case Out{za, pa} Out{zb, pb}:
      Out{List.append(&2, P.Op, za, zb), List.append(&2, Iv, pa, pb)}

# a pending interval p beside a region b that must see its zeros: apart, p
# stays pending; else p's cells in b are made real, and so is the rest of p
# when it is small (at most 2^20 cells: a zero there costs less than a launch
# more, and a region seen piece by piece, a product's columns one head at a
# time, would otherwise leave a launch a piece)
def need.rest(small: Bool, +p: Iv, +b: Iv) -> Out:
  match small:
    case True{}:
      Out{zeros([p]), Nil{}}
    case False{}:
      Out{zeros(meet([p], b)), minus(p, b)}

def need.one(ov: Bool, +p: Iv, +b: Iv) -> Out:
  match ov:
    case False{}:
      Out{Nil{}, [p]}
    case True{}:
      need.rest(U32.is_le(width(minus(p, b)), 1048576), p, b)

def need.box(ps: List<&2, Iv>, +b: Iv) -> Out:
  match ps:
    case Nil{}:
      Out{Nil{}, Nil{}}
    case +p <> t:
      Out.cat(need.one(U32.is_lt(0, width(meet([p], b))), p, b), need.box(t, b))

def need.go(bs: List<&2, Iv>, r: Out) -> Out:
  match bs r:
    case Nil{} _:
      r
    case b <> t Out{zs, ps}:
      need.go(t, Out.pre(zs, need.box(ps, b)))

# the pending zeros inside the regions, made real (to run before an op that
# reads or writes there), and what stays pending
def need(bs: List<&2, Iv>, ps: List<&2, Iv>) -> Out:
  need.go(bs, Out{Nil{}, ps})

def then(r: Out, op: P.Op) -> Out:
  match r:
    case Out{ops, ps}:
      Out{List.append(&2, P.Op, ops, [op]), ps}

# the op's output, once its reads are real. ok: its cells are exactly the
# intervals os (ob its box either way); acc: it adds into them; fl: the op
# overwriting them instead. absorb (acc, every cell pending): fl, its cells
# no longer pending; kill (ok, no acc): op, likewise; else the pending cells
# it writes made real first (os when exact, else its box), then op
def write.out(flip: Bool, kill: Bool, +ok: Bool, +os: List<&2, Iv>, +ob: Iv, op: P.Op, fl: P.Op, +ps: List<&2, Iv>) -> Out:
  match flip kill:
    case True{} _:
      Out{[fl], cut.all(os, ps)}
    case False{} True{}:
      Out{[op], cut.all(os, ps)}
    case False{} False{}:
      then(need(Bool.pick(List<&2, Iv>, ok, os, [ob]), ps), op)

def write.go(r: Out, +ok: Bool, +os: List<&2, Iv>, +ob: Iv, +acc: Bool, op: P.Op, fl: P.Op) -> Out:
  match r:
    case Out{zs, +ps}:
      Out.pre(zs, write.out(Bool.and(ok, Bool.and(acc, covered.all(ps, os))), Bool.and(ok, Bool.pick(Bool, acc, False{}, True{})),
        ok, os, ob, op, fl, ps))

# an op that reads the boxes ins, then writes
def write(+ok: Bool, +os: List<&2, Iv>, +ob: Iv, +acc: Bool, ins: List<&2, Iv>, op: P.Op, fl: P.Op, +ps: List<&2, Iv>) -> Out:
  write.go(need(ins, ps), ok, os, ob, acc, op, fl)

def ex.zero(e: B.Ex) -> Bool:
  match e:
    case B.EIn{k}:
      False{}
    case B.EIx{i}:
      False{}
    case B.EK{c}:
      U32.is_eq(F32.bits(c), 0)
    case B.E1{op, a}:
      False{}
    case B.E2{op, a, b}:
      False{}
    case B.ESel{c, a, b}:
      False{}

def ein.zero(z: Bool, +ok: Bool, +o: Iv, +ob: Iv, +acc: Bool, ins: List<&2, Iv>, op: P.Op, fl: P.Op, +ps: List<&2, Iv>) -> Out:
  match z:
    case True{}:
      Out{Nil{}, o <> cut(ps, o)}
    case False{}:
      write(ok, [o], ob, acc, ins, op, fl, ps)

def ein.go2(+ok: Bool, +o: Iv, z: Bool, +ob: Iv, +acc: Bool, ins: List<&2, Iv>, op: P.Op, fl: P.Op, +ps: List<&2, Iv>) -> Out:
  ein.zero(Bool.and(ok, z), ok, o, ob, acc, ins, op, fl, ps)

def ein.go(r: Bool & Iv, z: Bool, +ob: Iv, +acc: Bool, ins: List<&2, Iv>, op: P.Op, fl: P.Op, +ps: List<&2, Iv>) -> Out:
  (ok, o) = r
  ein.go2(ok, o, z, ob, acc, ins, op, fl, ps)

# an einsum: a zero (no inputs, the constant +0, overwriting a dense
# interval) joins the pending set; any other is a write
def ein.step(es: B.Es, spec: String, +g: Bool, ps: List<&2, Iv>) -> Out:
  match es:
    case B.Es{+ns, +red, +op, +acc, +out, +ins, +ex}:
      ein.go(ein.out(ns, red, out),
        Bool.and(Nat.is_eq(List.length(&2, B.View, ins), 0n), Bool.and(U32.is_eq(acc, 0), ex.zero(ex))),
        box(ns, out), U32.is_ne(acc, 0), boxes(ns, ins),
        P.Ein{B.Es{ns, red, op, acc, out, ins, ex}, spec, g},
        P.ein(B.Es{ns, red, op, 0, out, ins, ex}, g), ps)

# a product: β 1 adds into C (absorb may flip it to β 0); any other β but 0
# reads C too (never flipped); β 0 overwrites C
def mm.go(r: Bool & List<&2, Iv>, +ob: Iv, +be: F32, ins: List<&2, Iv>, op: P.Op, fl: P.Op, +ps: List<&2, Iv>) -> Out:
  (ok, os) = r
  write(Bool.and(ok, Bool.or(F32.is_eq(be, 0.0), F32.is_eq(be, 1.0))), os, ob, F32.is_ne(be, 0.0), ins, op, fl, ps)

# a Seq reads its output (the state it carries), so it is never flipped
def seq.step(es: B.Es, +k: U32, +rev: U32, +c: U32, spec: String, sl: List<&2, P.Op>, g: Bool, ps: List<&2, Iv>) -> Out:
  match es:
    case B.Es{+ns, red, op, acc, +out, +ins, ex}:
      then(need(box(ns, out) <> boxes(ns, ins), ps), P.Seq{B.Es{ns, red, op, acc, out, ins, ex}, k, rev, c, spec, sl, g})

def step(op: P.Op, ps: List<&2, Iv>) -> Out:
  match op:
    case P.Mm{+ta, +tb, +m, +n, +k, +nb, +al, +ao, +lda, +sa, +bo, +ldb, +sb, +be, +co, +ldc, +sc}:
      mm.go(mm.out(m, n, nb, co, ldc, sc), mat.box(0, m, n, nb, co, ldc, sc), be,
        [mat.box(ta, m, k, nb, ao, lda, sa), mat.box(tb, k, n, nb, bo, ldb, sb)],
        P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc},
        P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, 0.0, co, ldc, sc}, ps)
    case P.Ein{es, spec, g}:
      ein.step(es, spec, g, ps)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      seq.step(es, k, rev, c, spec, sl, g, ps)

# the last step's ops, then the rest of the program with the zeros it left
# pending: each op's step in turn; at the end whatever is still pending,
# made real
def rw(ops: List<&2, P.Op>, r: Out) -> List<&2, P.Op>:
  match ops r:
    case Nil{} Out{os, ps}:
      List.append(&2, P.Op, os, zeros(ps))
    case op <> t Out{os, ps}:
      List.append(&2, P.Op, os, rw(t, step(op, ps)))

# the rewrite: the same meaning, with fewer and smaller zeros
def defer(ops: List<&2, P.Op>) -> List<&2, P.Op>:
  rw(ops, Out{Nil{}, Nil{}})

# Counts ----------------------------------------------------------------------

def es.zero.cells(es: B.Es) -> Nat:
  match es:
    case B.Es{+ns, red, op, +acc, out, +ins, +ex}:
      Bool.pick(Nat, Bool.and(Nat.is_eq(List.length(&2, B.View, ins), 0n), Bool.and(U32.is_eq(acc, 0), ex.zero(ex))),
        U32.to_nat(K.size(ns)), 0n)

def op.zero.cells(op: P.Op) -> Nat:
  match op:
    case P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc}:
      0n
    case P.Ein{es, spec, g}:
      es.zero.cells(es)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      0n

# the cells a program's zeros write (to count what the rewrite saves)
def zero.cells(ops: List<&2, P.Op>) -> Nat:
  match ops:
    case Nil{}:
      0n
    case op <> t:
      Nat.add(op.zero.cells(op), zero.cells(t))

# the outputs of an einsum: the product of its sizes that are not reduced
def nout(ns: List<&2, U32>, +red: U32) -> U32:
  match ns:
    case Nil{}:
      1
    case +n <> t:
      U32.mul(Bool.pick(U32, U32.is_eq(U32.and(red, 1), 0), n, 1), nout(t, U32.shr(red)))

def es.acc.cells(es: B.Es) -> Nat:
  match es:
    case B.Es{+ns, +red, op, +acc, out, ins, ex}:
      Bool.pick(Nat, U32.is_eq(acc, 0), 0n, U32.to_nat(nout(ns, red)))

def op.acc.cells(op: P.Op) -> Nat:
  match op:
    case P.Mm{ta, tb, +m, +n, k, +nb, al, ao, lda, sa, bo, ldb, sb, +be, co, ldc, sc}:
      Bool.pick(Nat, F32.is_eq(be, 0.0), 0n, Nat.mul(U32.to_nat(U32.mul(m, n)), U32.to_nat(nb)))
    case P.Ein{es, spec, g}:
      es.acc.cells(es)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      0n

# the cells ops that add into their output read there (acc 1, or β not 0)
def acc.cells(ops: List<&2, P.Op>) -> Nat:
  match ops:
    case Nil{}:
      0n
    case op <> t:
      Nat.add(op.acc.cells(op), acc.cells(t))
