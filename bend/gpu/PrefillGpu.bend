import Base
import ../tests/prefill-dense.bend as T
import ../Dense/Run.bend as R

# tests/prefill-dense.bend with its dense side on a GPU (2026-12-09, the user:
# "build them for CUDA, check them against the CPU"): gpu.on()'s bang makes
# upstream's runtime map the heap to the GPU's managed memory under
# `+RTS --gpu MEM -RTS`, so the dense decoder's bulk ops run as cuBLAS calls
# and NVRTC kernels, while Model.bend's decode, the meaning it is held to,
# runs on the CPU as before. The same bounds as on the CPU (logits within
# 1e-5 relative; the resets, greedy picks and ties exact).
def main() -> IO(Unit):
  do IO<Unit>:
    R.gpu.on()
    T.main()
