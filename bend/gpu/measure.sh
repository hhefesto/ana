#!/usr/bin/env bash
# measure.sh: the stages bend/gpu/Measure.bend runs on a rented GPU box
# (2026-12-09, the user: "Decoding and scoring on the GPU: build them for
# CUDA, check them against the CPU, then time E1, E5 and bpb, and find the
# start-up delay, on one rented box"). A thin shim: the programs are Bend
# (as C), the driver that rents, pushes, runs these stages, pulls and
# destroys is Measure.bend; what each stage prints is read there.
#
# Expects in ~/ana (pushed by Measure.bend):
#   gen-gpu.c decode-gpu.c prefill-gpu.c gen-e1.c   bend X.bend -o X.c (bend/gpu/*.bend)
#   traind-a.c traind-z.c                           TrainDense.bend before and after bk.zeros
#   weights/code32k.bpe prompts-both.nul r9.dec.ckpt r9.ckpt valid.corpus plan.tsv shard-0-fp100m.corpus
#
#   measure.sh setup            clang 19 (apt.llvm.org)
#   measure.sh build            every binary, in parallel; the GPU (exit 1 when one failed)
#   measure.sh tests            the dense decoder on the GPU against Model.bend's decode (CPU)
#   measure.sh start NAME BIN   run 9's trainer from fresh parameters, 2 steps: the log with its
#                               stamps, and /proc's faults and CPU time each second (NAME.proc)
#   measure.sh e1 NAME PROCS    E1's generation on the GPU (gen-e1, GEN_BIN=gen-gpu): e1/NAME
#   measure.sh bpb NAME WINDOWS NUMERICS
#                               bits per byte of r9.ckpt on valid.corpus's first WINDOWS windows
#   measure.sh build1 BIN       one binary (E5 needs gen-gpu only)
#   measure.sh e5 NAME PROCS    E5 (2026-12-09, the user: "Rent once more, at most 30 min, with nix
#                               and the checkers on the box, to time E5 end to end"): agent-eval
#                               in the workspace `bend-ops act e5setup` made, the decoder gen-gpu
#                               on the GPU: run/e5/NAME there, its log e5-NAME.log here
set -u
cd ~/ana || exit 1
CU=/usr/local/cuda
CLANG=$(for c in clang-19 clang-18 clang-15 clang; do command -v $c && break; done | head -n 1)
CC="$CLANG -DBEND_CUDA=1 -I$CU/include -L$CU/lib64 -std=c11 -O2"
export LD_LIBRARY_PATH=$CU/lib64:${LD_LIBRARY_PATH:-} BEND_NO_TELEMETRY=1
MEM=${MEM:-14GB}
run9="PLAN=plan.tsv RUN_DIR=. SHARD_SIZE=fp100m TOKENIZER_FILE=weights/code32k.bpe
  PRESET=fp100m TRAIN_BATCH=16 TRAIN_MICRO=4 TRAIN_CHUNK=16 BEND_GEMM_NUMERICS=tf32 TRAIN_MASK=kinds
  TRAIN_OPT=muon TRAIN_LR=3e-4 TRAIN_WARMUP=300 TRAIN_WD=0.01 GRAD_CLIP=1.0 EVAL_WINDOWS=0 SAVE_EVERY=0 OUT=out/timing"

case "${1:-}" in
  setup)
    # clang 19: the C bend writes embeds its own source (#embed, C23), which
    # Ubuntu 22.04's clang 15 and gcc 11 refuse (2026-12-09, the first try)
    wget -qO- https://apt.llvm.org/llvm.sh | bash -s -- 19 > setup.log 2>&1
    command -v clang-19 || { tail -n 5 setup.log; exit 1; } ;;
  build)
    mkdir -p out e1
    for p in gen-gpu decode-gpu prefill-gpu traind-a traind-z gen-e1; do
      ( $CC $p.c -lpthread -lm -o $p -lcuda -lnvrtc > $p.build 2>&1; echo "rc=$?" >> $p.build ) &
    done
    wait
    tail -n 1 *.build
    echo "cc $CLANG"
    nvidia-smi --query-gpu=name,driver_version,memory.total,compute_cap --format=csv,noheader
    echo "cores $(nproc)"; free -g | sed -n 2p
    ! grep -L '^rc=0$' *.build | grep . ;;
  build1)
    ( $CC $2.c -lpthread -lm -o $2 -lcuda -lnvrtc > $2.build 2>&1; echo "rc=$?" >> $2.build )
    tail -n 1 $2.build
    nvidia-smi --query-gpu=name,driver_version,memory.total,compute_cap --format=csv,noheader
    echo "cores $(nproc)"; free -g | sed -n 2p
    grep -q '^rc=0$' $2.build ;;
  e5)
    # a run/e5/NAME already there is resumed (agent-eval skips its episodes):
    # a retried stage (a dropped ssh) goes on rather than starting over
    name=$2 ws=/home/hhefesto/src/ana
    s0=$(date +%s%N)
    # LANG: a UTF-8 locale, as olimpo's. Without one (the box of 2026-12-09)
    # GHC wrote ` ' and * for its quotes and bullets, so 25 Haskell and Agda
    # episodes read other checker output than on olimpo (each first differs
    # inside an echo), and every Agda check broke at its first call (tool
    # errors; likely, not proven, the same cause)
    env -C $ws HOME=/home/hhefesto PATH=/usr/local/bin:$PATH LANG=C.UTF-8 LC_ALL=C.UTF-8 \
      AGENT_BIN=$PWD/gen-gpu BENDRTS="--gpu ${GENMEM:-3GB}" \
      EVALSET=run/v2/evalset/prompts-both.nul AGENT_DEPLOY=$ws/run/e5/gcroot-deploy/bin/deploy \
      TOKENS=160 AGENT_CALLS=4 PROCS=$3 THREADS=2 BEND_FT_THREADS=2 \
      run/e5/gcroot-deploy/bin/deploy corpus-v2 agent-eval $PWD/r9.dec.ckpt run/e5/$name 2 > e5-$name.log 2>&1
    echo "rc=$? wall_ms=$(( ($(date +%s%N) - s0) / 1000000 ))"
    tail -n 3 e5-$name.log | cut -c1-200
    cat $ws/run/e5/$name/report.txt ;;
  tests)
    for t in decode-gpu prefill-gpu; do
      echo "== $t"
      ./$t +RTS --gpu 2GB -RTS > $t.log 2>&1
      echo "rc=$?"
      tail -n 4 $t.log
    done ;;
  start)
    name=$2 bin=$3
    env $run9 TRAIN_STEPS=2 stdbuf -oL ./$bin +RTS --gpu $MEM -RTS > $name.log 2>&1 &
    p=$!
    s0=$(date +%s%N)
    : > $name.proc
    while kill -0 $p 2> /dev/null; do
      awk -v t=$(( ($(date +%s%N) - s0) / 1000000 )) '{ print t " ms utime=" $14 " stime=" $15 " minflt=" $10 " majflt=" $12 " rss=" $24 }' /proc/$p/stat >> $name.proc 2> /dev/null
      grep -q 'step=2/' $name.log && kill $p
      [ $(( ($(date +%s%N) - s0) / 1000000000 )) -gt ${LIMIT:-600} ] && { echo "start: over ${LIMIT:-600} s, stopped" >> $name.log; kill $p; }
      sleep 1
    done
    wait $p
    echo "rc=$?"
    grep -E 'plan start|training targets|hot start|reading|parsed|step=[12]/|compiling|over' $name.log | cut -c1-160
    tail -n 1 $name.proc ;;
  e1)
    name=$2
    rm -rf e1/$name
    s0=$(date +%s%N)
    env BEND_FT_THREADS=2 EVALSET=prompts-both.nul PROCS=$3 GEN_BIN=$PWD/gen-gpu GEN_GPU=${GENMEM:-3GB} \
      ./gen-e1 r9.dec.ckpt e1/$name 2 > e1/$name.log 2>&1
    echo "rc=$? wall_ms=$(( ($(date +%s%N) - s0) / 1000000 ))"
    tail -n 2 e1/$name.log ;;
  bpb)
    name=$2
    s0=$(date +%s%N)
    env TRAIN_INIT=r9.ckpt EVAL_CORPUS=valid.corpus EVAL_WINDOWS=$3 TOKENIZER_FILE=weights/code32k.bpe TRAIN_MICRO=4 \
      TRAIN_CHUNK=16 BEND_GEMM_NUMERICS=$4 ./traind-z +RTS --gpu $MEM -RTS > $name.log 2>&1
    echo "rc=$? wall_ms=$(( ($(date +%s%N) - s0) / 1000000 ))"
    tail -n 4 $name.log | cut -c1-200 ;;
  *) sed -n 2,26p "$0"; exit 2 ;;
esac
