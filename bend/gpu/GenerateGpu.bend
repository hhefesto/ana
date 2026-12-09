import Base
import ../Generate.bend as G
import ../Dense/Run.bend as R

# The `ana` app (Generate.bend) for a GPU (2026-12-09, the user: "Decoding
# and scoring on the GPU: build them for CUDA, check them against the CPU").
# Generate.bend's main after Dense/Run.bend's gpu.on(): the bang that makes
# upstream's runtime map the heap to the GPU's managed memory under
# `+RTS --gpu MEM -RTS`, so the dense decoder's bulk ops (bend/effs/bulk.c)
# run as cuBLAS calls and NVRTC kernels. Without --gpu, or in a build
# without BEND_CUDA, it is Generate.bend as it is: the same program, the
# same output. tests/decode-dense.bend and tests/prefill-dense.bend hold
# the dense decoder to Model.bend's decode; bend/gpu/DecodeGpu.bend and
# PrefillGpu.bend run them with the dense side on the GPU.
def main() -> IO(Unit):
  do IO<Unit>:
    R.gpu.on()
    G.main()
