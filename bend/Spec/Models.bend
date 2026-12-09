import Base
import ./Algebra.bend as Al
import ./Autoregressive.bend as Ar
import ./Trie.bend as Tr
import ./Operations.bend as Op
import ./Bradley.bend as Bd
import ./Distance.bend as Ds
import ./Reverse.bend as Rv
import ./Batch.bend as Bt
import ./AutoregressiveTrie.bend as AT
import ./Linear.bend as Ln
import ./Terminating.bend as Tm
import ./Residual.bend as Rs
import ./ResidualStream.bend as RS
import ./Session.bend as Ss
import ../Agent/Spec.bend as Ag

# Models for the proof kernel (the user, 12-09, on `--verdict` failing
# while the checker accepts: "Why. Fix this").
#
# `bend --verdict` re-checks every def in the BendTT kernel. A def with
# template (`~`) parameters is checked once, generically: each `~`
# parameter becomes an opaque constant, and to stay sound the kernel needs
# a model for it, a closed value of that type. It takes one from a call
# of the def with closed arguments in some def's body (calls inside a
# `law` statement are not used). A template def that only laws and other
# template defs call has none, and the kernel reports "no model for" it,
# with every def that reaches it.
#
# Each def here is one such call, at the Bool and Nat instances the
# modules' own checks already use. They prove nothing new and nothing
# runs them; they only give the kernel its models. The laws themselves
# are untouched.

def md.listSum() -> Bool:
  Ar.listSum(~Bool, ~Al.Bool.semiring(), [True{}, False{}])

def md.denotes() -> Bool:
  Ar.denotes(~Bool, ~Bool, ~Bool, ~Al.Bool.semiring(), ~Ar.flip(), True{})([True{}])

def md.concat.after() -> Nat:
  Op.Lang.concat.after(~Nat, ~Nat, ~Al.Nat.semiring(), ~Tr.sum.nat, ~Tr.len.nat, [1n], [2n])

def md.avoid_leave() -> Unit:
  +p = Op.avoid_leave(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, ~Op.tok.eq_refl, [0n], 0n, [], 1n, [], {==})
  Unit{}

def md.windowLoss() -> Bool:
  Ds.windowLoss(~Nat, ~Nat, ~Nat, ~Bool, ~Al.Bool.monoid(), ~Ar.count(), ~Ds.count.cost, [0n], 0n)

def md.prod.add() -> Rv.P2<Bool, Nat>:
  Rv.prod.add(~Bool, ~Nat, ~Al.Bool.monoid(), ~Al.Nat.monoid(), Rv.P2{True{}, 1n}, Rv.P2{False{}, 2n})

def md.sumPullbacks.apply() -> Bool:
  Rv.sumPullbacks.apply(~Bool, ~Bool, ~Bool, ~Al.Bool.monoid(), x => Bool.not(x), x => x, Rv.P2{True{}, False{}})

def md.add.cong2() -> Unit:
  +p = Rv.add.cong2(~Bool, ~Al.Bool.monoid(), True{}, True{}, False{}, False{}, {==}, {==})
  Unit{}

def md.batchD() -> Nat:
  Rv.DP.y(Nat, Nat, Al.Nat.monoid(), Al.Nat.monoid(), Bt.batchD(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Bt.member, [1n, 2n])(3n))

def md.pullbacks() -> Nat:
  Bt.pullbacks(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Bt.member, [1n, 2n], 3n, 1n)

def md.concat() -> Nat:
  Op.Lang.concat(~Nat, ~Nat, ~Al.Nat.semiring(), ~Tr.sum.nat, ~Tr.len.nat, [1n, 2n])

def md.prefixHom() -> Nat:
  Bd.prefixHom(~Nat, ~Nat, ~Nat, ~Al.Nat.semiring(), ~Ar.count(), 0n, [1n], [1n], Bd.identityPrefix(Nat, [1n]))

def md.prod.assoc() -> Unit:
  +p = Rv.prod.assoc(~Bool, ~Nat, ~Al.Bool.monoid(), ~Al.Nat.monoid(), Rv.P2{True{}, 1n}, Rv.P2{False{}, 2n}, Rv.P2{True{}, 3n})
  Unit{}

def md.sumPullbacks() -> Nat:
  Rv.AMap.apply(Rv.P2<Nat, Nat>, Nat, Rv.productMonoid(~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid()), Al.Nat.monoid(),
    Rv.sumPullbacks(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Al.Nat.monoid(),
                    Rv.identityMap(Nat, Al.Nat.monoid()), Rv.identityMap(Nat, Al.Nat.monoid())))(Rv.P2{1n, 2n})

def md.plusD.at() -> Nat:
  Rv.DP.y(Rv.P2<Nat, Nat>, Nat, Rv.productMonoid(~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid()), Al.Nat.monoid(),
    Bt.plusD.at(~Nat, ~Al.Nat.monoid(), Rv.P2{1n, 2n}))

def md.primals() -> Nat:
  Bt.primals(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Bt.member, [1n, 2n], 3n)

def md.word() -> Nat:
  Op.Lang.word(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, [1n])([1n])

def md.avoid() -> Nat:
  Op.Lang.avoid(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, [1n])([2n])

def md.nu_avoid() -> Unit:
  +p = Op.nu_avoid(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, [1n])
  Unit{}

def md.delta_avoid() -> Unit:
  +p = Op.delta_avoid(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, 1n, [2n], 1n, [2n])
  Unit{}

def md.prod.comm() -> Unit:
  +p = Rv.prod.comm(~Bool, ~Nat, ~Al.Bool.monoid(), ~Al.Nat.monoid(), Rv.P2{True{}, 1n}, Rv.P2{False{}, 2n})
  Unit{}

def md.prod.zero_l() -> Unit:
  +p = Rv.prod.zero_l(~Bool, ~Nat, ~Al.Bool.monoid(), ~Al.Nat.monoid(), Rv.P2{True{}, 1n})
  Unit{}

def md.productMonoid() -> Rv.P2<Bool, Nat>:
  Al.MO.zero(Rv.P2<Bool, Nat>, Rv.productMonoid(~Bool, ~Nat, ~Al.Bool.monoid(), ~Al.Nat.monoid()))

def md.pairD.at() -> Rv.P2<Nat, Nat>:
  Rv.DP.y(Nat, Rv.P2<Nat, Nat>, Al.Nat.monoid(), Rv.productMonoid(~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid()),
    Rv.pairD.at(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Al.Nat.monoid(), Bt.member.at(1n, 3n), Bt.member.at(2n, 3n)))

def md.pairD.go() -> Rv.P2<Nat, Nat>:
  Rv.DP.y(Nat, Rv.P2<Nat, Nat>, Al.Nat.monoid(), Rv.productMonoid(~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid()),
    Rv.pairD.go(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Al.Nat.monoid(), Bt.member(1n), Bt.member(2n), 3n))

def md.pairD() -> Rv.P2<Nat, Nat>:
  Rv.DP.y(Nat, Rv.P2<Nat, Nat>, Al.Nat.monoid(), Rv.productMonoid(~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid()),
    Rv.pairD(~Nat, ~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid(), ~Al.Nat.monoid(), Bt.member(1n), Bt.member(2n))(3n))

def md.plusD() -> Nat:
  Rv.DP.y(Rv.P2<Nat, Nat>, Nat, Rv.productMonoid(~Nat, ~Nat, ~Al.Nat.monoid(), ~Al.Nat.monoid()), Al.Nat.monoid(),
    Bt.plusD(~Nat, ~Al.Nat.monoid())(Rv.P2{1n, 2n}))

def md.weightedTrie() -> Tr.Trie(1n, Bool, Bool):
  AT.weightedTrie(~Bool, ~Bool, ~Bool, ~Al.Bool.semiring(), ~Ar.flip(), 1n, True{}, False{})

def md.stateTrie() -> Tr.Trie(1n, Bool, Bool):
  AT.stateTrie(~Bool, ~Bool, ~Bool, ~Al.Bool.semiring(), ~Ar.flip(), 1n, False{})

def md.runE() -> Bool:
  Ln.runE(~Bool, ~Al.Bool.semiring(), ~Nat, ~Ln.bg, ~Ln.bk, ~Ln.bv, [1n, 2n], 1n, 2n, True{})

def md.closedE() -> Bool:
  Ln.closedE(~Bool, ~Al.Bool.semiring(), ~Nat, ~Ln.bg, ~Ln.bk, ~Ln.bv, [1n, 2n], 1n, 2n, True{})

def md.zeroes(i: Nat, j: Nat) -> Bool:
  False{}

def md.closedAt() -> Bool:
  Ln.closedAt(~Bool, ~Al.Bool.semiring(), ~Nat, ~Ln.bg, ~Ln.bk, ~Ln.bv, [1n, 2n], md.zeroes, 1n, 2n)

def md.closedGLA() -> Bool:
  Ln.closedGLA(~Bool, ~Al.Bool.semiring(), ~Nat, ~Ln.bg, ~Ln.bk, ~Ln.bv, [1n, 2n], md.zeroes)(1n)(2n)

def md.term() -> Bool:
  Ln.term(~Bool, ~Al.Bool.semiring(), ~Nat, ~Ln.bg, ~Ln.bk, ~Ln.bv, 1n, 2n, Ln.Suffix{1n, [2n]})

def md.sumTerms() -> Bool:
  Ln.sumTerms(~Bool, ~Al.Bool.semiring(), ~Nat, ~Ln.bg, ~Ln.bk, ~Ln.bv, Ln.suffixes(Nat, [1n, 2n]), 1n, 2n)

def md.stepSum() -> Bool:
  Tm.stepSum(~Bool, ~Bool, ~Bool, ~Al.Bool.semiring(), ~Ar.flip(), False{}, [False{}, True{}])

def md.childSum() -> Bool:
  Tm.childSum(~Bool, ~Bool, ~Bool, ~Al.Bool.semiring(), ~Ar.flip(), False{}, [False{}, True{}], Tm.ends(Bool, 1n, [False{}, True{}]))

def md.weightsOf() -> List<&2, Bool>:
  Rs.weightsOf(~Bool, ~Bool, ~Bool, ~Al.Bool.semiring(), ~Ar.flip(), False{}, Tm.ends(Bool, 1n, [False{}, True{}]))

def md.mass() -> Nat:
  RS.mass(~Nat, ~Al.Nat.semiring(), [1n, 2n])

def md.ones() -> List<&2, Nat>:
  RS.ones(~Nat, ~Al.Nat.semiring(), 2n)

def md.colSums() -> List<&2, Nat>:
  RS.colSums(~Nat, ~Al.Nat.semiring(), 2n, [[1n, 0n], [0n, 1n]])

def md.head.or() -> Nat:
  RS.head.or(~Nat, ~Al.Nat.semiring(), [1n, 2n])

def md.conv.word() -> Nat:
  Ss.conv.word(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, ~Tr.len.nat, [1n], [Op.Cut{[1n], [2n]}])

def md.prompted() -> Nat:
  Ss.prompted(~Nat, ~Nat, ~Al.Nat.semiring(), ~Op.tok.eq, ~Tr.len.nat, [1n], [1n, 2n])

def md.episode() -> Bool:
  Ss.episode(~Bool, ~Nat, ~Bool, ~Al.Bool.semiring(), ~Op.seen(), ~Ss.bool.env, [Ss.Seg{Ag.RoUser{}, [1n]}], False{}, [0n])

def md.full() -> Bool:
  Ss.full(~Bool, ~Nat, ~Bool, ~Al.Bool.semiring(), ~Op.seen(), [Ss.Seg{Ag.RoUser{}, [1n]}], False{})

def md.ColumnStochastic() -> Type:
  RS.ColumnStochastic(~Nat, ~Al.Nat.semiring(), 2n, [[1n, 0n], [0n, 1n]])
