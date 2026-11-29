import Base
import ./Config.bend as C
import ./Dense/Op.bend as P
import ./Dense/Kern.bend as K
import ./Dense/Layout.bend as L
import ./Dense/Step.bend as S
import ./Dense/Batch.bend as Bt
import ./Dense/Zero.bend as Z
import ./Dense/Small.bend as Sm
import ./Train.bend as Tr

# kern-perf: one training step's programs (Perf.bend's census) compiled
# into kernel programs (Dense/Kern.bend), counted: for each phase, its ops,
# the launches after fusing, how many launches are fused groups and how
# many ops they hold. A step runs zero once, fwd and bwd once a micro-batch,
# upd once (Perf.bend); upd.batched is Dense/Batch.bend's update (K1).
#   kern-perf [PRESET] [MICRO] [CHUNK]   (fp100m 4 16: run 9's setting)

def tab(xs: List<String>) -> String:
  match xs:
    case Nil{}:
      ""
    case x <> Nil{}:
      x
    case x <> t:
      x ++ "\t" ++ tab(t)

def phase(+len: U32, +ph: String, +ops: List<&2, P.Op>) -> IO(Unit):
  +ks = K.C(len, ops)
  IO.print(tab([ph, Nat.show(List.length(&2, P.Op, ops)), Nat.show(K.launches(ks)),
                Nat.show(K.groups(ks)), Nat.show(K.fused(ks))]))

# a program's ops, the cells its zeros write, the cells its accumulating
# ops read back (Dense/Zero.bend's deferred zeros: what they save)
def zrow(+ph: String, +ops: List<&2, P.Op>) -> IO(Unit):
  IO.print(tab([ph, Nat.show(List.length(&2, P.Op, ops)), Nat.show(Z.zero.cells(ops)), Nat.show(Z.acc.cells(ops))]))

def census(+c: C.Config, +mb: Nat, +cc: Nat) -> IO(Unit):
  +m = L.Dm.of.cc(c, mb, U32.from_nat(cc))
  +ly = L.Lay.of(c, m)
  +len = K.store.len(L.Lay.depth(ly))
  +h = {S.Hy{0.9, 0.95, 1.0e-8, 0.01, 0.95} : S.Hy}
  +k = F32.div(1.0, F32.from_nat(Nat.max(mb, 1n)))
  do IO<Unit>:
    IO.print(tab(["phase", "ops", "launches", "groups", "in-groups"]))
    phase(len, "zero", S.zero.grads(ly))
    phase(len, "fwd", S.fwd(m, ly))
    phase(len, "bwd", S.bwd(m, ly, k))
    phase(len, "upd", S.update(True{}, ly, h, m, 1.0))
    phase(len, "upd.batched", Bt.update(True{}, ly, h, m, 1.0))
    IO.print(tab(["zeros", "ops", "zero cells", "acc cells"]))
    zrow("bwd", S.bwd(m, ly, k))
    zrow("bwd.deferred", Z.defer(S.bwd(m, ly, k)))
    IO.print(tab(["products", "fwd", "fwd.einsums", "bwd", "bwd.einsums"]))
    IO.print(tab(["", Nat.show(Sm.mms(S.fwd(m, ly))), Nat.show(Sm.mms(Sm.einsums(S.fwd(m, ly)))), Nat.show(Sm.mms(S.bwd(m, ly, k))), Nat.show(Sm.mms(Sm.einsums(S.bwd(m, ly, k))))]))

def nat.of(+s: String, +d: Nat) -> Nat:
  Tr.nat.or(s, d)

def census.args(xs: List<String>) -> IO(Unit):
  match xs:
    case _ <> mb <> cc <> _:
      census(C.Config.fp100m(), nat.of(mb, 4n), nat.of(cc, 16n))
    case _:
      census(C.Config.fp100m(), 4n, 16n)

def main() -> IO(Unit):
  do IO<Unit>:
    xs : List<String> <- IO.args()
    census.args(xs)
