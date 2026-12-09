import Base
import ../Sys.bend as S
import ../Clock.bend as Ck
import ../CorpusV2/Steps.bend as St
import ../Box/Local.bend as Lc
import ../Box/Remote.bend as Rm
import ../Box/Vast.bend as Vs

# gpu-measure (2026-12-09, the user: "Decoding and scoring on the GPU:
# build them for CUDA, check them against the CPU, then time E1, E5 and
# bpb, and find the start-up delay, on one rented box (cheapest NVIDIA, at
# most 1 h of the 2 h cap, destroyed automatically, run by a Bend tool)").
#
# One box, start to end: the credit; the cheapest offer that fits OFFER
# (vastai search offers, sorted by dph_total, at most MAXDPH $/h); the box
# rented; at once a systemd timer of its own that destroys it MINUTES after
# (it outlives this program: a crash here, a lost login, a stalled stage all
# end at the timer); the box running (else destroyed and the next offer, at
# most 3); rsync and clang on it; IN's files pushed; bend/gpu/measure.sh's
# stages, each with its own deadline; IN2's files (the big checkpoint) and
# the scoring stages; the logs pulled into OUT; the box destroyed and its
# absence read from the listing, then the timer stopped. Everything it does
# is logged with a stamp, and a stage's whole answer goes to the log.
#
#   V        the vastai CLI (Box/Vast.bend)
#   OFFER    the search (default below), MAXDPH (0.30), MINUTES (55)
#   IN IN2   directories pushed to ~/ana (links followed), OUT the pulls
#   DRY=1    the offers only: nothing rented
#   ATTACH   "INSTANCE root@HOST PORT": the stages on a box rented before (not rented again)
#   SSH_OPTS and the rest as Box/Remote.bend reads them
#
# Every def is prefixed `ms.`.

def ms.say(+line: String) -> IO(Unit):
  Ck.say("gpu-measure: " ++ line)

def ms.text(m: Maybe<&2, St.StTk>) -> String:
  match m:
    case Some{t}:
      S.str(St.st.js.text(t))
    case None{}:
      ""

# a field of a JSON object, or of the first object of a list
def ms.field(+vs: List<&2, St.StJv>, +key: String) -> String:
  +top = ms.text(St.st.js.at(vs, [St.StJkK{S.b(key)}]))
  Bool.pick(String, String.is_empty(top), ms.text(St.st.js.at(vs, [St.StJkI{0n}, St.StJkK{S.b(key)}])), top)

# Offers ----------------------------------------------------------------------------------

type MsOffer is Data:
  MsOffer{id: String, dph: String, gpu: String, geo: String, cuda: String}

def ms.offer.at(+vs: List<&2, St.StJv>, +k: Nat) -> MsOffer:
  MsOffer{ms.text(Vs.vst.field.in(vs, k, "id")), ms.text(Vs.vst.field.in(vs, k, "dph_total")),
    ms.text(Vs.vst.field.in(vs, k, "gpu_name")), ms.text(Vs.vst.field.in(vs, k, "geolocation")),
    ms.text(Vs.vst.field.in(vs, k, "cuda_max_good"))}

def ms.offer.id(+o: MsOffer) -> String:
  match o:
    case MsOffer{i, d, g, l, c}:
      i

def ms.offer.show(+o: MsOffer) -> String:
  match o:
    case MsOffer{i, d, g, l, c}:
      "offer " ++ i ++ ": " ++ g ++ ", $" ++ d ++ "/h, " ++ l ++ ", CUDA " ++ c

# the listing's first n offers, in its order (cheapest first), those with an id
def ms.offers.go(n: Nat, +vs: List<&2, St.StJv>, +k: Nat) -> List<&2, MsOffer>:
  match n:
    case 0n:
      Nil{}
    case 1n+p:
      +o = ms.offer.at(vs, k)
      +rest = ms.offers.go(p, vs, 1n+k)
      Bool.pick(List<&2, MsOffer>, String.is_empty(ms.offer.id(o)), rest, o <> rest)

def ms.offers.got(m: Maybe<&2, List<&2, St.StJv>>, +n: Nat) -> List<&2, MsOffer>:
  match m:
    case Some{+vs}:
      ms.offers.go(n, vs, 0n)
    case None{}:
      Nil{}

def ms.offers.of(+json: List<&2, U32>, +n: Nat) -> List<&2, MsOffer>:
  ms.offers.got(St.st.js.values(json), n)

# dph at most max, both read as numbers (an unreadable one is not cheap)
def ms.cheap.cmp(a: Maybe<&2, St.StF>, b: Maybe<&2, St.StF>) -> Bool:
  match a b:
    case Some{+x} Some{+y}:
      Bool.not(Cmp.is_gt(St.st.f.cmp(x, y)))
    case _ _:
      False{}

def ms.cheap(+dph: String, +max: String) -> Bool:
  ms.cheap.cmp(St.st.f.read(S.b(dph)), St.st.f.read(S.b(max)))

def ms.offer.cheap(+o: MsOffer, +max: String) -> Bool:
  match o:
    case MsOffer{i, d, g, l, c}:
      ms.cheap(d, max)

# The box -----------------------------------------------------------------------------------

type MsCfg is Data:
  MsCfg{v: String, mins: String, inp: String, inp2: String, out: String}

def ms.v(+c: MsCfg) -> String:
  match c:
    case MsCfg{v, m, i, i2, o}:
      v

def ms.mins(+c: MsCfg) -> String:
  match c:
    case MsCfg{v, m, i, i2, o}:
      m

def ms.inp(+c: MsCfg) -> String:
  match c:
    case MsCfg{v, m, i, i2, o}:
      i

def ms.inp2(+c: MsCfg) -> String:
  match c:
    case MsCfg{v, m, i, i2, o}:
      i2

def ms.out(+c: MsCfg) -> String:
  match c:
    case MsCfg{v, m, i, i2, o}:
      o

def ms.unit(+inst: String) -> String:
  "ana-measure-wd-" ++ inst

# the rented instance's id: the answer's new_contract
def ms.created.got(m: Maybe<&2, List<&2, St.StJv>>) -> String:
  match m:
    case Some{+vs}:
      ms.field(vs, "new_contract")
    case None{}:
      ""

def ms.created(+o: Lc.LclOut) -> String:
  ms.created.got(St.st.js.values(Lc.lcl.out(o)))

type MsAt is Data:
  MsAt{status: String, host: String, port: String}

def ms.at.got(m: Maybe<&2, List<&2, St.StJv>>) -> MsAt:
  match m:
    case Some{+vs}:
      MsAt{ms.field(vs, "actual_status"), ms.field(vs, "ssh_host"), ms.field(vs, "ssh_port")}
    case None{}:
      MsAt{"", "", ""}

def ms.at.of(+o: Lc.LclOut) -> MsAt:
  ms.at.got(St.st.js.values(Lc.lcl.out(o)))

def ms.at.up(+a: MsAt) -> Bool:
  match a:
    case MsAt{s, h, p}:
      Bool.and(String.eq(s, "running"), Bool.not(Bool.or(String.is_empty(h), String.is_empty(p))))

def ms.at.status(+a: MsAt) -> String:
  match a:
    case MsAt{s, h, p}:
      s

# `vastai show instance INST` every 15 s, n times at most, until it runs
def ms.wait.if(up: Bool, +a: MsAt, again: IO(Maybe<&2, MsAt>)) -> IO(Maybe<&2, MsAt>):
  match up:
    case True{}:
      IO.pure(Maybe<&2, MsAt>, Some{a})
    case False{}:
      again

def ms.wait(n: Nat, +v: String, +inst: String) -> IO(Maybe<&2, MsAt>):
  match n:
    case 0n:
      do IO<Maybe<&2, MsAt>>:
        ms.say("instance " ++ inst ++ " not running in time")
        return None{}
    case 1n+p:
      do IO<Maybe<&2, MsAt>>:
        +o : Lc.LclOut <- Vs.vst.run(v, ["show", "instance", inst, "--raw"])
        +a : MsAt = ms.at.of(o)
        ms.say("instance " ++ inst ++ ": " ++ ms.at.status(a))
        ms.wait.if(ms.at.up(a), a, IO.bind(Unit, Maybe<&2, MsAt>, IO.sleep(15000), (u: Unit) => ms.wait(p, v, inst)))

# Destroy: until the listing says it is gone (n tries); then the timer goes
def ms.gone.if(+l: Vs.VstLs, +c: MsCfg, +inst: String, again: IO(Bool)) -> IO(Bool):
  match l:
    case Vs.VstLsNo{}:
      do IO<Bool>:
        ms.say("instance " ++ inst ++ " destroyed: not listed")
        +o : Lc.LclOut <- Lc.lcl.run(60, "systemctl", ["--user", "stop", ms.unit(inst) ++ ".timer"])
        return True{}
    case _:
      do IO<Bool>:
        ms.say("instance " ++ inst ++ " " ++ Vs.vst.ls.show(l))
        again

def ms.destroy(n: Nat, +c: MsCfg, +inst: String) -> IO(Bool):
  match n:
    case 0n:
      do IO<Bool>:
        ms.say("instance " ++ inst ++ " NOT CONFIRMED DESTROYED; the timer " ++ ms.unit(inst) ++ " stays armed")
        return False{}
    case 1n+p:
      do IO<Bool>:
        +o : Lc.LclOut <- Vs.vst.destroy(ms.v(c), inst)
        ms.say("destroy " ++ inst ++ ": " ++ S.str(Lc.lcl.out(o)) ++ S.str(Lc.lcl.err(o)))
        IO.sleep(5000)
        +l : Vs.VstLs <- Vs.vst.listed(ms.v(c), inst)
        ms.gone.if(l, c, inst, ms.destroy(p, c, inst))

# Stages ------------------------------------------------------------------------------------

# one command line on the box, its answer logged; whether it exited 0
def ms.stage(+b: Rm.RmtBox, +secs: U32, +cmd: String) -> IO(Bool):
  do IO<Bool>:
    ms.say("$ " ++ cmd)
    +t0 : Nat <- IO.now()
    +o : Lc.LclOut <- Rm.rmt.ssh(b, secs, cmd)
    +t1 : Nat <- IO.now()
    IO.print(S.str(Lc.lcl.out(o)))
    IO.print(S.str(Lc.lcl.err(o)))
    ms.say("exit " ++ U32.show(Lc.lcl.status(o)) ++ " in " ++ Nat.show(Nat.div(Nat.sub(t1, t0), 1000n)) ++ " s")
    return Lc.lcl.ok(o)

def ms.push(+b: Rm.RmtBox, +src: String, +dst: String) -> IO(Bool):
  do IO<Bool>:
    ms.say("push " ++ src ++ " -> " ++ dst)
    +t0 : Nat <- IO.now()
    +ok : Bool <- Rm.rmt.push(b, src ++ "/", dst, ["-L"])
    +t1 : Nat <- IO.now()
    ms.say(Bool.pick(String, ok, "pushed", "PUSH FAILED") ++ " in " ++ Nat.show(Nat.div(Nat.sub(t1, t0), 1000n)) ++ " s")
    return ok

def ms.pull(+b: Rm.RmtBox, +src: String, +dir: String) -> IO(Bool):
  do IO<Bool>:
    +ok : Bool <- Rm.rmt.pull(b, src, dir, [])
    ms.say(Bool.pick(String, ok, "pulled ", "PULL FAILED ") ++ src)
    return ok

# the stages after setup, in order; a failed one is logged and the next runs
# (each stands alone), except that nothing runs on a box that did not build
def ms.after.build(ok: Bool, +b: Rm.RmtBox, +c: MsCfg) -> IO(Unit):
  match ok:
    case False{}:
      ms.say("the build failed: no stage runs")
    case True{}:
      do IO<Unit>:
        t : Bool <- ms.stage(b, 600, "bash ana/measure.sh tests")
        a : Bool <- ms.stage(b, 600, "env LIMIT=420 bash ana/measure.sh start a traind-a")
        z : Bool <- ms.stage(b, 600, "env LIMIT=420 bash ana/measure.sh start z traind-z")
        e : Bool <- ms.stage(b, 1200, "bash ana/measure.sh e1 cold 3")
        f : Bool <- ms.stage(b, 1200, "bash ana/measure.sh e1 warm 3")
        p : Bool <- ms.push(b, ms.inp2(c), "ana/")
        s : Bool <- ms.stage(b, 1200, "bash ana/measure.sh bpb bpb-fp32 32 fp32")
        u : Bool <- ms.stage(b, 1200, "bash ana/measure.sh bpb bpb-tf32 32 tf32")
        IO.pure(Unit, Unit{})

def ms.after.push(ok: Bool, +b: Rm.RmtBox, +c: MsCfg) -> IO(Unit):
  match ok:
    case False{}:
      ms.say("the files did not arrive: no stage runs")
    case True{}:
      do IO<Unit>:
        k : Bool <- ms.stage(b, 1500, "bash ana/measure.sh build")
        ms.after.build(k, b, c)

def ms.on.box(+b: Rm.RmtBox, +c: MsCfg) -> IO(Unit):
  do IO<Unit>:
    u0 : Bool <- ms.stage(b, 120, "true")
    u1 : Bool <- ms.stage(b, 600, "apt-get update -qq")
    u2 : Bool <- ms.stage(b, 900, "env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq rsync clang-15 gdb")
    u3 : Bool <- ms.stage(b, 60, "mkdir -p ana/weights ana/e1 ana/out")
    ok : Bool <- ms.push(b, ms.inp(c), "ana/")
    u4 : Bool <- ms.stage(b, 1200, "bash ana/measure.sh setup")
    ms.after.push(Bool.and(ok, u4), b, c)
    p1 : Bool <- ms.pull(b, "ana/*.log", ms.out(c))
    p2 : Bool <- ms.pull(b, "ana/*.proc", ms.out(c))
    p3 : Bool <- ms.pull(b, "ana/*.build", ms.out(c))
    p4 : Bool <- ms.pull(b, "ana/e1", ms.out(c))
    IO.pure(Unit, Unit{})

# E5 (E5=1; 2026-12-09, the user: "Rent once more, at most 30 min, with nix and
# the checkers on the box, to time E5 end to end"). Two things at once: here,
# `deploy ops act e5setup` (bend/Box/Act.bend: nix, the deploy and the
# checkers, the records, the trees, Mathlib's build; its log OUT/e5setup.log);
# on the box, IN pushed (gen-gpu.c, measure.sh, the checkpoint, the
# tokenizer), clang 19 and gen-gpu built. Then measure.sh's e5 stage runs E5
# (agent-eval, the decoder gen-gpu on the GPU) until MINUTES less E5_MARGIN
# (300) s after the box ran, so that what it wrote is pulled, ended or not,
# before the timer destroys the box.

def ms.e5.after(ok: Bool, +b: Rm.RmtBox, +c: MsCfg, +procs: String, +secs: U32) -> IO(Unit):
  match ok:
    case False{}:
      ms.say("E5 setup or the build failed: E5 does not run")
    case True{}:
      do IO<Unit>:
        e : Bool <- ms.stage(b, secs, "bash ana/measure.sh e5 gpu " ++ procs)
        IO.pure(Unit, Unit{})

def ms.e5.say(+o: Lc.LclOut) -> IO(Bool):
  do IO<Bool>:
    IO.print(S.str(Lc.lcl.out(o)))
    IO.print(S.str(Lc.lcl.err(o)))
    ms.say("e5setup: exit " ++ U32.show(Lc.lcl.status(o)))
    return Lc.lcl.ok(o)

def ms.on.box.e5(+b: Rm.RmtBox, +c: MsCfg, +host: String, +port: String) -> IO(Unit):
  do IO<Unit>:
    +dep : String <- S.env("E5_DEPLOY", "/home/hhefesto/src/ana/run/e5/gcroot-deploy/bin/deploy")
    +procs : String <- S.env("E5_PROCS", "4")
    +mins : Nat <- S.env.nat("MINUTES", 55n)
    +margin : Nat <- S.env.nat("E5_MARGIN", 300n)
    +t0 : Nat <- IO.now()
    u0 : Bool <- ms.stage(b, 120, "true")
    u1 : Bool <- ms.stage(b, 600, "apt-get update -qq")
    u2 : Bool <- ms.stage(b, 900, "env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq rsync wget gnupg lsb-release software-properties-common")
    u3 : Bool <- ms.stage(b, 60, "mkdir -p ana/weights ana/out")
    ms.say("e5setup from here, its log " ++ ms.out(c) ++ "/e5setup.log")
    s : Chan(Lc.LclOut) <- IO.fork(Lc.LclOut, Lc.lcl.run(3600, "env", ["ACT_LOG=" ++ ms.out(c) ++ "/e5setup.log", dep, "ops", "act", "e5setup", host, port]))
    ok : Bool <- ms.push(b, ms.inp(c), "ana/")
    u4 : Bool <- ms.stage(b, 1200, "bash ana/measure.sh setup")
    k : Bool <- ms.stage(b, 900, "bash ana/measure.sh build1 gen-gpu")
    +o : Lc.LclOut <- IO.join(Lc.LclOut, s)
    e : Bool <- ms.e5.say(o)
    +t1 : Nat <- IO.now()
    +left : Nat = Nat.sub(Nat.sub(Nat.mul(mins, 60n), margin), Nat.div(Nat.sub(t1, t0), 1000n))
    ms.say("E5 gets " ++ Nat.show(left) ++ " s")
    ms.e5.after(Bool.and(e, Bool.and(ok, Bool.and(u4, k))), b, c, procs, U32.from_nat(Nat.max(left, 60n)))
    p1 : Bool <- ms.pull(b, "ana/*.log", ms.out(c))
    p2 : Bool <- ms.pull(b, "ana/*.build", ms.out(c))
    p3 : Bool <- ms.pull(b, "/home/hhefesto/src/ana/run/e5/gpu", ms.out(c))
    IO.pure(Unit, Unit{})

def ms.on.box.any(e5: Bool, +b: Rm.RmtBox, +c: MsCfg, +host: String, +port: String) -> IO(Unit):
  match e5:
    case True{}:
      ms.on.box.e5(b, c, host, port)
    case False{}:
      ms.on.box(b, c)

def ms.on(+b: Rm.RmtBox, +c: MsCfg, +host: String, +port: String) -> IO(Unit):
  do IO<Unit>:
    +e : String <- S.env("E5", "")
    ms.on.box.any(String.eq(e, "1"), b, c, host, port)

# Renting -----------------------------------------------------------------------------------

def ms.run.up(m: Maybe<&2, MsAt>, +c: MsCfg, +inst: String) -> IO(Bool):
  match m:
    case None{}:
      do IO<Bool>:
        g : Bool <- ms.destroy(3n, c, inst)
        return False{}
    case Some{MsAt{s, +h, +p}}:
      do IO<Bool>:
        ms.say("instance " ++ inst ++ " running: root@" ++ h ++ " port " ++ p)
        b : Rm.RmtBox <- Rm.rmt.box("root@" ++ h, p)
        ms.on(b, c, "root@" ++ h, p)
        g : Bool <- ms.destroy(3n, c, inst)
        return True{}

# armed: the timer that destroys the box MINUTES from now, whatever happens here
def ms.armed.if(ok: Bool, +o: Lc.LclOut, +c: MsCfg, +inst: String) -> IO(Bool):
  match ok:
    case False{}:
      do IO<Bool>:
        ms.say("the timer did not arm (" ++ S.str(Lc.lcl.err(o)) ++ "): destroying at once")
        g : Bool <- ms.destroy(3n, c, inst)
        return True{}
    case True{}:
      do IO<Bool>:
        ms.say("timer " ++ ms.unit(inst) ++ " destroys instance " ++ inst ++ " in " ++ ms.mins(c) ++ " minutes")
        m : Maybe<&2, MsAt> <- ms.wait(24n, ms.v(c), inst)
        ms.run.up(m, c, inst)

def ms.armed(+o: Lc.LclOut, +c: MsCfg, +inst: String) -> IO(Bool):
  ms.armed.if(Lc.lcl.ok(o), o, c, inst)

def ms.rented.if(none: Bool, +inst: String, +c: MsCfg) -> IO(Bool):
  match none:
    case True{}:
      do IO<Bool>:
        ms.say("nothing rented")
        return False{}
    case False{}:
      do IO<Bool>:
        ms.say("rented instance " ++ inst)
        +o : Lc.LclOut <- Lc.lcl.run(60, "systemd-run", ["--user", "--unit=" ++ ms.unit(inst), "--on-active=" ++ ms.mins(c) ++ "m",
          ms.v(c), "destroy", "instance", inst, "-y"])
        ms.armed(o, c, inst)

def ms.rented(+inst: String, +c: MsCfg) -> IO(Bool):
  ms.rented.if(String.is_empty(inst), inst, c)

def ms.next(done: Bool, again: IO(Unit)) -> IO(Unit):
  match done:
    case True{}:
      ms.say("done")
    case False{}:
      again

# the offers in order until one box runs (a box that does not is destroyed)
def ms.try(os: List<&2, MsOffer>, +img: String, +c: MsCfg) -> IO(Unit):
  match os:
    case Nil{}:
      ms.say("no offer gave a running box")
    case +o <> rest:
      do IO<Unit>:
        ms.say("renting " ++ ms.offer.show(o))
        +disk : String <- S.env("DISK", "40")
        +r : Lc.LclOut <- Vs.vst.run(ms.v(c), ["create", "instance", ms.offer.id(o), "--image", img, "--disk", disk, "--ssh", "--direct", "--raw"])
        done : Bool <- ms.rented(ms.created(r), c)
        ms.next(done, ms.try(rest, img, c))

def ms.cheap.all(os: List<&2, MsOffer>, +max: String) -> List<&2, MsOffer>:
  match os:
    case Nil{}:
      Nil{}
    case +o <> rest:
      +more = ms.cheap.all(rest, max)
      Bool.pick(List<&2, MsOffer>, ms.offer.cheap(o, max), o <> more, more)

def ms.show.all(os: List<&2, MsOffer>) -> IO(Unit):
  match os:
    case Nil{}:
      IO.pure(Unit, Unit{})
    case +o <> rest:
      do IO<Unit>:
        ms.say(ms.offer.show(o))
        ms.show.all(rest)

def ms.go(dry: Bool, os: List<&2, MsOffer>, +img: String, +c: MsCfg) -> IO(Unit):
  match dry:
    case True{}:
      do IO<Unit>:
        ms.show.all(os)
        ms.say("DRY: nothing rented")
    case False{}:
      ms.try(os, img, c)

def ms.credit.ok(+cr: Vs.VstCr) -> Bool:
  match cr:
    case Vs.VstCrOf{t, low}:
      Bool.not(low)
    case Vs.VstCrNone{w}:
      False{}

def ms.credit.show(+cr: Vs.VstCr) -> String:
  match cr:
    case Vs.VstCrOf{+t, low}:
      "$" ++ S.str(t)
    case Vs.VstCrNone{+w}:
      w

def ms.offer.query() -> String:
  "num_gpus=1 gpu_ram>=16 cpu_ram>=32 compute_cap>=800 reliability>0.98 verified=true rentable=true cuda_max_good>=12.8 disk_space>=40 inet_up>=200 inet_down>=200"

def ms.start.if(ok: Bool, +cr: Vs.VstCr, +dry: Bool, +q: String, +max: String, +img: String, +c: MsCfg) -> IO(Unit):
  match ok:
    case False{}:
      ms.say("credit " ++ ms.credit.show(cr) ++ ": under $2 or unread, nothing rented")
    case True{}:
      do IO<Unit>:
        ms.say("credit " ++ ms.credit.show(cr))
        +o : Lc.LclOut <- Vs.vst.run(ms.v(c), ["search", "offers", q, "-o", "dph_total", "--limit", "3", "--raw"])
        +os : List<&2, MsOffer> = ms.cheap.all(ms.offers.of(Lc.lcl.out(o), 3n), max)
        ms.say(Nat.show(List.length(&2, MsOffer, os)) ++ " offers at most $" ++ max ++ "/h")
        ms.go(dry, os, img, c)

def ms.start(+cr: Vs.VstCr, +dry: Bool, +q: String, +max: String, +img: String, +c: MsCfg) -> IO(Unit):
  ms.start.if(ms.credit.ok(cr), cr, dry, q, max, img, c)

# ATTACH="INSTANCE HOST PORT": a box this program rented before (its timer
# armed), taken up again from the stages: nothing rented; destroyed at the end
# as a rented one is (2026-12-09: the first run's build needed clang 19)
def ms.attach.go(+ws: List<&2, List<&2, U32>>, +c: MsCfg) -> IO(Unit):
  +inst = S.str(Lc.lcl.nth(ws, 0n))
  +host = S.str(Lc.lcl.nth(ws, 1n))
  +port = S.str(Lc.lcl.nth(ws, 2n))
  do IO<Unit>:
    ms.say("attached to instance " ++ inst ++ ": " ++ host ++ " port " ++ port)
    b : Rm.RmtBox <- Rm.rmt.box(host, port)
    ms.on(b, c, host, port)
    g : Bool <- ms.destroy(3n, c, inst)
    IO.pure(Unit, Unit{})

def ms.main.if(none: Bool, +at: String, +cr: Vs.VstCr, +dry: Bool, +q: String, +max: String, +img: String, +c: MsCfg) -> IO(Unit):
  match none:
    case True{}:
      ms.start(cr, dry, q, max, img, c)
    case False{}:
      ms.attach.go(Lc.lcl.words(S.b(at)), c)

def main() -> IO(Unit):
  do IO<Unit>:
    +v : String <- Vs.vst.bin()
    +q : String <- S.env("OFFER", ms.offer.query())
    +max : String <- S.env("MAXDPH", "0.30")
    +mins : String <- S.env("MINUTES", "55")
    +dry : String <- S.env("DRY", "")
    +inp : String <- S.env("IN", "in")
    +inp2 : String <- S.env("IN2", "in2")
    +out : String <- S.env("OUT", "out")
    +img : String <- S.env("IMAGE", "nvidia/cuda:12.8.1-devel-ubuntu22.04")
    +at : String <- S.env("ATTACH", "")
    cr : Vs.VstCr <- Vs.vst.credit(v, "2")
    ms.main.if(String.is_empty(at), at, cr, String.eq(dry, "1"), q, max, img, MsCfg{v, mins, inp, inp2, out})
