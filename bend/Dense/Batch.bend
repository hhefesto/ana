import Base
import ../Bulk.bend as B
import ./Ex.bend as X
import ./Op.bend as P
import ./Layout.bend as L
import ./Step.bend as S

# The optimizer's update with Muon's same-shape matrices batched (2026-11-28,
# bendbis's DESIGN.md, "ana's training twice as fast", step K1; the user:
# "/goal ana's training with bendbis should be twice as fast as training
# with vanilla bend. Use the functor adjunction approach for insight and
# denotational design").
#
# Step.bend's update runs Muon one matrix after another: each matrix's
# Newton-Schulz iterations use one scratch area, so matrix j+1 must wait for
# matrix j, and a step's update is 2,926 ops (run 9: fp100m, 93 matrices of
# three shapes, 30 ops each). Its meaning on the parameters and the
# optimizer state does not depend on that order: two ops whose footprints
# are apart commute, and the matrices' footprints are apart once each has
# scratch of its own. So here every matrix of a shape gets its own scratch
# (struct of arrays: the X's side by side, then the A's, ...), and the
# shape's matrices run in lockstep: each of Newton-Schulz's 25 ops is one
# batched op over all of them (a strided batched product, an einsum with
# the matrix as an outer index), and the momentum and the final update run
# once over each run of matrices adjacent in the store (a block's
# attention matrices, its wg and wu), not once a matrix.
#
# What is the same: every parameter, momentum and second moment, bit for
# bit, after any number of steps (tests/batch.bend, on the CPU). What is
# not: the scratch, which lives in [ws, sc) (the layer workspace and the
# head, free once the backward is done; Step.bend's Muon scratch is there
# too) and which nothing reads before writing it again.
#
# The order of the update's ops changes too: the AdamW ops (embedding,
# vectors, final norm) first, then the Muon shapes. Every AdamW op and
# every Muon op reads the gradients and the step's scalar cells, which no
# update op writes, and writes only its own parameters' cells (and the
# scratch), so they commute.

def cat(xss: List<&2, List<&2, P.Op>>) -> List<&2, P.Op>:
  List.concat(&2, P.Op, xss)

def v(off: U32, st: List<&2, U32>) -> B.View:
  P.view(off, st)

# Runs ----------------------------------------------------------------------
#
# A run is t matrices adjacent in the store (each n cells, the next one
# right after the last), the j-th to the (j+t-1)-th of a chunk.

type Run is Data:
  Run{off: U32, j: U32, t: U32}

# the run so far is t matrices from o (the j-th on); x is the next offset,
# adj whether it comes right after the run
def runs.go(xs: List<&2, U32>, adj: Bool, +o: U32, +j: U32, +t: U32, +n: U32, +x: U32) -> List<&2, Run>:
  match xs:
    case Nil{}:
      match adj:
        case True{}:
          [Run{o, j, U32.inc(t)}]
        case False{}:
          [Run{o, j, t}, Run{x, U32.add(j, t), 1}]
    case +y <> rest:
      match adj:
        case True{}:
          runs.go(rest, U32.is_eq(y, U32.add(o, U32.mul(U32.inc(t), n))), o, j, U32.inc(t), n, y)
        case False{}:
          Run{o, j, t} <> runs.go(rest, U32.is_eq(y, U32.add(x, n)), x, U32.add(j, t), 1, n, y)

def runs(+n: U32, xs: List<&2, U32>) -> List<&2, Run>:
  match xs:
    case Nil{}:
      Nil{}
    case x <> Nil{}:
      [Run{x, 0, 1}]
    case +x <> +y <> rest:
      runs.go(rest, U32.is_eq(y, U32.add(x, n)), x, 0, 1, n, y)

# Chunks --------------------------------------------------------------------
#
# A shape's matrices in chunks of at most cap, so a chunk's scratch fits in
# [ws, sc) (at run 9's sizes one chunk holds a whole shape).

# cur holds the chunk so far (i offsets, last first); x is the next offset,
# full whether the chunk already holds cap
def chunks.go(xs: List<&2, U32>, full: Bool, +cap: Nat, +i: Nat, cur: List<&2, U32>, x: U32) -> List<&2, List<&2, U32>>:
  match xs:
    case Nil{}:
      match full:
        case True{}:
          [List.reverse(&2, U32, cur), [x]]
        case False{}:
          [List.reverse(&2, U32, x <> cur)]
    case y <> t:
      match full:
        case True{}:
          List.reverse(&2, U32, cur) <> chunks.go(t, Nat.is_eq(1n, cap), cap, 1n, [x], y)
        case False{}:
          chunks.go(t, Nat.is_eq(1n+i, cap), cap, 1n+i, x <> cur, y)

def chunks(+cap: Nat, xs: List<&2, U32>) -> List<&2, List<&2, U32>>:
  match xs:
    case Nil{}:
      Nil{}
    case x <> Nil{}:
      [[x]]
    case x <> y <> t:
      chunks.go(t, Nat.is_eq(1n, cap), cap, 1n, [x], y)

# A chunk's ops -------------------------------------------------------------
#
# g matrices of r × c (n = r c cells, k = min(r, c)); the scratch from x:
# X g·n cells, A, AA and PP g·k² each, PX g·n, NX g (one cell a matrix).

# momentum' = mu·momentum + s·g and X = s·g + mu·momentum' over a run
def pre(rs: List<&2, Run>, +ly: L.Lay, +h: S.Hy, +n: U32, +x: U32) -> List<&2, P.Op>:
  match rs:
    case Nil{}:
      Nil{}
    case Run{+o, +j, +t} <> rest:
      +nt = U32.mul(t, n)
      +gv = v(U32.add(o, L.Lay.g(ly)), [1])
      +mv = v(U32.add(o, L.Lay.m(ly)), [1])
      +mu = S.Hy.mu(h)
      +gs = X.mul(X.x(2), X.x(1))
      P.ein(B.Es{[nt], 0, 0, 0, mv, [mv, gv, S.bcast(S.cell.clip(ly))], X.add(X.mul(X.k(mu), X.x(0)), gs)}, False{}) <>
      P.ein(B.Es{[nt], 0, 0, 0, v(U32.add(x, U32.mul(j, n)), [1]), [mv, gv, S.bcast(S.cell.clip(ly))],
        X.add(gs, X.mul(X.k(mu), X.x(0)))}, False{}) <>
      pre(rest, ly, h, n, x)

# p' = p - lr (sc X + wd p) over a run
def post(rs: List<&2, Run>, +ly: L.Lay, +h: S.Hy, +n: U32, +x: U32, +sc: F32) -> List<&2, P.Op>:
  match rs:
    case Nil{}:
      Nil{}
    case Run{+o, +j, +t} <> rest:
      +p = v(o, [1])
      P.ein(B.Es{[U32.mul(t, n)], 0, 0, 0, p, [p, v(U32.add(x, U32.mul(j, n)), [1]), S.bcast(S.cell.lr(ly))],
        X.add(X.x(0), X.mul(X.neg(X.x(2)), X.add(X.mul(X.k(sc), X.x(1)), X.mul(X.k(S.Hy.wd(h)), X.x(0)))))}, False{}) <>
      post(rest, ly, h, n, x, sc)

# one Newton-Schulz iteration on every X of the chunk (Step.bend's ns.pick,
# each product batched over the g matrices, each map over g·(its cells))
def ns.mm(wide: Bool, +g: U32, +r: U32, +c: U32, +x: U32, +a: U32, +aa: U32, +pp: U32, +px: U32, +n: U32, +kk: U32,
  ap: P.Op, upd: P.Op) -> List<&2, P.Op>:
  match wide:
    case True{}:
      [P.Mm{0, 1, r, r, c, g, 1.0, x, c, n, x, c, n, 0.0, a, r, kk},
       P.Mm{0, 1, r, r, r, g, 1.0, a, r, kk, a, r, kk, 0.0, aa, r, kk},
       ap,
       P.Mm{0, 0, r, c, r, g, 1.0, pp, r, kk, x, c, n, 0.0, px, c, n},
       upd]
    case False{}:
      [P.Mm{1, 0, c, c, r, g, 1.0, x, c, n, x, c, n, 0.0, a, c, kk},
       P.Mm{0, 1, c, c, c, g, 1.0, a, c, kk, a, c, kk, 0.0, aa, c, kk},
       ap,
       P.Mm{0, 0, r, c, c, g, 1.0, x, c, n, pp, c, kk, 0.0, px, c, n},
       upd]

def ns.step(+wide: Bool, +g: U32, +r: U32, +c: U32, +x: U32, +a: U32, +aa: U32, +pp: U32, +px: U32) -> List<&2, P.Op>:
  +n = U32.mul(r, c)
  +k = U32.min(r, c)
  +kk = U32.mul(k, k)
  ap = P.ein(B.Es{[kk, g], 0, 0, 0, v(pp, [1, kk]), [v(a, [1, kk]), v(aa, [1, kk])],
          X.add(X.mul(X.k(F32.neg(4.775)), X.x(0)), X.mul(X.k(2.0315), X.x(1)))}, False{})
  upd = P.ein(B.Es{[n, g], 0, 0, 0, v(x, [1, n]), [v(x, [1, n]), v(px, [1, n])],
           X.add(X.mul(X.k(3.4445), X.x(0)), X.x(1))}, False{})
  ns.mm(wide, g, r, c, x, a, aa, pp, px, n, kk, ap, upd)

def ns.iter(i: Nat, +wide: Bool, +g: U32, +r: U32, +c: U32, +x: U32, +a: U32, +aa: U32, +pp: U32, +px: U32) -> List<&2, P.Op>:
  match i:
    case 0n:
      Nil{}
    case 1n+q:
      List.append(&2, P.Op, ns.step(wide, g, r, c, x, a, aa, pp, px), ns.iter(q, wide, g, r, c, x, a, aa, pp, px))

def chunk(+ly: L.Lay, +h: S.Hy, +r: U32, +c: U32, +offs: List<&2, U32>) -> List<&2, P.Op>:
  +g = U32.from_nat(List.length(&2, U32, offs))
  +n = U32.mul(r, c)
  +k = U32.min(r, c)
  +kk = U32.mul(k, k)
  +x = L.Lay.ws(ly)
  +a = U32.add(x, U32.mul(g, n))
  +aa = U32.add(a, U32.mul(g, kk))
  +pp = U32.add(aa, U32.mul(g, kk))
  +px = U32.add(pp, U32.mul(g, kk))
  +nx = U32.add(px, U32.mul(g, n))
  +rs = runs(n, offs)
  +sc = F32.mul(0.2, F32.sqrt(U32.to_f32(U32.max(r, c))))
  cat([pre(rs, ly, h, n, x),
       [P.ein(B.Es{[n, g], 1, 0, 0, v(nx, [0, 1]), [v(x, [1, n])], X.mul(X.x(0), X.x(0))}, False{}),
        P.ein(B.Es{[n, g], 0, 0, 0, v(x, [1, n]), [v(x, [1, n]), v(nx, [0, 1])],
          X.mul(X.div(X.k(1.0), X.add(X.sqrt(X.x(1)), X.k(1.0e-7))), X.x(0))}, False{})],
       ns.iter(5n, U32.is_le(r, c), g, r, c, x, a, aa, pp, px),
       post(rs, ly, h, n, x, sc)])

def chunks.ops(cs: List<&2, List<&2, U32>>, +ly: L.Lay, +h: S.Hy, +r: U32, +c: U32) -> List<&2, P.Op>:
  match cs:
    case Nil{}:
      Nil{}
    case ch <> t:
      List.append(&2, P.Op, chunk(ly, h, r, c, ch), chunks.ops(t, ly, h, r, c))

# a matrix's scratch, in cells
def per(+r: U32, +c: U32) -> U32:
  +k = U32.min(r, c)
  U32.add(U32.mul(2, U32.mul(r, c)), U32.add(U32.mul(3, U32.mul(k, k)), 1))

# every matrix of r × c at offs, in chunks that fit (and of at most lim)
def shape(+ly: L.Lay, +h: S.Hy, +lim: Nat, +r: U32, +c: U32, offs: List<&2, U32>) -> List<&2, P.Op>:
  +cap = U32.div(U32.sub(L.Lay.sc(ly), L.Lay.ws(ly)), per(r, c))
  chunks.ops(chunks(Nat.min(lim, U32.to_nat(U32.max(cap, 1))), offs), ly, h, r, c)

# The matrices, by shape ------------------------------------------------------

# d × d: the attention's (wq, wk, wv, wo, and GLA's wa)
def offs.dd(bs: List<&2, L.BP>) -> List<&2, U32>:
  match bs:
    case Nil{}:
      Nil{}
    case +bp <> t:
      List.append(&2, U32,
        Bool.pick(List<&2, U32>, L.BP.gla(bp),
          [L.BP.wq(bp), L.BP.wk(bp), L.BP.wv(bp), L.BP.wo(bp), L.BP.wa(bp)],
          [L.BP.wq(bp), L.BP.wk(bp), L.BP.wv(bp), L.BP.wo(bp)]),
        offs.dd(t))

# f × d: wg and wu
def offs.fd(bs: List<&2, L.BP>) -> List<&2, U32>:
  match bs:
    case Nil{}:
      Nil{}
    case +bp <> t:
      L.BP.wg(bp) <> L.BP.wu(bp) <> offs.fd(t)

# d × f: wd
def offs.df(bs: List<&2, L.BP>) -> List<&2, U32>:
  match bs:
    case Nil{}:
      Nil{}
    case +bp <> t:
      L.BP.wd(bp) <> offs.df(t)

# a block's vectors, by AdamW (Step.bend's blk.gla and blk.sm, the matrices
# left out)
def blk.adams.k(gla: Bool, +ly: L.Lay, +h: S.Hy, +m: L.Dm, +bp: L.BP) -> List<&2, P.Op>:
  match gla:
    case True{}:
      cat([S.adam(ly, h, L.BP.ra(bp), L.Dm.d(m), False{}),
           Bool.pick(List<&2, P.Op>, L.Dm.rglru(m), S.adam(ly, h, L.BP.lam(bp), L.Dm.d(m), False{}), Nil{}),
           S.adam(ly, h, L.BP.rf(bp), L.Dm.d(m), False{})])
    case False{}:
      cat([S.adam(ly, h, L.BP.ra(bp), L.Dm.d(m), False{}),
           Bool.pick(List<&2, P.Op>, L.Dm.qk(m), S.adam(ly, h, L.BP.gq(bp), L.Dm.hd(m), True{}), Nil{}),
           Bool.pick(List<&2, P.Op>, L.Dm.qk(m), S.adam(ly, h, L.BP.gk(bp), L.Dm.hd(m), True{}), Nil{}),
           Bool.pick(List<&2, P.Op>, L.Dm.sinks(m), S.adam(ly, h, L.BP.sink(bp), L.Dm.h(m), False{}), Nil{}),
           S.adam(ly, h, L.BP.rf(bp), L.Dm.d(m), False{})])

def blk.adams(+ly: L.Lay, +h: S.Hy, +m: L.Dm, +bp: L.BP) -> List<&2, P.Op>:
  blk.adams.k(L.BP.gla(bp), ly, h, m, bp)

def adams(bs: List<&2, L.BP>, +ly: L.Lay, +h: S.Hy, +m: L.Dm) -> List<&2, P.Op>:
  match bs:
    case Nil{}:
      Nil{}
    case +bp <> t:
      List.append(&2, P.Op, blk.adams(ly, h, m, bp), adams(t, ly, h, m))

# The update ------------------------------------------------------------------

def muon(+lim: Nat, +ly: L.Lay, +h: S.Hy, +m: L.Dm, +max: F32) -> List<&2, P.Op>:
  +d = L.Dm.d(m)
  +f = L.Dm.f(m)
  +bs = L.Lay.blocks(ly)
  cat([S.clip(ly, max), S.adam(ly, h, 0, U32.mul(L.Dm.v(m), d), True{}), adams(bs, ly, h, m),
       S.adam(ly, h, L.Lay.fin(ly), d, False{}),
       shape(ly, h, lim, d, d, offs.dd(bs)), shape(ly, h, lim, f, d, offs.fd(bs)), shape(ly, h, lim, d, f, offs.df(bs))])

# Step.bend's update, Muon batched (AdamW for the matrices: Step.bend's own)
def update(+mu: Bool, +ly: L.Lay, +h: S.Hy, +m: L.Dm, +max: F32) -> List<&2, P.Op>:
  match mu:
    case True{}:
      muon(4294967295n, ly, h, m, max)
    case False{}:
      S.update(False{}, ly, h, m, max)

# the same with chunks of at most lim matrices (tests/batch.bend: chunks of
# 2 and 3, so runs cross chunks)
def update.lim(+lim: Nat, +ly: L.Lay, +h: S.Hy, +m: L.Dm, +max: F32) -> List<&2, P.Op>:
  muon(lim, ly, h, m, max)
