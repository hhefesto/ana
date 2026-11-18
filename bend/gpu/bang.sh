#!/usr/bin/env bash
# Bend's own GPU kernels (bend/Bang/*.bend, 2026-11-18; the user: "I want it
# all in bend", "and make it even faster") on one rented RTX 5090, against
# bulk.c's (cuBLAS, k4): the probes' times (Bang/probe-gemm.bend,
# Bang/probe-glascan.bend) and the bit checks with the bangs on the GPU
# (tests/bang-gemm.bend, tests/bang-glascan.bend: the GPU's cells against
# the CPU definitions'). Rents only with RENT_OK=yes (the user's OK); a
# watchdog destroys the box at 12 minutes whatever happens. A thin shim:
# the programs are Bend, emitted as C into /tmp/bang/box beforehand:
#   bend Bang/probe-gemm.bend -o /tmp/bang/box/p-gemm.c   (and p-glascan,
#   tests/bang-gemm.bend -o /tmp/bang/box/t-gemm.c         t-glascan)
set -u
[ "${RENT_OK:-}" = yes ] || { echo "go-bang.sh rents a GPU box: run it with RENT_OK=yes, after the user's OK"; exit 2; }
A=$HOME/src/ana
cd $A || exit 1
D=run/v9/speed/bang
mkdir -p $D
V=$HOME/.local/share/vastai-venv/bin/vastai
IMG=nvidia/cuda:12.8.1-devel-ubuntu22.04
Q='gpu_name=RTX_5090 num_gpus=1 reliability>0.98 inet_down>500 inet_up>200 disk_space>=40 cpu_ram>=32 cpu_cores_effective>=16 verified=true'
SO="-o StrictHostKeyChecking=accept-new -o ConnectTimeout=30 -o ServerAliveInterval=30 -o BatchMode=yes"
say() { echo "$(date '+%F %T') $*" | tee -a $D/go.log; }
IID=
gone() {
  if [ -n "$IID" ]; then
    say "destroying vast $IID"; $V destroy instance $IID -y >> $D/go.log 2>&1
    sleep 5; $V show instances --raw 2>/dev/null | jq -r '.[].id' | grep -qx "$IID" && say "STILL LISTED: $IID" || say "destroyed $IID"
    IID=
  fi
}
trap 'say "stopped"; gone; exit 1' TERM INT
trap 'gone' EXIT
box() { timeout ${T:-600} ssh $SO -p $SP root@$SH "$@"; }
for f in p-gemm p-glascan t-gemm t-glascan; do [ -s /tmp/bang/box/$f.c ] || { say "missing /tmp/bang/box/$f.c"; exit 1; }; done

credit=$($V show user --raw | jq -r .credit)
say "credit \$$credit"
awk -v c="$credit" 'BEGIN {exit !(c >= 5)}' || { say "credit under \$5; nothing rented"; exit 1; }
off=$($V search offers "$Q" -o dph --raw | jq -r '.[] | select(((.geolocation // "") | test("China|CN")) | not) | "\(.id) \(.dph_total) \(.geolocation)"' \
  | awk '$2 <= 0.80' | head -n 1)
[ -n "$off" ] || { say "no offer under \$0.80/h"; exit 1; }
say "offer $off"
out=$($V create instance ${off%% *} --image $IMG --disk 40 --ssh --direct --raw 2>&1)
IID=$(echo "$out" | grep -o '"new_contract": *[0-9]*' | grep -o '[0-9]*$')
[ -n "$IID" ] || { say "create: $out"; exit 1; }
echo $IID > $D/INSTANCE
say "rented vast $IID"
( sleep 720; echo "$(date '+%F %T') watchdog: 12 minutes, destroying $IID" >> $D/go.log; $V destroy instance $IID -y >> $D/go.log 2>&1 ) &
WD=$!
for i in $(seq 1 30); do
  j=$($V show instance $IID --raw 2>/dev/null | jq 'if type == "array" then .[0] else . end' 2>/dev/null)
  st=$(echo "$j" | jq -r '.actual_status // empty' 2>/dev/null)
  [ "$st" = running ] && break
  sleep 20
done
[ "$st" = running ] || { say "not running after 10 min ($st)"; exit 1; }
HOST=$(echo "$j" | jq -r .ssh_host) PORT=$(echo "$j" | jq -r .ssh_port)
DIP=$(echo "$j" | jq -r '.public_ipaddr // empty' | tr -d ' \n') DPORT=$(echo "$j" | jq -r '.ports["22/tcp"][0].HostPort // empty')
ssh-keygen -R "[$HOST]:$PORT" > /dev/null 2>&1; [ -n "$DIP" ] && ssh-keygen -R "[$DIP]:$DPORT" > /dev/null 2>&1
for i in $(seq 1 20); do ssh $SO -p $PORT root@$HOST true 2>/dev/null && break; sleep 15; done
SH=$HOST SP=$PORT
if [ -n "$DIP" ] && [ -n "$DPORT" ] && ssh $SO -p $DPORT root@$DIP true 2>/dev/null; then SH=$DIP SP=$DPORT; fi
box true || { say "no ssh"; exit 1; }
say "ssh $SH:$SP"

say "setup: rsync, clang 19; the files"
box 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq rsync wget lsb-release gnupg software-properties-common > /dev/null && wget -qO- https://apt.llvm.org/llvm.sh | bash -s -- 19 > /dev/null 2>&1; clang-19 --version | head -1; mkdir -p bang' > $D/setup.log 2>&1 &
SETUP=$!
for i in $(seq 1 40); do box 'command -v rsync' > /dev/null 2>&1 && break; sleep 10; done
box 'command -v rsync' > /dev/null 2>&1 || { say "no rsync on the box after 7 min ($(tail -n 1 $D/setup.log))"; exit 1; }
box 'mkdir -p bang' && rsync -a -e "ssh $SO -p $SP" /tmp/bang/box/p-gemm.c /tmp/bang/box/p-glascan.c /tmp/bang/box/t-gemm.c /tmp/bang/box/t-glascan.c root@$SH:bang/ \
  || { say "rsync failed"; exit 1; }
wait $SETUP
tail -n 2 $D/setup.log | tee -a $D/go.log
say "build"
T=600 box 'cd bang && CU=/usr/local/cuda; for p in p-gemm p-glascan t-gemm t-glascan; do ( clang-19 -DBEND_CUDA=1 -I$CU/include -L$CU/lib64 -std=c11 -O2 $p.c -lpthread -lm -o $p -lcuda -lnvrtc > $p.build 2>&1; echo "$p rc=$?" >> $p.build ) & done; wait; tail -qn 1 *.build; nvidia-smi --query-gpu=name,driver_version,power.limit,memory.total --format=csv,noheader' 2>&1 | tee -a $D/go.log
for r in "p-glascan" "p-gemm" "t-gemm" "t-glascan"; do
  say "run $r"
  T=300 box "cd bang && export LD_LIBRARY_PATH=/usr/local/cuda/lib64; nvidia-smi dmon -s pucm -d 1 > $r.dmon 2>&1 & dm=\$!; ./$r +RTS --gpu 24GB -RTS > $r.log 2>&1; echo \"$r exit \$?\" >> $r.log; kill \$dm; tail -n 30 $r.log" 2>&1 | tee -a $D/go.log
done
rsync -a -e "ssh $SO -p $SP" "root@$SH:bang/*.log" "root@$SH:bang/*.dmon" "root@$SH:bang/*.build" $D/ 2>&1 | tail -2
kill $WD 2>/dev/null
say "done"
