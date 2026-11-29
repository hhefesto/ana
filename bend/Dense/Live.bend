import Base
import ../Bulk.bend as B
import ./Op.bend as P
import ./Kern.bend as K
import ./Zero.bend as Z

# Live cells: rewrites of the backward by what its cells are for (bendbis's
# DESIGN.md, "ana's training twice as fast"; the user, 2026-11-28: "/goal
# ana's training with bendbis should be twice as fast as training with
# vanilla bend. Use the functor adjunction approach for insight and
# denotational design"; 2026-11-29: "The goal isn't satisfied yet: keep
# working").
#
# The meaning is Op.bend's P.run, a function from the store to the store.
# The backward's callers read only some of what it leaves: the live cells,
# all but D, the tangents of what is not a parameter (from g + tin up to the
# moments: the data's, the residual stream's, every workspace's, the
# head's, the scalars'), which a backward writes before it reads them (each
# layer and each head chunk zeroes its own). So a rewrite q of a backward p
# is sound when, for every store s, run(q, s) and run(p, s) agree on every
# cell outside D. tests/live.bend checks that bit for bit on a small model
# over two micro-batches (the second backward starting from the first's
# different D); mutants of const (the parameters taken for constants) and
# of inline (an accumulating A's old value dropped; C' reading the wrong
# input) fail it. The trainer built with it wrote the same checkpoint, byte
# for byte, as without it after four CPU steps (small4-v3, 2026-11-29).
#
# Until 2026-11-29 dead dropped almost nothing in the trainer: views
# through an index may read any cell, so the walk kept everything before
# the last one (the embedding's scatter). Now the walk bounds the data's
# index views by the vocabulary, and the forward's scratch (the workspace's
# and the head's values) is dead at the end too; with Step.bend's replays
# leaving out what they would only write again, dead drops the replays of
# each layer's down projection. const and inline do the rest: in fp100m's
# backward (4 windows a micro-batch) 1,431 ops became 1,397 on 11-29 (the
# softmax layers' t×t passes most of what went), and with that day's later
# changes 1,179.
#
# Three laws, each about cells nothing reads afterwards:
#
#   const   a transpose into the tangent of a constant drops. A constant is
#           a cell only ops without transposes write (grad False: the
#           softmax's row maximum, the head's, the weights' sum) or only the
#           host does (the tokens and their weights): its tangent is read by
#           nothing, since the only ops that read an output's tangent are
#           its writer's own transposes (and the update, which reads the
#           parameters' alone).
#   dead    op ; p  =  p   on the live cells, when no cell op writes is read
#           by p before p overwrites it, nor live at the end. A walk from
#           the end with the set of live cells: an op none of whose cells
#           is live drops; else the cells it overwrites leave the set and
#           the cells it reads join it.
#   inline  A ; m ; C  =  m ; C'   when A is a map (no reduction, a sum)
#           into the dense cells O; C is the first op after A that touches
#           O, an einsum over A's very loop that reads O only through views
#           equal to A's output and writes apart from O; nothing in m writes
#           what A reads; O is dead after C. C' is C with each such input
#           replaced by A's value at the same point, computed by the same
#           F32 steps A's put takes (0 + e, or old + (0 + e) when A adds:
#           Bulk.bend's Es.comb and Es.put.fin, bulk.c's comb and put), so
#           its bits are A's; O is never written. An input C' no longer
#           names is dropped (its value could change nothing).
#
# What reads and writes what is a box per view (Zero.bend's: from its offset
# to the farthest cell it reaches; every cell through an index), so the sets
# here can only be too large: an op may be kept that could drop, never the
# other way.

# Interval sets: disjoint lists of Z.Iv ----------------------------------------

# x and p share a cell (no width summed, so no sum can wrap)
def hit(ps: List<&2, Z.Iv>, +x: Z.Iv) -> Bool:
  match ps:
    case Nil{}:
      False{}
    case +p <> t:
      Bool.or(U32.is_lt(U32.max(Z.Iv.o(p), Z.Iv.o(x)), U32.min(Z.Iv.end(p), Z.Iv.end(x))), hit(t, x))

# some x of xs shares a cell with some p of ps
def meets.any(xs: List<&2, Z.Iv>, +ps: List<&2, Z.Iv>) -> Bool:
  match xs:
    case Nil{}:
      False{}
    case +x <> t:
      Bool.or(hit(ps, x), meets.any(t, ps))

def add.if(z: Bool, +x: Z.Iv, ps: List<&2, Z.Iv>) -> List<&2, Z.Iv>:
  match z:
    case True{}:
      x <> Z.cut(ps, x)
    case False{}:
      ps

# ps with x's cells added
def add(+x: Z.Iv, ps: List<&2, Z.Iv>) -> List<&2, Z.Iv>:
  add.if(U32.is_lt(0, Z.Iv.w(x)), x, ps)

def union(xs: List<&2, Z.Iv>, ps: List<&2, Z.Iv>) -> List<&2, Z.Iv>:
  match xs:
    case Nil{}:
      ps
    case +x <> t:
      union(t, add(x, ps))

def shift.one(+x: Z.Iv, +g: U32) -> Z.Iv:
  Z.Iv{U32.add(Z.Iv.o(x), g), Z.Iv.w(x)}

def shift(xs: List<&2, Z.Iv>, +g: U32) -> List<&2, Z.Iv>:
  match xs:
    case Nil{}:
      Nil{}
    case +x <> t:
      shift.one(x, g) <> shift(t, g)

# Effects ----------------------------------------------------------------------

# an op's cells: those it reads, those it writes, those it overwrites whole
# (every one of them, none read first through its own output)
type Fx is Data:
  Fx{rd: List<&2, Z.Iv>, wr: List<&2, Z.Iv>, kl: List<&2, Z.Iv>}

def Fx.rd(+f: Fx) -> List<&2, Z.Iv>:
  match f:
    case Fx{r, w, k}:
      r

def Fx.wr(+f: Fx) -> List<&2, Z.Iv>:
  match f:
    case Fx{r, w, k}:
      w

def Fx.kl(+f: Fx) -> List<&2, Z.Iv>:
  match f:
    case Fx{r, w, k}:
      k

# e names input j
def uses(e: B.Ex, +j: U32) -> Bool:
  match e:
    case B.EIn{k}:
      U32.is_eq(k, j)
    case B.EIx{i}:
      False{}
    case B.EK{c}:
      False{}
    case B.E1{op, a}:
      uses(a, j)
    case B.E2{op, a, b}:
      Bool.or(uses(a, j), uses(b, j))
    case B.ESel{c, a, b}:
      Bool.or(uses(c, j), Bool.or(uses(a, j), uses(b, j)))

# the cells an index view's indices lie in
def ix.box(+ns: List<&2, U32>, ix: B.Ix) -> List<&2, Z.Iv>:
  match ix:
    case B.IxNo{}:
      Nil{}
    case B.IxAt{off, st, mul}:
      [Z.Iv{off, U32.inc(K.reach(st, ns))}]

def out.ix(+ns: List<&2, U32>, v: B.View) -> List<&2, Z.Iv>:
  match v:
    case B.View{off, st, ix}:
      ix.box(ns, ix)

# the boxes of the inputs e names, from input j on
def ins.rd(vs: List<&2, B.View>, +ns: List<&2, U32>, +e: B.Ex, +j: U32) -> List<&2, Z.Iv>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      List.append(&2, Z.Iv, Bool.pick(List<&2, Z.Iv>, uses(e, j), [Z.box(ns, v)], Nil{}),
        ins.rd(t, ns, e, U32.inc(j)))

def kill(r: Bool & Z.Iv, a: Bool) -> List<&2, Z.Iv>:
  (ok, +o) = r
  Bool.pick(List<&2, Z.Iv>, Bool.and(ok, a), [o], Nil{})

def es.fx(es: B.Es) -> Fx:
  match es:
    case B.Es{+ns, +red, op, +acc, +out, ins, +ex}:
      Fx{List.append(&2, Z.Iv, ins.rd(ins, ns, ex, 0),
           List.append(&2, Z.Iv, Bool.pick(List<&2, Z.Iv>, U32.is_eq(acc, 0), Nil{}, [Z.box(ns, out)]), out.ix(ns, out))),
         [Z.box(ns, out)],
         kill(Z.ein.out(ns, red, out), U32.is_eq(acc, 0))}

# a Seq reads its output (the state it carries) and every input
def seq.fx(es: B.Es) -> Fx:
  match es:
    case B.Es{+ns, red, op, acc, +out, ins, ex}:
      Fx{Z.box(ns, out) <> List.append(&2, Z.Iv, Z.boxes(ns, ins), out.ix(ns, out)), [Z.box(ns, out)], Nil{}}

def mm.kill(r: Bool & List<&2, Z.Iv>, b: Bool) -> List<&2, Z.Iv>:
  (ok, +os) = r
  Bool.pick(List<&2, Z.Iv>, Bool.and(ok, b), os, Nil{})

def fx(op: P.Op) -> Fx:
  match op:
    case P.Mm{+ta, +tb, +m, +n, +k, +nb, al, +ao, +lda, +sa, +bo, +ldb, +sb, +be, +co, +ldc, +sc}:
      Fx{List.append(&2, Z.Iv, [Z.mat.box(ta, m, k, nb, ao, lda, sa), Z.mat.box(tb, k, n, nb, bo, ldb, sb)],
           Bool.pick(List<&2, Z.Iv>, F32.is_eq(be, 0.0), Nil{}, [Z.mat.box(0, m, n, nb, co, ldc, sc)])),
         [Z.mat.box(0, m, n, nb, co, ldc, sc)],
         mm.kill(Z.mm.out(m, n, nb, co, ldc, sc), F32.is_eq(be, 0.0))}
    case P.Ein{es, spec, g}:
      es.fx(es)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      seq.fx(es)

# The data's index views (2026-11-29) ------------------------------------------
#
# Every index view of the trainer indexes by the data: the embedding's
# gather (and its transpose's scatter) by the tokens, the loss's read of the
# target's logit (and its transpose) by the targets; both are ids below the
# vocabulary vb (the tokenizer's). Such a view reaches from its offset up to
# (vb - 1)·mul past its own reach (Bulk.bend's View.at: off + Σ st·p +
# mul·index), not every cell. Only dead's walk uses this bound (the reads
# of what it keeps); everywhere else an index view is still every cell.
# Before this the embedding's scatter, the backward's last op, read every
# cell as far as dead could tell, so it kept every op before it.

# the data's cells [lo, hi), the bound on its ids
type Ib is Data:
  Ib{lo: U32, hi: U32, vb: U32}

def ix.box.b(data: Bool, +off: U32, +st: List<&2, U32>, +ns: List<&2, U32>, +mul: U32, +vb: U32) -> Z.Iv:
  Bool.pick(Z.Iv, data, Z.Iv{off, U32.add(U32.inc(K.reach(st, ns)), U32.mul(U32.sub(vb, 1), mul))}, Z.every())

def ix.at.b(ix: B.Ix, +off: U32, +st: List<&2, U32>, +ns: List<&2, U32>, +ib: Ib) -> Z.Iv:
  match ix ib:
    case B.IxNo{} _:
      Z.Iv{off, U32.inc(K.reach(st, ns))}
    case B.IxAt{+io, ist, mul} Ib{+lo, +hi, vb}:
      ix.box.b(Bool.and(U32.is_le(lo, io), U32.is_le(U32.add(io, U32.inc(K.reach(ist, ns))), hi)), off, st, ns, mul, vb)

# a view's box, an index view through the data bounded by its ids
def box.b(+ns: List<&2, U32>, v: B.View, +ib: Ib) -> Z.Iv:
  match v:
    case B.View{+off, +st, ix}:
      ix.at.b(ix, off, st, ns, ib)

def boxes.b(+ns: List<&2, U32>, vs: List<&2, B.View>, +ib: Ib) -> List<&2, Z.Iv>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      box.b(ns, v, ib) <> boxes.b(ns, t, ib)

def ins.rd.b(vs: List<&2, B.View>, +ns: List<&2, U32>, +e: B.Ex, +j: U32, +ib: Ib) -> List<&2, Z.Iv>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      List.append(&2, Z.Iv, Bool.pick(List<&2, Z.Iv>, uses(e, j), [box.b(ns, v, ib)], Nil{}),
        ins.rd.b(t, ns, e, U32.inc(j), ib))

def es.rd.b(es: B.Es, +ib: Ib) -> List<&2, Z.Iv>:
  match es:
    case B.Es{+ns, red, op, +acc, +out, ins, +ex}:
      List.append(&2, Z.Iv, ins.rd.b(ins, ns, ex, 0, ib),
        List.append(&2, Z.Iv, Bool.pick(List<&2, Z.Iv>, U32.is_eq(acc, 0), Nil{}, [box.b(ns, out, ib)]), out.ix(ns, out)))

def seq.rd.b(es: B.Es, +ib: Ib) -> List<&2, Z.Iv>:
  match es:
    case B.Es{+ns, red, op, acc, +out, ins, ex}:
      box.b(ns, out, ib) <> List.append(&2, Z.Iv, boxes.b(ns, ins, ib), out.ix(ns, out))

# what an op reads, as fx has it but for the data's index views
def rd.b(op: P.Op, +ib: Ib) -> List<&2, Z.Iv>:
  match op:
    case P.Mm{+ta, +tb, +m, +n, +k, +nb, al, +ao, +lda, +sa, +bo, +ldb, +sb, +be, +co, +ldc, +sc}:
      List.append(&2, Z.Iv, [Z.mat.box(ta, m, k, nb, ao, lda, sa), Z.mat.box(tb, k, n, nb, bo, ldb, sb)],
        Bool.pick(List<&2, Z.Iv>, F32.is_eq(be, 0.0), Nil{}, [Z.mat.box(0, m, n, nb, co, ldc, sc)]))
    case P.Ein{es, spec, g}:
      es.rd.b(es, ib)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      seq.rd.b(es, ib)

# Constants ----------------------------------------------------------------------

def same.b(a: Bool, +b: Bool) -> Bool:
  match a:
    case True{}:
      b
    case False{}:
      Bool.not(b)

def es.out(es: B.Es) -> Z.Iv:
  match es:
    case B.Es{+ns, red, op, acc, out, ins, ex}:
      Z.box(ns, out)

# an op's output box, if it has transposes (want True: every product, an
# einsum or Seq of grad True) or has none (want False)
def out.of(op: P.Op, +want: Bool) -> List<&2, Z.Iv>:
  match op:
    case P.Mm{ta, tb, +m, +n, k, +nb, al, ao, lda, sa, bo, ldb, sb, be, +co, +ldc, +sc}:
      Bool.pick(List<&2, Z.Iv>, want, [Z.mat.box(0, m, n, nb, co, ldc, sc)], Nil{})
    case P.Ein{es, spec, g}:
      Bool.pick(List<&2, Z.Iv>, same.b(g, want), [es.out(es)], Nil{})
    case P.Seq{es, k, rev, c, spec, sl, g}:
      Bool.pick(List<&2, Z.Iv>, same.b(g, want), [es.out(es)], Nil{})

def outs(ops: List<&2, P.Op>, +want: Bool) -> List<&2, Z.Iv>:
  match ops:
    case Nil{}:
      Nil{}
    case op <> t:
      List.append(&2, Z.Iv, out.of(op, want), outs(t, want))

# the constants of a forward: the data (tin up to x0), and the outputs of
# ops without transposes that no op with transposes also writes
def consts(+fwd: List<&2, P.Op>, +tin: U32, +x0: U32) -> List<&2, Z.Iv>:
  add(Z.Iv{tin, U32.sub(x0, tin)}, Z.cut.all(outs(fwd, True{}), union(outs(fwd, False{}), Nil{})))

def const.pick(drop: Bool, op: P.Op, rest: List<&2, P.Op>) -> List<&2, P.Op>:
  match drop:
    case True{}:
      rest
    case False{}:
      op <> rest

# the ops of a backward but those that write only constants' tangents (dc)
def const(ops: List<&2, P.Op>, +dc: List<&2, Z.Iv>) -> List<&2, P.Op>:
  match ops:
    case Nil{}:
      Nil{}
    case +op <> t:
      const.pick(Z.covered.all(dc, Fx.wr(fx(op))), op, const(t, dc))

# Dead ops -----------------------------------------------------------------------

# the walk's state: the cells live after the ops still to walk, and the
# ops kept so far (in program order)
type Dg is Data:
  Dg{live: List<&2, Z.Iv>, acc: List<&2, P.Op>}

def dead.sel(keep: Bool, +f: Fx, +rd: List<&2, Z.Iv>, op: P.Op, +live: List<&2, Z.Iv>, acc: List<&2, P.Op>) -> Dg:
  match keep:
    case True{}:
      Dg{union(rd, Z.cut.all(Fx.kl(f), live)), op <> acc}
    case False{}:
      Dg{live, acc}

def dead.one(+f: Fx, +rd: List<&2, Z.Iv>, op: P.Op, +live: List<&2, Z.Iv>, acc: List<&2, P.Op>) -> Dg:
  dead.sel(meets.any(Fx.wr(f), live), f, rd, op, live, acc)

# ops last first
def dead.go(ops: List<&2, P.Op>, st: Dg, +ib: Ib) -> List<&2, P.Op>:
  match ops st:
    case Nil{} Dg{live, acc}:
      acc
    case +op <> t Dg{+live, acc}:
      dead.go(t, dead.one(fx(op), rd.b(op, ib), op, live, acc), ib)

# the ops of p whose writes may be read: live, the cells live at the end; ib
# the data and the bound on its ids
def dead(+ib: Ib, +live: List<&2, Z.Iv>, p: List<&2, P.Op>) -> List<&2, P.Op>:
  dead.go(List.reverse(&2, P.Op, p), Dg{live, Nil{}}, ib)

# Inlining -----------------------------------------------------------------------

# every index a reduced bit names has one point (a map, as far as cells go)
def is.map(ns: List<&2, U32>, +red: U32) -> Bool:
  match ns:
    case Nil{}:
      True{}
    case +n <> t:
      Bool.and(Bool.or(U32.is_eq(U32.and(red, 1), 0), U32.is_eq(n, 1)), is.map(t, U32.shr(red)))

def view.eq(a: B.View, b: B.View) -> Bool:
  match a b:
    case B.View{oa, sa, ia} B.View{ob, sb, ib}:
      Bool.and(U32.is_eq(oa, ob), Bool.and(K.st.eq(P.pad6(sa), P.pad6(sb)), Bool.and(K.direct.ix(ia), K.direct.ix(ib))))

def eqs(vs: List<&2, B.View>, +out: B.View) -> List<&2, Bool>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      view.eq(v, out) <> eqs(t, out)

def nth.b(xs: List<&2, Bool>, +k: U32) -> Bool:
  match xs:
    case Nil{}:
      False{}
    case x <> t:
      Bool.pick(Bool, U32.is_eq(k, 0), x, nth.b(t, U32.sub(k, 1)))

def shift.ex(e: B.Ex, +d: U32) -> B.Ex:
  match e:
    case B.EIn{k}:
      B.EIn{U32.add(k, d)}
    case B.EIx{i}:
      B.EIx{i}
    case B.EK{c}:
      B.EK{c}
    case B.E1{op, a}:
      B.E1{op, shift.ex(a, d)}
    case B.E2{op, a, b}:
      B.E2{op, shift.ex(a, d), shift.ex(b, d)}
    case B.ESel{c, a, b}:
      B.ESel{shift.ex(c, d), shift.ex(a, d), shift.ex(b, d)}

# A's value at a point, as its put leaves it: 0 + e, or old + (0 + e)
def sub.in(h: Bool, +k: U32, +r: B.Ex, +acc: U32) -> B.Ex:
  match h:
    case False{}:
      B.EIn{k}
    case True{}:
      Bool.pick(B.Ex, U32.is_eq(acc, 0), B.E2{0, B.EK{0.0}, r}, B.E2{0, B.EIn{k}, B.E2{0, B.EK{0.0}, r}})

def sub(e: B.Ex, +hs: List<&2, Bool>, +r: B.Ex, +acc: U32) -> B.Ex:
  match e:
    case B.EIn{+k}:
      sub.in(nth.b(hs, k), k, r, acc)
    case B.EIx{i}:
      B.EIx{i}
    case B.EK{c}:
      B.EK{c}
    case B.E1{op, a}:
      B.E1{op, sub(a, hs, r, acc)}
    case B.E2{op, a, b}:
      B.E2{op, sub(a, hs, r, acc), sub(b, hs, r, acc)}
    case B.ESel{c, a, b}:
      B.ESel{sub(c, hs, r, acc), sub(a, hs, r, acc), sub(b, hs, r, acc)}

def nodes(e: B.Ex) -> U32:
  match e:
    case B.EIn{k}:
      1
    case B.EIx{i}:
      1
    case B.EK{c}:
      1
    case B.E1{op, a}:
      U32.inc(nodes(a))
    case B.E2{op, a, b}:
      U32.inc(U32.add(nodes(a), nodes(b)))
    case B.ESel{c, a, b}:
      U32.inc(U32.add(nodes(c), U32.add(nodes(a), nodes(b))))

def keep.pick(u: Bool, v: B.View, rest: List<&2, B.View>) -> List<&2, B.View>:
  match u:
    case True{}:
      v <> rest
    case False{}:
      rest

# the inputs e names, in order
def keep(vs: List<&2, B.View>, +e: B.Ex, +j: U32) -> List<&2, B.View>:
  match vs:
    case Nil{}:
      Nil{}
    case v <> t:
      keep.pick(uses(e, j), v, keep(t, e, U32.inc(j)))

# how many of the inputs below k e names
def below(+e: B.Ex, k: Nat) -> U32:
  match k:
    case 0n:
      0
    case 1n+(+p):
      U32.add(below(e, p), Bool.pick(U32, uses(e, U32.from_nat(p)), 1, 0))

def renum(e: B.Ex, +e0: B.Ex) -> B.Ex:
  match e:
    case B.EIn{k}:
      B.EIn{below(e0, U32.to_nat(k))}
    case B.EIx{i}:
      B.EIx{i}
    case B.EK{c}:
      B.EK{c}
    case B.E1{op, a}:
      B.E1{op, renum(a, e0)}
    case B.E2{op, a, b}:
      B.E2{op, renum(a, e0), renum(b, e0)}
    case B.ESel{c, a, b}:
      B.ESel{renum(c, e0), renum(a, e0), renum(b, e0)}

# an einsum without the inputs its expression does not name
def prune(es: B.Es) -> B.Es:
  match es:
    case B.Es{ns, red, op, acc, out, ins, +ex}:
      B.Es{ns, red, op, acc, out, keep(ins, ex, 0), renum(ex, ex)}

# within the GPU kernels' bounds (bulk.c: FT_MAXIN inputs, FT_MAXEX nodes)
def fits(+es: B.Es) -> Bool:
  match es:
    case B.Es{ns, red, op, acc, out, ins, ex}:
      Bool.and(Nat.is_le(List.length(&2, B.View, ins), 8n), U32.is_le(nodes(ex), 500))

# every input e names either reads A's output as A wrote it (the same view)
# or reads apart from O
def views.ok(vs: List<&2, B.View>, +ns: List<&2, U32>, +e: B.Ex, +out: B.View, +o: Z.Iv, +j: U32) -> Bool:
  match vs:
    case Nil{}:
      True{}
    case +v <> t:
      Bool.and(Bool.or(Bool.not(uses(e, j)), Bool.or(view.eq(v, out), Bool.not(hit([o], Z.box(ns, v))))),
        views.ok(t, ns, e, out, o, U32.inc(j)))

# some input e names is A's output
def any.eq(vs: List<&2, B.View>, +e: B.Ex, +out: B.View, +j: U32) -> Bool:
  match vs:
    case Nil{}:
      False{}
    case +v <> t:
      Bool.or(Bool.and(uses(e, j), view.eq(v, out)), any.eq(t, e, out, U32.inc(j)))

# O's cells os are read by nothing from ops on before they are overwritten,
# and at the end lie in D (dd); rd: the op before ops read some of them
def gone(ops: List<&2, P.Op>, rd: Bool, os: List<&2, Z.Iv>, +dd: List<&2, Z.Iv>) -> Bool:
  match ops rd os:
    case _ True{} _:
      False{}
    case _ False{} Nil{}:
      True{}
    case Nil{} False{} +x <> +xs:
      Z.covered.all(dd, x <> xs)
    case +op <> t False{} +x <> +xs:
      gone(t, meets.any(Fx.rd(fx(op)), x <> xs), Z.cut.all(Fx.kl(fx(op)), x <> xs), dd)

type Hit is Data:
  Miss{}
  Hit{ops: List<&2, P.Op>}

def c.fin(go: Bool, es2: B.Es, g: Bool, t: List<&2, P.Op>, pre: List<&2, P.Op>) -> Hit:
  match go:
    case False{}:
      Miss{}
    case True{}:
      Hit{List.append(&2, P.Op, List.reverse(&2, P.Op, pre), P.ein(es2, g) <> t)}

# C': C reading A's inputs where it read O (O dead after C: gone)
def c.new(ok: Bool, +nc: List<&2, U32>, +rc: U32, +opc: U32, +ac: U32, +oc: B.View, +ic: List<&2, B.View>,
  +ec: B.Ex, g: Bool, +t: List<&2, P.Op>, pre: List<&2, P.Op>, +acc: U32, +out: B.View,
  +ins: List<&2, B.View>, +ex: B.Ex, +o: Z.Iv, +dd: List<&2, Z.Iv>) -> Hit:
  match ok:
    case False{}:
      Miss{}
    case True{}:
      +es2 = prune(B.Es{nc, rc, opc, ac, oc, List.append(&2, B.View, ic, ins),
        sub(ec, eqs(ic, out), shift.ex(ex, U32.from_nat(List.length(&2, B.View, ic))), acc)})
      c.fin(Bool.and(fits(es2), gone(t, False{}, [o], dd)), es2, g, t, pre)

# C an einsum over A's loop, writing apart from O, reading O only as A wrote it
def c.es(es: B.Es, g: Bool, +t: List<&2, P.Op>, pre: List<&2, P.Op>, +ns: List<&2, U32>, +acc: U32,
  +out: B.View, +ins: List<&2, B.View>, +ex: B.Ex, +o: Z.Iv, +dd: List<&2, Z.Iv>) -> Hit:
  match es:
    case B.Es{+nc, +rc, +opc, +ac, +oc, +ic, +ec}:
      c.new(Bool.and(K.st.eq(nc, ns),
        Bool.and(Bool.not(hit([o], Z.box(nc, oc))),
        Bool.and(Bool.not(meets.any(out.ix(nc, oc), [o])),
        Bool.and(views.ok(ic, nc, ec, out, o, 0), any.eq(ic, ec, out, 0))))),
        nc, rc, opc, ac, oc, ic, ec, g, t, pre, acc, out, ins, ex, o, dd)

def try.c(c: P.Op, +t: List<&2, P.Op>, pre: List<&2, P.Op>, +ns: List<&2, U32>, +acc: U32,
  +out: B.View, +ins: List<&2, B.View>, +ex: B.Ex, +o: Z.Iv, +dd: List<&2, Z.Iv>) -> Hit:
  match c:
    case P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc}:
      Miss{}
    case P.Ein{es, spec, g}:
      c.es(es, g, t, pre, ns, acc, out, ins, ex, o, dd)
    case P.Seq{es, k, rev, cy, spec, sl, g}:
      Miss{}

# the first op after A that touches O: Here; one that writes what A reads
# before it: Stop; else Go on
type Sk is Data:
  Go{}
  Stop{}
  Here{}

def classify(+f: Fx, +o: Z.Iv, +ra: List<&2, Z.Iv>) -> Sk:
  +touch = meets.any(List.append(&2, Z.Iv, Fx.rd(f), Fx.wr(f)), [o])
  +clob = meets.any(Fx.wr(f), ra)
  Bool.pick(Sk, touch, Here{}, Bool.pick(Sk, clob, Stop{}, Go{}))

type Fd is Data:
  FNone{}
  FAt{pre: List<&2, P.Op>, c: P.Op, t: List<&2, P.Op>}

# pre's head is C
def found(pre: List<&2, P.Op>, t: List<&2, P.Op>) -> Fd:
  match pre:
    case Nil{}:
      FNone{}
    case c <> rest:
      FAt{rest, c, t}

# pre: the ops passed, last first; s: the class of the last one
def find(ops: List<&2, P.Op>, s: Sk, pre: List<&2, P.Op>, +o: Z.Iv, +ra: List<&2, Z.Iv>) -> Fd:
  match ops s:
    case _ Stop{}:
      FNone{}
    case Nil{} Here{}:
      found(pre, Nil{})
    case c <> t Here{}:
      found(pre, c <> t)
    case Nil{} Go{}:
      FNone{}
    case +c <> t Go{}:
      find(t, classify(fx(c), o, ra), c <> pre, o, ra)

def try.at(fd: Fd, +ns: List<&2, U32>, +acc: U32, +out: B.View, +ins: List<&2, B.View>, +ex: B.Ex,
  +o: Z.Iv, +dd: List<&2, Z.Iv>) -> Hit:
  match fd:
    case FNone{}:
      Miss{}
    case FAt{pre, c, t}:
      try.c(c, t, pre, ns, acc, out, ins, ex, o, dd)

def try.go(go: Bool, +t: List<&2, P.Op>, +ns: List<&2, U32>, +acc: U32, +out: B.View, +ins: List<&2, B.View>,
  +ex: B.Ex, +o: Z.Iv, +dd: List<&2, Z.Iv>) -> Hit:
  match go:
    case False{}:
      Miss{}
    case True{}:
      try.at(find(t, Go{}, Nil{}, o, ins.rd(ins, ns, ex, 0)), ns, acc, out, ins, ex, o, dd)

def try.o(r: Bool & Z.Iv, +t: List<&2, P.Op>, +ns: List<&2, U32>, +red: U32, +op: U32, +acc: U32, +out: B.View,
  +ins: List<&2, B.View>, +ex: B.Ex, +dd: List<&2, Z.Iv>) -> Hit:
  (d, +o) = r
  try.go(Bool.and(d, Bool.and(is.map(ns, red), U32.is_eq(op, 0))), t, ns, acc, out, ins, ex, o, dd)

# A a map, a sum, into dense cells O
def try.es(es: B.Es, +t: List<&2, P.Op>, +dd: List<&2, Z.Iv>) -> Hit:
  match es:
    case B.Es{+ns, +red, +op, +acc, +out, +ins, +ex}:
      try.o(Z.ein.out(ns, red, out), t, ns, red, op, acc, out, ins, ex, dd)

# A against the ops after it
def try(+a: P.Op, +t: List<&2, P.Op>, +dd: List<&2, Z.Iv>) -> Hit:
  match a:
    case P.Mm{ta, tb, m, n, k, nb, al, ao, lda, sa, bo, ldb, sb, be, co, ldc, sc}:
      Miss{}
    case P.Ein{es, spec, g}:
      try.es(es, t, dd)
    case P.Seq{es, k, rev, c, spec, sl, g}:
      Miss{}

# the ops still to see, and those done (last first)
type Ig is Data:
  Ig{ops: List<&2, P.Op>, done: List<&2, P.Op>}

def inline.step(h: Hit, a: P.Op, t: List<&2, P.Op>, done: List<&2, P.Op>) -> Ig:
  match h:
    case Miss{}:
      Ig{t, a <> done}
    case Hit{ops}:
      Ig{ops, done}

# An inlined A leaves C' to be seen again (it may be some later op's A);
# every step drops an op or moves one to done, so the walk ends; fuel
# bounds it
def inline.go(+dd: List<&2, Z.Iv>, fuel: Nat, st: Ig) -> List<&2, P.Op>:
  match fuel st:
    case 0n Ig{ops, done}:
      List.append(&2, P.Op, List.reverse(&2, P.Op, done), ops)
    case 1n+k Ig{ops, done}:
      match ops:
        case Nil{}:
          List.reverse(&2, P.Op, done)
        case +a <> +t:
          inline.go(dd, k, inline.step(try(a, t, dd), a, t, done))

# every A of p inlined into its C where the law allows; dd: D, the cells
# dead at the end
def inline(+dd: List<&2, Z.Iv>, +p: List<&2, P.Op>) -> List<&2, P.Op>:
  inline.go(dd, Nat.mul(2n, List.length(&2, P.Op, p)), Ig{p, Nil{}})

# The rewrite --------------------------------------------------------------------

# a backward bw rewritten: fwd its forward (whose constants const finds), g
# the tangents' offset, tin the data's start, x0 the residual stream's, ws
# the workspace's, sc the scalars', mo the moments', vb the vocabulary (the
# bound on the data's ids). The cells dead at the end: D = [g + tin, mo),
# and (2026-11-29) the forward's scratch [ws, sc), the workspace's and the
# head's values, which every forward writes before it reads them (and the
# update's Muon and clip scratch too): what a backward leaves there no
# caller reads.
def opt(+fwd: List<&2, P.Op>, +g: U32, +tin: U32, +x0: U32, +ws: U32, +sc: U32, +mo: U32, +vb: U32, bw: List<&2, P.Op>) -> List<&2, P.Op>:
  +ib = {Ib{tin, x0, vb} : Ib}
  +dd = {[Z.Iv{ws, U32.sub(sc, ws)}, Z.Iv{U32.add(g, tin), U32.sub(mo, U32.add(g, tin))}] : List<&2, Z.Iv>}
  +lv = {[Z.Iv{0, ws}, Z.Iv{sc, U32.sub(U32.add(g, tin), sc)}, Z.Iv{mo, U32.sub(4294967295, mo)}] : List<&2, Z.Iv>}
  dead(ib, lv, inline(dd, dead(ib, lv, const(bw, shift(consts(fwd, tin, x0), g)))))
