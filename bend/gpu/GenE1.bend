import Base
import ../CorpusV2/Eval.bend as Ev

# `bend-corpus-v2 gen` alone (2026-12-09): E1's generation (CorpusV2/Eval.bend
# ev.gen: every prompt of EVALSET answered greedily, PROCS at a time, into
# DIR/results.nul and DIR/raw.nul) without the rest of corpus-v2, so a rented
# GPU box compiles it in seconds. GEN_BIN and GEN_GPU name the generator and
# its GPU heap (bend/gpu/GenerateGpu.bend); the checking stays on olimpo
# (`bend-corpus-v2 check DIR`), where the checkers are.
#
#   gen-e1 CKPT DIR FORMAT [K]
def main() -> IO(Unit):
  do IO<Unit>:
    argv : List<String> <- IO.args()
    Ev.ev.gen(List.tail(&1, String, argv))
