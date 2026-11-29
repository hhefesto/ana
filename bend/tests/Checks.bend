import Base
import ../Sys.bend as S
import ../CorpusV2/Steps.bend as St

# Checks: the verdicts of flake.nix's checks, in Bend (the user, 2026-10-14:
# all logic in Bend, sh only a thin shim).  Each subcommand runs its
# programs, reads what they print, says `ok LAW` or `FAIL LAW` for every law
# and exits 1 when one fails: a check's body only copies the sources and
# runs it (no awk, grep, cmp or diff decides).  The programs that judge
# themselves (tests/train.bend, dense.bend, decode-dense.bend,
# prefill-dense.bend) the checks run directly.  Every def is prefixed
# `chk.`.
#
#   suite            the unit tests of this directory, run from it (agent.bend
#                    compiled, weights/code32k.bpe beside it), each output
#                    against what the test must print
#   train-run TRAINER CORPUS
#                    30 steps of tiny-v3 on the tree trainer (bend-train): the
#                    validation loss falls by more than 0.3, and the checkpoint
#                    is BTC1
#   dense-run TRAINER CORPUS FROZEN GOLDENS
#                    the same on the dense trainer (bend-train-dense); a
#                    validation set smaller than a micro-batch scores above 0;
#                    six steps of small4-v3 on FROZEN with AdamW and with Muon
#                    give checkpoints whose `sha256sum` is GOLDENS byte for byte
#                    (bend/tests/dense-identity.sh wrote it; 2026-10-15: unwired,
#                    `bend-ops dense-identity` writes it)
#   bulk-cpu SRC     the CPU bulk ops' outputs byte for byte: SRC/gpu/GemmConf
#                    and EinsumConf on the JS lane (Bulk.bend's definitions)
#                    against BEND_FT=loop on 1 thread the same F32s (`same-f32`),
#                    BEND_FT=loop and the default on 8 the same bytes;
#                    SRC/tests/bulk-cpu as the definitions (`ref`), on
#                    BEND_FT=loop, BEND_FT=c and 1, 8 and 16 threads
#   same A B         the files A and B byte for byte (cmp's verdict)
#   same-f32 A B     the files A and B byte for byte but their numbers, which
#                    must read to the same F32 (the nearest, ties to even)
#
# A number a program prints is read as awk read it: the decimal to the
# nearest double (CorpusV2/Steps.bend's StF, exact), compared as doubles.

# Laws -------------------------------------------------------------------------

type ChkLaw is Data:
  ChkLaw{ok: Bool, what: String}

def chk.laws.say(ls: List<&2, ChkLaw>, +bad: Nat) -> IO(Nat):
  match ls:
    case Nil{}:
      IO.pure(Nat, bad)
    case ChkLaw{+ok, what} <> more:
      do IO<Nat>:
        IO.print(Bool.pick(String, ok, "ok ", "FAIL ") ++ what)
        chk.laws.say(more, Nat.add(bad, Bool.pick(Nat, ok, 0n, 1n)))

def chk.verdict.if(+name: String, +bad: Nat, +n: Nat, zero: Bool) -> IO(Unit):
  match zero:
    case True{}:
      IO.print("ok " ++ name ++ ": all " ++ Nat.show(n) ++ " laws hold")
    case False{}:
      IO.die(Unit, 1, name ++ ": " ++ Nat.show(bad) ++ " of " ++ Nat.show(n) ++ " laws failed")

# every law said; the exit status is 1 when one failed
def chk.verdict(+name: String, +ls: List<&2, ChkLaw>) -> IO(Unit):
  do IO<Unit>:
    +bad : Nat <- chk.laws.say(ls, 0n)
    chk.verdict.if(name, bad, List.length(&2, ChkLaw, ls), Nat.is_eq(bad, 0n))

# Processes --------------------------------------------------------------------

# a run's exit status, stdout and stderr (apart, unlike Sys.run)
type ChkRun is Data:
  ChkRun{status: U32, out: String, err: String}

def chk.st(+r: ChkRun) -> U32:
  match r:
    case ChkRun{s, o, e}:
      s

def chk.out(+r: ChkRun) -> String:
  match r:
    case ChkRun{s, o, e}:
      o

def chk.err(+r: ChkRun) -> String:
  match r:
    case ChkRun{s, o, e}:
      e

# what a run may print (stdout and stderr together), and how long it may take
def chk.cap() -> U32:
  268435456

def chk.ms() -> U32:
  86400000

def chk.got(+what: String, r: Result<&1, &1, U32 & String, U32 & (String & String)>) -> IO(ChkRun):
  match r:
    case Done{(code, (out, err))}:
      IO.pure(ChkRun, ChkRun{code, out, err})
    case Fail{(code, msg)}:
      IO.die(ChkRun, 1, what ++ " did not run (error " ++ U32.show(code) ++ "): " ++ msg)

# PROG ARGS with ENV (K=V each) added to the environment, from this directory
def chk.run(+what: String, env: List<String>, prog: String, args: List<String>) -> IO(ChkRun):
  do IO<ChkRun>:
    r : Result<&1, &1, U32 & String, U32 & (String & String)> <- Process.run("env", List.append(&1, String, env, prog <> args), "", chk.cap(), chk.ms())
    chk.got(what, r)

# the same with stdout into the file `to` (an output too big to hold as
# text): `sh -c 'exec "$@" > "$0"' TO env ENV PROG ARGS`, a redirect only
def chk.run.to(+what: String, to: String, env: List<String>, prog: String, args: List<String>) -> IO(ChkRun):
  do IO<ChkRun>:
    r : Result<&1, &1, U32 & String, U32 & (String & String)> <-
      Process.run("sh", List.append(&1, String, ["-c", "exec \"$@\" > \"$0\"", to, "env"], List.append(&1, String, env, prog <> args)),
        "", chk.cap(), chk.ms())
    chk.got(what, r)

# what a run printed, into the check's log
def chk.show(+r: ChkRun) -> IO(Unit):
  do IO<Unit>:
    IO.write(chk.out(r))
    IO.write(chk.err(r))

def chk.must.if(ok: Bool, +what: String, +r: ChkRun) -> IO(Unit):
  match ok:
    case True{}:
      IO.pure(Unit, Unit{})
    case False{}:
      IO.die(Unit, 1, what ++ " failed (exit " ++ U32.show(chk.st(r)) ++ ")")

# a run that must exit 0, or the check stops
def chk.must(+what: String, +r: ChkRun) -> IO(Unit):
  chk.must.if(U32.is_eq(chk.st(r), 0), what, r)

# Text -------------------------------------------------------------------------

def chk.nil(+xs: List<&2, U32>) -> Bool:
  match xs:
    case Nil{}:
      True{}
    case h <> t:
      False{}

# lines, each followed by its newline (what printf '%s\n' LINE... prints)
def chk.unlines(xs: List<&2, String>) -> List<&2, U32>:
  match xs:
    case Nil{}:
      Nil{}
    case x <> t:
      S.append(S.b(x), 10 <> chk.unlines(t))

def chk.oks(xs: List<&2, String>) -> List<&2, String>:
  match xs:
    case Nil{}:
      Nil{}
    case x <> t:
      ("ok " ++ x) <> chk.oks(t)

# how many lines start with p
def chk.count.prefix(ls: List<&2, List<&2, U32>>, +p: List<&2, U32>) -> Nat:
  match ls:
    case Nil{}:
      0n
    case l <> t:
      Nat.add(Bool.pick(Nat, S.prefix(l, p), 1n, 0n), chk.count.prefix(t, p))

# does every line start with p
def chk.all.prefix(ls: List<&2, List<&2, U32>>, +p: List<&2, U32>) -> Bool:
  match ls:
    case Nil{}:
      True{}
    case l <> t:
      Bool.and(S.prefix(l, p), chk.all.prefix(t, p))

# does some line hold p
def chk.any.infix(ls: List<&2, List<&2, U32>>, +p: List<&2, U32>) -> Bool:
  match ls:
    case Nil{}:
      False{}
    case l <> t:
      Bool.or(S.infix(l, p), chk.any.infix(t, p))

# Numbers as awk reads them ----------------------------------------------------

def chk.col.put(hit: Bool, m: Maybe<&2, List<&2, U32>>, rest: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  match hit m:
    case True{} Some{v}:
      v <> rest
    case True{} None{}:
      Nil{} <> rest
    case False{} _:
      rest

# field i (from 0) of every line holding pat: awk's /pat/ { v[++n] = $(i+1) }
# (a missing field is an empty one, which no number reads)
def chk.col(ls: List<&2, List<&2, U32>>, +pat: List<&2, U32>, +i: Nat) -> List<&2, List<&2, U32>>:
  match ls:
    case Nil{}:
      Nil{}
    case +l <> more:
      chk.col.put(S.infix(l, pat), St.st.nth(St.st.words(l), i), chk.col(more, pat, i))

def chk.kv.put(hit: Bool, v: List<&2, U32>, rest: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  match hit:
    case True{}:
      v <> rest
    case False{}:
      rest

def chk.kv.fields(fs: List<&2, List<&2, U32>>, +key: List<&2, U32>, rest: List<&2, List<&2, U32>>) -> List<&2, List<&2, U32>>:
  match fs:
    case Nil{}:
      rest
    case +f <> more:
      chk.kv.put(S.prefix(f, key), List.drop(&2, U32, f, S.len(key)), chk.kv.fields(more, key, rest))

# the value of every field `key...` on every line, in order: the dense
# trainer's `validation_loss=X`
def chk.kv(ls: List<&2, List<&2, U32>>, +key: List<&2, U32>) -> List<&2, List<&2, U32>>:
  match ls:
    case Nil{}:
      Nil{}
    case l <> more:
      chk.kv.fields(St.st.words(l), key, chk.kv(more, key))

# the values read as doubles; ok is whether every one was a number
type ChkNums is Data:
  ChkNums{ok: Bool, vs: List<&2, St.StF>}

def chk.nums.put(m: Maybe<&2, St.StF>, r: ChkNums) -> ChkNums:
  match m r:
    case Some{v} ChkNums{ok, vs}:
      ChkNums{ok, v <> vs}
    case None{} ChkNums{ok, vs}:
      ChkNums{False{}, vs}

def chk.nums(xs: List<&2, List<&2, U32>>) -> ChkNums:
  match xs:
    case Nil{}:
      ChkNums{True{}, Nil{}}
    case +x <> more:
      chk.nums.put(St.st.f.read(x), chk.nums(more))

def chk.f(+s: String) -> St.StF:
  Maybe.default(&2, St.StF, St.st.f.read(S.b(s)), St.st.f.zero())

def chk.last(xs: List<&2, St.StF>, d: St.StF) -> St.StF:
  match xs:
    case Nil{}:
      d
    case x <> t:
      chk.last(t, x)

def chk.fell.at(vs: List<&2, St.StF>) -> Bool:
  match vs:
    case Nil{}:
      False{}
    case +first <> rest:
      Cmp.is_lt(St.st.f.cmp(chk.last(rest, first), St.st.f.sub(first, chk.f("0.3"))))

# at least two values, and the last below the first less 0.3 (awk:
# n >= 2 && v[n] < v[1] - 0.3)
def chk.fell(+n: ChkNums) -> Bool:
  match n:
    case ChkNums{ok, +vs}:
      Bool.and(Bool.and(ok, Nat.is_le(2n, List.length(&2, St.StF, vs))), chk.fell.at(vs))

def chk.pos(vs: List<&2, St.StF>) -> Bool:
  match vs:
    case Nil{}:
      True{}
    case +v <> t:
      Bool.and(Cmp.is_gt(St.st.f.cmp(v, St.st.f.zero())), chk.pos(t))

# at least one value, and every one above 0
def chk.scored(+n: ChkNums) -> Bool:
  match n:
    case ChkNums{ok, +vs}:
      Bool.and(Bool.and(ok, Nat.is_le(1n, List.length(&2, St.StF, vs))), chk.pos(vs))

def chk.vals(+xs: List<&2, List<&2, U32>>) -> String:
  "(" ++ Nat.show(List.length(&2, List<&2, U32>, xs)) ++ " values: " ++ S.str(S.join(xs, 32)) ++ ")"

# a file's first line without its newline (`head -1`); nothing when the file
# cannot be opened
def chk.head.got(r: File & Result<&1, &1, U32 & String, List<&2, U32>>) -> IO(List<&2, U32>):
  (f, x) = r
  do IO<List<&2, U32>>:
    File.close(f)
    +xs : List<&2, U32> <- IO.pass(List<&2, U32>, x)
    return S.lines.first(xs)

def chk.head.opened(r: Result<&1, &1, U32 & String, File>) -> IO(List<&2, U32>):
  match r:
    case Fail{e}:
      IO.pure(List<&2, U32>, Nil{})
    case Done{f}:
      IO.bind(File & Result<&1, &1, U32 & String, List<&2, U32>>, List<&2, U32>, File.read_bytes(f, 4096), chk.head.got)

def chk.head(path: String) -> IO(List<&2, U32>):
  do IO<List<&2, U32>>:
    r : Result<&1, &1, U32 & String, File> <- File.open(path, "r")
    chk.head.opened(r)

def chk.btc1(+path: String, +h: List<&2, U32>) -> ChkLaw:
  ChkLaw{S.eq(h, S.b("BTC1")), path ++ "'s first line is BTC1" ++ Bool.pick(String, S.eq(h, S.b("BTC1")), "", " (it is `" ++ S.str(h) ++ "`)")}

# Two files byte for byte --------------------------------------------------------
#
# Each side a buffer read a chunk at a time; the common prefix of the two
# buffers is dropped while it agrees, and an emptied buffer refilled.  A
# buffer still empty after its refill is the end of its file.

def chk.chunk() -> U32:
  1048576

type ChkSd is Type:
  ChkSd{f: File, buf: List<&2, U32>, eof: Bool}

def chk.sd.got(r: File & Result<&1, &1, U32 & String, List<&2, U32>>) -> IO(ChkSd):
  (g, x) = r
  do IO<ChkSd>:
    +xs : List<&2, U32> <- IO.pass(List<&2, U32>, x)
    return ChkSd{g, xs, chk.nil(xs)}

def chk.sd.fill.if(f: File, buf: List<&2, U32>, eof: Bool, need: Bool) -> IO(ChkSd):
  match need:
    case True{}:
      IO.bind(File & Result<&1, &1, U32 & String, List<&2, U32>>, ChkSd, File.read_bytes(f, chk.chunk()), chk.sd.got)
    case False{}:
      IO.pure(ChkSd, ChkSd{f, buf, eof})

def chk.sd.fill(s: ChkSd) -> IO(ChkSd):
  match s:
    case ChkSd{f, +buf, +eof}:
      chk.sd.fill.if(f, buf, eof, Bool.and(chk.nil(buf), Bool.not(eof)))

# what is left of each list after their agreeing prefix, its length, and
# whether no byte differed
type ChkDr is Data:
  ChkDr{a: List<&2, U32>, b: List<&2, U32>, n: Nat, same: Bool}

def chk.heq(+xs: List<&2, U32>, +ys: List<&2, U32>) -> Bool:
  match xs ys:
    case x <> xt y <> yt:
      U32.is_eq(x, y)
    case _ _:
      True{}

def chk.drop(xs: List<&2, U32>, ys: List<&2, U32>, +n: Nat, eq: Bool) -> ChkDr:
  match xs ys eq:
    case x <> +xt y <> +yt True{}:
      chk.drop(xt, yt, 1n+n, chk.heq(xt, yt))
    case x <> xt y <> yt False{}:
      ChkDr{x <> xt, y <> yt, n, False{}}
    case Nil{} r _:
      ChkDr{Nil{}, r, n, True{}}
    case r Nil{} _:
      ChkDr{r, Nil{}, n, True{}}

# the comparison so far: both sides, bytes agreed, whether to read on, and
# whether they are still the same
type ChkCs is Type:
  ChkCs{a: ChkSd, b: ChkSd, off: Nat, more: Bool, same: Bool}

def chk.cs.dr(+off: Nat, fa: File, fb: File, ea: Bool, eb: Bool, na: Bool, nb: Bool, d: ChkDr) -> ChkCs:
  match na nb d:
    case True{} True{} ChkDr{ra, rb, n, s}:
      ChkCs{ChkSd{fa, ra, ea}, ChkSd{fb, rb, eb}, off, False{}, True{}}
    case True{} False{} ChkDr{ra, rb, n, s}:
      ChkCs{ChkSd{fa, ra, ea}, ChkSd{fb, rb, eb}, off, False{}, False{}}
    case False{} True{} ChkDr{ra, rb, n, s}:
      ChkCs{ChkSd{fa, ra, ea}, ChkSd{fb, rb, eb}, off, False{}, False{}}
    case False{} False{} ChkDr{ra, rb, n, +s}:
      ChkCs{ChkSd{fa, ra, ea}, ChkSd{fb, rb, eb}, Nat.add(off, n), s, s}

def chk.cs.at(+off: Nat, a: ChkSd, b: ChkSd) -> ChkCs:
  match a b:
    case ChkSd{fa, +xa, ea} ChkSd{fb, +xb, eb}:
      chk.cs.dr(off, fa, fb, ea, eb, chk.nil(xa), chk.nil(xb), chk.drop(xa, xb, 0n, chk.heq(xa, xb)))

def chk.cs.step(+off: Nat, a: ChkSd, b: ChkSd) -> IO(ChkCs):
  do IO<ChkCs>:
    a2 : ChkSd <- chk.sd.fill(a)
    b2 : ChkSd <- chk.sd.fill(b)
    return chk.cs.at(off, a2, b2)

# every step reads at least one chunk: a file's size is a U32
def chk.cs.go(fuel: Nat, cs: ChkCs) -> IO(ChkCs):
  match fuel cs:
    case 1n+p ChkCs{a, b, off, True{}, s}:
      IO.bind(ChkCs, ChkCs, chk.cs.step(off, a, b), chk.cs.go(p))
    case _ ChkCs{a, b, off, False{}, s}:
      IO.pure(ChkCs, ChkCs{a, b, off, False{}, s})
    case 0n ChkCs{a, b, off, True{}, s}:
      IO.pure(ChkCs, ChkCs{a, b, off, False{}, False{}})

# the verdict, and where it failed: a side with nothing left had ended (cmp's
# EOF), else the first byte left differs (offsets count from 0)
def chk.cs.fin(+what: String, cs: ChkCs) -> IO(ChkLaw):
  match cs:
    case ChkCs{ChkSd{fa, +ra, ea}, ChkSd{fb, +rb, eb}, +off, m, +s}:
      do IO<ChkLaw>:
        File.close(fa)
        File.close(fb)
        return ChkLaw{s, what ++ Bool.pick(String, s, "", Bool.pick(String, Bool.or(chk.nil(ra), chk.nil(rb)),
          " (one ends after " ++ Nat.show(off) ++ " bytes, the other goes on)", " (they differ at byte offset " ++ Nat.show(off) ++ ")"))}

# do the files a and b hold the same bytes (`cmp a b`)
def chk.same(+a: String, +b: String) -> IO(ChkLaw):
  do IO<ChkLaw>:
    fa : File <- IO.try(File, File.open(a, "r"))
    fb : File <- IO.try(File, File.open(b, "r"))
    cs : ChkCs <- chk.cs.go(U32.to_nat(10000), ChkCs{ChkSd{fa, Nil{}, False{}}, ChkSd{fb, Nil{}, False{}}, 0n, True{}, True{}})
    chk.cs.fin(a ++ " and " ++ b ++ " are the same bytes", cs)

# F32 values -------------------------------------------------------------------
#
# The JS lane and the C build print an F32 each in its own way: at an exact
# halfway decimal (GemmConf's big-tn-ld, -521/256 = -2.03515625, since
# e7c8bac) JS writes -2.0351563 and C -2.0351562, and both read back as that
# F32.  So the JS lane against the C build compares numbers as F32 values (the
# user, 2026-11-29: "Have the check compare the F32 values, so strings that
# read back to the same bits count as equal"): a run of number bytes on each
# side is the same text, or both read to the same F32, the decimal rounded to
# the nearest (ties to even) exactly, with St.StF's bignums as St.st.f.read
# rounds to a double; every other byte must be the same.  A number outside the
# normal F32s (subnormal, too large) or not a number reads to nothing: it must
# be the same text.

# a byte of a number: a digit, a sign, a point or an exponent
def chk.numch(+c: U32) -> Bool:
  Bool.or(Bool.and(U32.is_ge(c, 48), U32.is_le(c, 57)), Bool.or(U32.is_eq(c, 45), Bool.or(U32.is_eq(c, 43),
    Bool.or(U32.is_eq(c, 46), Bool.or(U32.is_eq(c, 101), U32.is_eq(c, 69))))))

def chk.numch.head(+xs: List<&2, U32>) -> Bool:
  match xs:
    case Nil{}:
      False{}
    case +h <> t:
      chk.numch(h)

# the leading number bytes and the rest
def chk.numrun.go(xs: List<&2, U32>, at: Bool) -> St.StJs:
  match xs at:
    case h <> +t True{}:
      St.st.js.put(h, chk.numrun.go(t, chk.numch.head(t)))
    case r _:
      St.StJs{Nil{}, r}

def chk.numrun(+xs: List<&2, U32>) -> St.StJs:
  chk.numrun.go(xs, chk.numch.head(xs))

def chk.bit.head(xs: List<&2, U32>) -> U32:
  match xs:
    case Nil{}:
      0
    case h <> t:
      h

# bit i of a bignum (least significant first)
def chk.bit.at(xs: List<&2, U32>, +i: Nat) -> U32:
  chk.bit.head(List.drop(&2, U32, xs, i))

# a mantissa m (24 bits) and exponent e (m * 2^(e - bias)) is a normal F32:
# its top bit, at e - bias + 23, from -126 to 127
def chk.f32.normal(+x: St.StF, zero: Bool) -> Maybe<&2, St.StF>:
  match zero:
    case True{}:
      Some{x}
    case False{}:
      +top = Nat.add(St.st.f.e(x), 23n)
      Bool.pick(Maybe<&2, St.StF>, Bool.and(Nat.is_le(Nat.sub(St.st.f.bias(), 126n), top), Nat.is_le(top, Nat.add(St.st.f.bias(), 127n))), Some{x}, None{})

# St.st.f.round.q to 24 bits: q has at least 26, the bit under the 24 kept
# decides, the rest and the remainder break a tie, a tie goes to the even
# mantissa
def chk.f32.round.q(neg: Bool, +q: List<&2, U32>, exact: Bool, +e: Nat, +s: Nat, zero: Bool) -> Maybe<&2, St.StF>:
  match zero:
    case True{}:
      Some{St.StF{neg, Nil{}, St.st.f.bias()}}
    case False{}:
      +x = Nat.sub(S.len(q), 24n)
      +mant = List.drop(&2, U32, q, x)
      +top = chk.bit.at(q, Nat.sub(x, 1n))
      +below = Bool.and(St.st.bn.is.zero(List.take(&2, U32, q, Nat.sub(x, 1n))), exact)
      +up = Bool.and(U32.is_eq(top, 1), Bool.or(Bool.not(below), U32.is_eq(chk.bit.head(mant), 1)))
      +m2 = St.st.bn.norm(Bool.pick(List<&2, U32>, up, St.st.bn.add(mant, [1]), mant))
      +over = Nat.is_eq(S.len(m2), 25n)
      chk.f32.normal(St.StF{neg, Bool.pick(List<&2, U32>, over, List.drop(&2, U32, m2, 1n), m2), Nat.sub(Nat.add(Nat.add(e, x), St.st.b2n(over)), s)}, False{})

# the F32 nearest num / den * 2^(e - bias), ties to even (den not zero), when
# it is a normal F32 or zero: St.st.f.round's quotient, to at least 26 bits
def chk.f32.round(neg: Bool, +num: List<&2, U32>, +den: List<&2, U32>, +e: Nat) -> Maybe<&2, St.StF>:
  +n = St.st.bn.norm(num)
  +d = St.st.bn.norm(den)
  +s = Nat.sub(Nat.add(26n, S.len(d)), S.len(n))
  +qr = St.st.bn.divmod(St.st.bn.shl(n, s), d)
  chk.f32.round.q(neg, St.st.bn.norm(St.st.bn.fst(qr)), St.st.bn.is.zero(St.st.bn.snd(qr)), e, s, St.st.bn.is.zero(n))

# St.st.f.make, to an F32
def chk.f32.make(+neg: Bool, +d1: List<&2, U32>, +d2: List<&2, U32>, ex: St.StEx) -> Maybe<&2, St.StF>:
  match ex:
    case St.StEx{ok, +en, +ds}:
      +any = Nat.is_ne(Nat.add(S.len(d1), S.len(d2)), 0n)
      +e = St.st.dec.nat(ds)
      +fr = S.len(d2)
      +p = Bool.pick(Nat, en, 0n, e)
      +q = Bool.pick(Nat, en, Nat.add(e, fr), fr)
      +dm = St.st.bn.dec(List.append(&2, U32, d1, d2), Nil{})
      +v = Bool.pick(Maybe<&2, St.StF>, Nat.is_le(q, p), chk.f32.round(neg, St.st.bn.mul(dm, St.st.bn.pow10(Nat.sub(p, q))), [1], St.st.f.bias()),
        chk.f32.round(neg, dm, St.st.bn.pow10(Nat.sub(q, p)), St.st.f.bias()))
      Bool.pick(Maybe<&2, St.StF>, Bool.and(ok, any), v, None{})

def chk.f32.read.int(+neg: Bool, a: St.StJs) -> Maybe<&2, St.StF>:
  match a:
    case St.StJs{+d1, +r1}:
      +b = St.st.f.frac.of(r1, S.head.is(r1, 46))
      +r2 = St.st.js.rest(b)
      chk.f32.make(neg, d1, St.st.js.tok(b), St.st.f.exp.of(r2, Bool.or(S.head.is(r2, 101), S.head.is(r2, 69))))

# a decimal (a sign, digits with a point, an exponent) to the nearest F32,
# ties to even, when that is a normal F32 or zero
def chk.f32.read(+t: List<&2, U32>) -> Maybe<&2, St.StF>:
  +neg = S.head.is(t, 45)
  chk.f32.read.int(neg, St.st.span(Bool.pick(List<&2, U32>, Bool.or(neg, S.head.is(t, 43)), List.drop(&2, U32, t, 1n), t)))

# the same F32: the sign (-0 is not 0), the exponent and the mantissa
def chk.f32.same(+x: St.StF, +y: St.StF) -> Bool:
  Bool.and(Bool.not(Bool.xor(St.st.f.neg(x), St.st.f.neg(y))),
    Bool.and(Nat.is_eq(St.st.f.e(x), St.st.f.e(y)), Cmp.is_eq(St.st.bn.cmp(St.st.f.m(x), St.st.f.m(y)))))

def chk.f32.both(a: Maybe<&2, St.StF>, b: Maybe<&2, St.StF>) -> Bool:
  match a b:
    case Some{x} Some{y}:
      chk.f32.same(x, y)
    case _ _:
      False{}

# two runs of number bytes: the same text, or else the same F32 (read only
# when the texts differ)
def chk.num.eq.if(+ta: List<&2, U32>, +tb: List<&2, U32>, same: Bool) -> Bool:
  match same:
    case True{}:
      True{}
    case False{}:
      chk.f32.both(chk.f32.read(ta), chk.f32.read(tb))

# the walk: what is left of each side, the bytes of a agreed, whether to go
# on, whether all agreed, and the two numbers that differed (empty when
# another byte did, or a side ended)
type ChkFw is Data:
  ChkFw{xs: List<&2, U32>, ys: List<&2, U32>, off: Nat, more: Bool, same: Bool, ta: List<&2, U32>, tb: List<&2, U32>}

def chk.fw.tok(+ta: List<&2, U32>, +tb: List<&2, U32>, ra: List<&2, U32>, rb: List<&2, U32>, +off: Nat, eq: Bool) -> ChkFw:
  match eq:
    case True{}:
      ChkFw{ra, rb, Nat.add(off, S.len(ta)), True{}, True{}, Nil{}, Nil{}}
    case False{}:
      ChkFw{Nil{}, Nil{}, off, False{}, False{}, ta, tb}

def chk.fw.num(a: St.StJs, b: St.StJs, +off: Nat) -> ChkFw:
  match a b:
    case St.StJs{+ta, ra} St.StJs{+tb, rb}:
      chk.fw.tok(ta, tb, ra, rb, off, chk.num.eq.if(ta, tb, S.eq(ta, tb)))

def chk.fw.byte(xs: List<&2, U32>, ys: List<&2, U32>, +off: Nat, eq: Bool) -> ChkFw:
  match eq:
    case True{}:
      ChkFw{List.tail(&2, U32, xs), List.tail(&2, U32, ys), Nat.add(off, 1n), True{}, True{}, Nil{}, Nil{}}
    case False{}:
      ChkFw{Nil{}, Nil{}, off, False{}, False{}, Nil{}, Nil{}}

# both sides go on: two numbers, or else one byte each
def chk.fw.both(+xs: List<&2, U32>, +ys: List<&2, U32>, +off: Nat, num: Bool) -> ChkFw:
  match num:
    case True{}:
      chk.fw.num(chk.numrun(xs), chk.numrun(ys), off)
    case False{}:
      chk.fw.byte(xs, ys, off, chk.heq(xs, ys))

def chk.fw.at(+xs: List<&2, U32>, +ys: List<&2, U32>, +off: Nat, ea: Bool, eb: Bool) -> ChkFw:
  match ea eb:
    case True{} True{}:
      ChkFw{Nil{}, Nil{}, off, False{}, True{}, Nil{}, Nil{}}
    case False{} False{}:
      chk.fw.both(xs, ys, off, Bool.and(chk.numch.head(xs), chk.numch.head(ys)))
    case _ _:
      ChkFw{Nil{}, Nil{}, off, False{}, False{}, Nil{}, Nil{}}

# one step: both sides ended, or a byte or a number each
def chk.fw.step(+xs: List<&2, U32>, +ys: List<&2, U32>, +off: Nat) -> ChkFw:
  chk.fw.at(xs, ys, off, chk.nil(xs), chk.nil(ys))

# every step takes at least one byte of a: a's length plus one is fuel enough
def chk.fw.go(fuel: Nat, w: ChkFw) -> ChkFw:
  match fuel w:
    case 1n+p ChkFw{+xs, +ys, +off, True{}, s, ta, tb}:
      chk.fw.go(p, chk.fw.step(xs, ys, off))
    case _ ChkFw{xs, ys, off, False{}, s, ta, tb}:
      ChkFw{xs, ys, off, False{}, s, ta, tb}
    case 0n ChkFw{xs, ys, off, True{}, s, ta, tb}:
      ChkFw{xs, ys, off, False{}, False{}, ta, tb}

def chk.fw.toks(+ta: List<&2, U32>, +tb: List<&2, U32>) -> String:
  Bool.pick(String, Bool.and(chk.nil(ta), chk.nil(tb)), "", ": `" ++ S.str(ta) ++ "` against `" ++ S.str(tb) ++ "`")

def chk.fw.law(+what: String, w: ChkFw) -> ChkLaw:
  match w:
    case ChkFw{xs, ys, +off, more, +s, +ta, +tb}:
      ChkLaw{s, what ++ Bool.pick(String, s, "", " (they part at byte offset " ++ Nat.show(off) ++ chk.fw.toks(ta, tb) ++ ")")}

# a list's length by a tail call (List.length is not one: on the JS lane,
# `bend FILE`, its stack ends near 50,000 bytes)
def chk.count(xs: List<&2, U32>, +n: Nat) -> Nat:
  match xs:
    case Nil{}:
      n
    case h <> t:
      chk.count(t, 1n+n)

def chk.fw.read(+what: String, ma: Maybe<&2, List<&2, U32>>, mb: Maybe<&2, List<&2, U32>>) -> ChkLaw:
  match ma mb:
    case Some{+xs} Some{ys}:
      chk.fw.law(what, chk.fw.go(chk.count(xs, 1n), ChkFw{xs, ys, 0n, True{}, True{}, Nil{}, Nil{}}))
    case _ _:
      ChkLaw{False{}, what ++ " (a file cannot be read)"}

# a whole file, as Sys.slurp reads it but for List.length (see chk.count): the
# handle, the bytes so far reversed, and whether to read on
type ChkSl is Type:
  ChkSl{f: File, acc: List<&2, U32>, more: Bool}

def chk.sl.res(g: File, x: Result<&1, &1, U32 & String, List<&2, U32>>, acc: List<&2, U32>) -> IO(ChkSl):
  match x:
    case Fail{(c, m)}:
      do IO<ChkSl>:
        File.close(g)
        IO.die(ChkSl, 1, "a read failed: " ++ m)
    case Done{+xs}:
      IO.pure(ChkSl, ChkSl{g, List.reverse.go(&2, U32, xs, acc), Bool.not(chk.nil(xs))})

def chk.sl.got(acc: List<&2, U32>, r: File & Result<&1, &1, U32 & String, List<&2, U32>>) -> IO(ChkSl):
  (g, x) = r
  chk.sl.res(g, x, acc)

def chk.sl.step(s: ChkSl) -> IO(ChkSl):
  match s:
    case ChkSl{f, acc, m}:
      do IO<ChkSl>:
        r : File & Result<&1, &1, U32 & String, List<&2, U32>> <- File.read_bytes(f, chk.chunk())
        chk.sl.got(acc, r)

# every step reads a chunk (or ends): a file's size is a U32
def chk.sl.go(fuel: Nat, s: ChkSl) -> IO(List<&2, U32>):
  match fuel s:
    case 1n+p ChkSl{f, acc, True{}}:
      IO.bind(ChkSl, List<&2, U32>, chk.sl.step(ChkSl{f, acc, True{}}), chk.sl.go(p))
    case _ ChkSl{f, acc, False{}}:
      do IO<List<&2, U32>>:
        File.close(f)
        return List.reverse(&2, U32, acc)
    case 0n ChkSl{f, acc, True{}}:
      do IO<List<&2, U32>>:
        File.close(f)
        IO.die(List<&2, U32>, 1, "a file past the 4 GiB a whole read allows")

def chk.sl.opened(r: Result<&1, &1, U32 & String, File>) -> IO(Maybe<&2, List<&2, U32>>):
  match r:
    case Fail{e}:
      IO.pure(Maybe<&2, List<&2, U32>>, None{})
    case Done{f}:
      do IO<Maybe<&2, List<&2, U32>>>:
        xs : List<&2, U32> <- chk.sl.go(4097n, ChkSl{f, Nil{}, True{}})
        return Some{xs}

# a whole file: None when it cannot be opened
def chk.slurp(path: String) -> IO(Maybe<&2, List<&2, U32>>):
  do IO<Maybe<&2, List<&2, U32>>>:
    r : Result<&1, &1, U32 & String, File> <- File.open(path, "r")
    chk.sl.opened(r)

# do the files a and b hold the same bytes, a number either side prints the
# same F32
def chk.same.f32(+a: String, +b: String) -> IO(ChkLaw):
  do IO<ChkLaw>:
    ma : Maybe<&2, List<&2, U32>> <- chk.slurp(a)
    mb : Maybe<&2, List<&2, U32>> <- chk.slurp(b)
    return chk.fw.read(a ++ " and " ++ b ++ " are the same bytes, their numbers the same F32s", ma, mb)

# suite ------------------------------------------------------------------------
#
# What a unit test must print (its stdout; it must exit 0 too):
#   RExact   exactly these lines
#   ROks     only `ok ` lines, n of them
#   RLayout  n `ok ` lines and no line holding MISMATCH
#   RHead    these first lines, and a line starting with `also`

type ChkRule is Data:
  RExact{want: List<&2, String>}
  ROks{n: Nat}
  RLayout{n: Nat}
  RHead{want: List<&2, String>, also: String}

# a test: its file, whether it runs compiled, its rule
type ChkTest is Data:
  ChkTest{file: String, bin: Bool, rule: ChkRule}

def chk.tests() -> List<&2, ChkTest>:
  [ChkTest{"sha.bend", False{}, RExact{["e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
     "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
     "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"]}},
   ChkTest{"num.bend", False{}, RExact{["236d88fe5618cf00", "9bde02468acf1357", "0000000048d159e2", "0000000000000001", "ffffffffffffffff", "1.5"]}},
   # the exact store size (Nat) equals Lay.of's U32 total wherever U32
   # cannot wrap
   ChkTest{"layout.bend", False{}, RLayout{52n}},
   # the unit extractor: unit counts per language, and every unit rebuilds
   # its file byte for byte; the Term turn's indentation
   ChkTest{"units.bend", False{}, RExact{chk.oks(["term bend", "term haskell-instance", "term haskell", "term lean", "haskell 2", "agda 1", "lean 2", "bend 2", "nix 1", "lagda 1"])}},
   # the transcript renderer's format 2 (docs/CORPUS-V2.md): each shape's
   # turns, the direct shape byte for byte, every Term the original, a
   # unit's presentations distinct, Nix never direct
   ChkTest{"transcript.bend", False{}, RExact{chk.oks(["direct", "turns 0", "turns 1", "turns 2", "turns 3", "turns 4", "turns 5", "terms", "copies repo:x/A.hs#twice@1", "copies repo:x/a.nix#file@1"])}},
   # the renderer's format mugen (docs/MUGEN-SHAPE.md): the direct session
   # byte for byte (echoes as mugen's read, edit and shell answer), the
   # repair's read, edit, diff and reply, each shape's turns, old's count,
   # MUGEN_ONLY's shapes (2026-11-03)
   ChkTest{"mugen.bend", False{}, RExact{chk.oks(["other", "direct", "repair", "turns direct", "turns fill", "turns chain, direct", "turns chain, fill", "turns chain, repair", "a chain's tries change the body", "chain's edits and checks", "night", "night: a passing last Term that is not the original", "fix: miss", "fix: stale (and none from the direct ask after one try: its old text is still there)", "fix: give-up (and none from a repair: it would write the mutant back)", "turns fix: miss, direct", "turns fix: give-up, direct", "turns repair", "count", "only"])}},
   # agent-mugen, the loop's mugen in the mugen shape: each shape's read,
   # edit and grep echoes as the renderer's, mugen's refusals, the bend base
   # asks, when a file is done, the reference session, the loop's call on
   # `## echo` (2026-11-03)
   ChkTest{"agentmugen.bend", False{}, RExact{chk.oks(["ask", "clip", "echoes direct", "echoes fill", "echoes repair", "refuse", "names", "done", "ref", "call", "live"])}},
   # E5 reads ana's output as a transcript less ana's closing newline: a
   # passing last echo is solved (it never was before)
   ChkTest{"agent-eval.bend", False{}, RExact{chk.oks(["a passing last echo is solved", "read with the closing newline it is not (the bug)",
     "a failing echo then a stopped call is not", "one call answered", "one answered, the stopped one not"])}},
   # the corpus tools' libraries: processes and text (Sys), JSON strings as
   # jq decodes and writes them (Json), POSIX cksum
   ChkTest{"sys.bend", False{}, RExact{chk.oks(["run", "merge", "timeout", "cwd", "env", "stdin", "clean", "parent", "root", "chomp", "split", "replace", "nul", "slurp", "exists", "to", "feed", "from", "glob", "bytes"])}},
   ChkTest{"json.bend", False{}, RExact{chk.oks(["escapes", "space", "trailing", "bad-escape", "unpaired-high", "lone-low", "raw-tab", "unclosed", "quote", "doc", "doc-order", "doc-extra", "nonul", "line"])}},
   ChkTest{"cksum.bend", False{}, ROks{5n}},
   # the drivers' own rules: the mix's rounding and ids, the extractor's
   # UTF-8, license and holdout verdicts
   ChkTest{"mix.bend", False{}, ROks{12n}},
   ChkTest{"extract.bend", False{}, ROks{32n}},
   # the cleaner's MinHash: one word apart agrees in 90+ of 128
   ChkTest{"clean.bend", False{}, RExact{chk.oks(["near", "far", "self", "grams", "short", "key"])}},
   # legere: forward-backward and Viterbi equal the enumeration
   # (Legere/Spec.bend) in Nat and Bool, within 1e-4 in logp and maxp; the
   # cues' gold and mask; the sum over b of P(b | h) is 1; sections give the
   # lines back
   ChkTest{"legere.bend", False{}, RExact{chk.oks(["score", "bool", "marginals", "boundaries", "logp", "posteriors", "bposteriors", "viterbi", "cues", "ngram", "roundtrip"])}},
   # an episode as the loop writes it (Agent/Episode.bend): the log reads
   # back any bytes and refuses a cut record, the loop's newest-first fold
   # is the text in order, and the training grammar: a solved chain holds;
   # drift, an unsolved end, a call past the cap and a tool byte not read as
   # echo fail, each with its reason
   ChkTest{"episode.bend", False{}, RExact{chk.oks(["log roundtrip", "newest", "chain (ok)", "drift (drift)", "unsolved (unsolved)", "calls (calls)",
     "authors (authors)", "tries", "solved"])}},
   # ana's episodes (Agent/Spec.bend): each shape's roles, reading's round
   # trip, every call answered, weight 0 exactly on attempts, tries and
   # echoes, the loop's unfold, multi-turn chains (every rejected Term a
   # try), the reader before tries agreeing on every format-2 shape, the
   # mugen shape's turns (a call and its `## echo` line, the echo, the reply;
   # 2026-11-03), and a code32k window's weights, a mugen session in it
   # (compiled: the interpreter's stack is too small for the tokenizer's parse)
   ChkTest{"agent.bend", True{}, RHead{chk.oks(["direct", "repair", "term-to-type", "verify", "trap", "weights direct", "weights repair", "unfold",
     "chain", "chain-repair", "label drift", "tries weigh 0", "v1 direct", "v1 repair", "v1 term-to-type", "v1 verify", "v1 trap", "verdict",
     "mugen direct", "weights mugen direct", "mugen calls end with their echo line", "mugen chain", "weights mugen chain", "mugen stopped", "mugen lone echo"]), "ok window"}},
   # bend-ops' primitives (bend/Box): its parsers on run 3's files
   # (chain.log, the sha256 listings, a trainer's log) and on vastai's --raw
   # JSON, the lint's rules and flake bodies, st.f.floor, and the processes
   # (background, which, find, stat, sha256sum, markers); reads fixtures/ops
   ChkTest{"ops.bend", False{}, ROks{70n}},
   # collect's pure parts (bend/CorpusV2/Collect.bend): the config grammar,
   # the repo rules and excludes, the loader-verdict classes, notbase, growth
   # routing and the vault quarter; the hub (2026-10-16): its listing, the newest of a
   # name, PINS over the choice, plain paths, the manifest and its hash
   ChkTest{"collect.bend", False{}, ROks{69n}},
   # bend-box's and `bend-ops stage`'s readers (bend/Box/OnBox.bend,
   # Stage.bend) against fp.sh's awk, grep, sort, tail and sed on real logs
   # (gate.log, time.log, dmon.txt, a plan; reads fixtures/box)
   ChkTest{"box.bend", False{}, ROks{21n}},
   # the run recipes (bend/CorpusV2/{Keyed,S2,ActSet,Steady,Recipes}.bend,
   # bend/Box/{Drive,Evals}.bend): keyed-order against sha256sum's order,
   # s2's share and McNemar's p against awk's, NLR against run 3's lr= at
   # its boundary, the rest of a plan against awk's lines, REST_STEPS's cap and a
   # hot-started S1's NLR (run 4); s2's act directories gathered for real (2026-10-16:
   # one named twice gives its pairs then the same texts with /e2 after each id, no id
   # twice; named once, cat's bytes) (reads fixtures/box, fixtures/recipes)
   ChkTest{"recipes.bend", False{}, ROks{57n}},
   # bend-plan-windows' direct road: NUL pairs in bend-mix's rounds, FILLER_COPIES, the
   # holdout's files left out, a part written as it is read
   ChkTest{"planwin.bend", False{}, ROks{10n}},
   # bend-ops chain and watch (bend/Box/Chain.bend, Watch.bend): their
   # decisions on run 3's chain.log, s2.log and sha256 listings (the per-poll
   # line and the eval line byte for byte), follow, verify, HOLD, the watch's
   # due/silent/safe; bend-sim's ssh reading and the scenarios' event lines; from= (run 4:
   # its parse, the saves the prune keeps, what a start leaves to delete or to pull); the end
   # line (2026-11-03: nothing after it is read, the chain does not wait past it)
   ChkTest{"chain.bend", False{}, ROks{60n}},
   # the act round's pure parts (bend/Box/Act.bend, ActBox.bend, CorpusV2/AgentAct.bend,
   # bend-episode langs) against act-box.sh, agent-act.sh, s2-driver.sh and move.sh: PROCS
   # under a cgroup quota, the check's verdict on run 3's check.txt, the per-language table on
   # round 1's eplog head, setup's unit and tree rules, the frame and pair cuts, agent-act's
   # command lines; reads fixtures/act (compiled: the interpreter's stack is too small for the
   # eplog's parse)
   ChkTest{"act.bend", True{}, ROks{46n}},
   # the run drivers' pure parts (bend/Box/RunCfg, Unit, Guard, Handover, Move: Phase 4b)
   # against run 3's boot-guard.sh, s2-driver.sh and move.sh: the config, the systemd-run
   # line and its record, what the guard starts, the hand-over's counts, stage line and
   # stage.env checks on run 3's s2-driver.out, the move's save, push and STAGES rewrite on
   # run 3's files; run 4's plan-base wait and control line; the hand-over's end yes
   # (2026-11-03); reads fixtures/drive and fixtures/ops/chain.log
   ChkTest{"drive.bend", False{}, ROks{67n}},
   # bend-corpus-v2 unused (bend/CorpusV2/Unused.bend, run 4): a line's id as J.first.at reads it,
   # hex and twelve-digit numbers in sort's order, POOL=OUT... SEEN... arguments, and the whole tool
   # (spools, `LC_ALL=C sort`, the merge; two pools in one call) against the set difference on
   # small fixtures, in one process (PROCS 1: no bend-corpus-v2 to spawn here)
   ChkTest{"unused.bend", False{}, ROks{15n}},
   # bend-corpus-v2 mutate's operators (bend/CorpusV2/MutOps.bend, 2026-10-16): the tokens joined
   # are the text, each of the 13 operators gives exactly its mutants on three bodies and none
   # where it does not apply, every mutant differs from its body, a unit's tries (cap an
   # operator, each text once, the operators in turn, the k-th from the key's rotation)
   ChkTest{"mutops.bend", False{}, ROks{61n}},
   # bend-corpus-v2 mutate end to end (bend/CorpusV2/Mutate.bend), in one process with `bend`
   # and weights/code32k.bpe: the error kinds and the keep rule, then a unit set written here (a
   # unit that checks, a stale one, a Nix one, a held-out one): the selection, stale counted,
   # every transcript format 2's repair read back by Agent/Spec (User, Context, Type, Attempt,
   # its failing check, the Term, its pass), no operator twice, a second run the same bytes
   # (compiled: the tokenizer's parse; the tool prints its summary, so only the ok count is held)
   ChkTest{"mutate.bend", True{}, RLayout{23n}},
   # bend-corpus-v2 decl-new (bend/CorpusV2/Decl.bend, 2026-10-16): a unit's file, its file's text and its
   # declaration key (the pool's), the held=/seen= words; the tool on units written here, one a rule
   # (a v2 held-out repository and path, a held file's id, its text in another file, a listed key, a
   # held declaration, a seen one, a duplicate): OUT exactly the kept pairs, OUT.dropped, the stats; a
   # cap=PREFIX:N (every stride-th unit of a capped file, the first N), cap words, sel's spread
   ChkTest{"decl.bend", False{}, ROks{20n}},
   # bend-corpus-v2 trim-mutants (bend/CorpusV2/Trim.bend, 2026-11-03): at most K mutants a unit from
   # the start its id's cksum picks, wrapping; a unit with K or fewer byte for byte, K = 0, a short
   # record, the counts; the tool on three units: OUT, OUT.stats, a second run the same bytes (the
   # tool prints its summary, so only the ok count is held)
   ChkTest{"trim.bend", False{}, RLayout{12n}},
   # bend-corpus-v2 hist-drop (bend/CorpusV2/HistDrop.bend, 2026-11-04, the Python's bytes): a listed
   # unit's repairs and mutate's go, its first-time sessions stay, ALL=1 takes them too; the tool
   # on five sessions, twice
   ChkTest{"histdrop.bend", False{}, RLayout{9n}},
   # bend-corpus-v2 repair-mix (bend/CorpusV2/Ratio.bend, 2026-10-22, the user's rule: four times the
   # program correct from the start for each repair) and run 5's intake (bend/CorpusV2/Intake.bend):
   # units, tags and classes by the trainer's reader, a repair less its attempt is the direct
   # transcript, the budget slot (sha256sum's); the tool on real transcripts (fixtures/ratio): every
   # unit's first-time count >= ratio * its repairs and repairs <= cap, the least key kept, the drops
   # by reason, held-out units gone, copies and derived transcripts, key order, a second run the same
   # bytes, dry; cap=2, ratio=2, share=50, fill=repair; files-jsonl, raw-drop and port-fix (`bend` on
   # the PATH, weights/code32k.bpe); compiled (the interpreter's stack does not hold the reader)
   ChkTest{"ratio.bend", True{}, ROks{57n}},
   # bend-lean-statement (bend/LeanStatement.bend, 2026-11-03): where a statement stops, a direct session cut
   # inside it against one that is not, the tool on sessions written here; compiled (the reader)
   ChkTest{"leanstatement.bend", True{}, ROks{27n}},
   # bend-corpus-v2 port's renames (bend/CorpusV2/PortOps.bend, 2026-10-16): declarations and the
   # header as the loader reads them, import paths through a sibling link, fresh names; the own,
   # alias and binder renames on modules written here (strings and comments untouched, an importer
   # following its module, Base's own dotted name kept); the seg join; failures read back; an error's
   # line; a repair transcript read back by Agent/Spec (Port.bend's render: the layout, solved, the port)
   ChkTest{"portops.bend", False{}, ROks{24n}},
   # the raw slicer run for real (raw-build's first step): slice 2 comes through a FIFO that dd
   # fills; the tail it replaced held Process.run's pipes and every slice past the first timed out
   # (the slicer's own lines first: K, the documents kept, the last)
   ChkTest{"slice.bend", False{}, RExact{["slice 1 20 documents ", "slice 2 20 documents ", "slice 3 0 documents (the last)",
     "slice 1 21 documents ", "slice 2 19 documents ", "slice 3 0 documents (the last)",
     "ok a line's start: slice 1 is the lines starting before SIZE",
     "ok a line's start: slice 2 (through the FIFO) is the lines starting in [SIZE, 2 SIZE)",
     "ok a line's start: slices 1 and 2 are the file up to the first line starting at 2 SIZE or past it",
     "ok a line's start: slice 3, the last, keeps whole 2,000s of lines: none of its few",
     "ok mid-line: slice 1 is the lines starting before SIZE",
     "ok mid-line: slice 2 (through the FIFO) is the lines starting in [SIZE, 2 SIZE)",
     "ok mid-line: slices 1 and 2 are the file up to the first line starting at 2 SIZE or past it",
     "ok mid-line: slice 3, the last, keeps whole 2,000s of lines: none of its few"]}}]
   # agda2bend (bend/tests/agda2bend.bend until 2026-10-22) is its own repository now,
   # github:hhefesto/agda2bend, and its tests are its flake check

def chk.rule(r: ChkRule, +out: List<&2, U32>) -> Bool:
  match r:
    case RExact{want}:
      S.eq(out, chk.unlines(want))
    case ROks{+n}:
      +ls = S.split.lines(out)
      Bool.and(chk.all.prefix(ls, S.b("ok ")), Nat.is_eq(chk.count.prefix(ls, S.b("ok ")), n))
    case RLayout{+n}:
      +ls = S.split.lines(out)
      Bool.and(Bool.not(chk.any.infix(ls, S.b("MISMATCH"))), Nat.is_eq(chk.count.prefix(ls, S.b("ok ")), n))
    case RHead{+want, +also}:
      Bool.and(S.eq(S.lines.take(out, List.length(&2, String, want)), chk.unlines(want)), Nat.is_ne(chk.count.prefix(S.split.lines(out), S.b(also)), 0n))

def chk.rule.show(r: ChkRule) -> String:
  match r:
    case RExact{want}:
      "it must print exactly:\n" ++ S.str(chk.unlines(want))
    case ROks{n}:
      "it must print only `ok ` lines, " ++ Nat.show(n) ++ " of them"
    case RLayout{n}:
      "it must print " ++ Nat.show(n) ++ " `ok ` lines and no MISMATCH"
    case RHead{+want, also}:
      "its first " ++ Nat.show(List.length(&2, String, want)) ++ " lines must be:\n" ++ S.str(chk.unlines(want)) ++ "and a line must start with `" ++ also ++ "`"

def chk.test.ran.if(ok: Bool, c: ChkRun, +exe: String) -> IO(ChkRun):
  match ok:
    case True{}:
      chk.run(exe, [], exe, [])
    case False{}:
      IO.pure(ChkRun, c)

# a compiled test: built, then run (a failed build answers for the test)
def chk.test.ran(+c: ChkRun, +exe: String) -> IO(ChkRun):
  chk.test.ran.if(U32.is_eq(chk.st(c), 0), c, exe)

def chk.test.run(+file: String, bin: Bool) -> IO(ChkRun):
  match bin:
    case False{}:
      chk.run("bend " ++ file, [], "bend", [file])
    case True{}:
      do IO<ChkRun>:
        c : ChkRun <- chk.run("bend " ++ file ++ " -o", [], "bend", [file, "-o", file ++ ".bin"])
        chk.test.ran(c, "./" ++ file ++ ".bin")

def chk.test.say(ok: Bool, +file: String, +rule: ChkRule, +r: ChkRun) -> IO(ChkLaw):
  match ok:
    case True{}:
      IO.pure(ChkLaw, ChkLaw{True{}, file})
    case False{}:
      do IO<ChkLaw>:
        IO.print("---- " ++ file ++ " exited " ++ U32.show(chk.st(r)) ++ " and printed:")
        chk.show(r)
        IO.print("---- " ++ chk.rule.show(rule))
        return ChkLaw{False{}, file}

def chk.test.got(+file: String, +rule: ChkRule, +r: ChkRun) -> IO(ChkLaw):
  chk.test.say(Bool.and(U32.is_eq(chk.st(r), 0), chk.rule(rule, S.b(chk.out(r)))), file, rule, r)

def chk.test(t: ChkTest) -> IO(ChkLaw):
  match t:
    case ChkTest{+file, bin, +rule}:
      do IO<ChkLaw>:
        +r : ChkRun <- chk.test.run(file, bin)
        chk.test.got(file, rule, r)

def chk.suite.go(ts: List<&2, ChkTest>) -> IO(List<&2, ChkLaw>):
  match ts:
    case Nil{}:
      IO.pure(List<&2, ChkLaw>, Nil{})
    case t <> more:
      do IO<List<&2, ChkLaw>>:
        l : ChkLaw <- chk.test(t)
        ls : List<&2, ChkLaw> <- chk.suite.go(more)
        return l <> ls

def chk.suite(xs: List<String>) -> IO(Unit):
  do IO<Unit>:
    ls : List<&2, ChkLaw> <- chk.suite.go(chk.tests())
    chk.verdict("suite", ls)

# train-run --------------------------------------------------------------------

# the tree trainer prints `step N validation loss X`: X is field 5
def chk.train.verdict(+out: String, +h: List<&2, U32>) -> IO(Unit):
  +vs = chk.col(S.split.lines(S.b(out)), S.b("validation loss"), 4n)
  chk.verdict("train-run", [ChkLaw{chk.fell(chk.nums(vs)), "the validation loss falls by more than 0.3 " ++ chk.vals(vs)}, chk.btc1("tiny.btc", h)])

def chk.train.run.go(+trainer: String, +corpus: String) -> IO(Unit):
  do IO<Unit>:
    +r : ChkRun <- chk.run("bend-train", ["CORPUS=" ++ corpus, "PRESET=tiny-v3", "TRAIN_STEPS=30", "TRAIN_BATCH=8", "TRAIN_LR=3e-3",
      "TRAIN_WARMUP=5", "OUT=tiny.btc"], trainer, ["+RTS", "--threads", "4", "-RTS"])
    chk.show(r)
    chk.must("bend-train", r)
    h : List<&2, U32> <- chk.head("tiny.btc")
    chk.train.verdict(chk.out(r), h)

def chk.train.run(xs: List<String>) -> IO(Unit):
  match xs:
    case trainer <> corpus <> Nil{}:
      chk.train.run.go(trainer, corpus)
    case _:
      IO.die(Unit, 2, "usage: Checks.bend train-run TRAINER CORPUS")

# dense-run --------------------------------------------------------------------

def chk.dense.vals(+r: ChkRun) -> List<&2, List<&2, U32>>:
  chk.kv(S.split.lines(S.b(chk.out(r))), S.b("validation_loss="))

# six steps of small4-v3 on the frozen corpus with optimizer opt
def chk.ident(+trainer: String, +frozen: String, +opt: String) -> IO(Unit):
  do IO<Unit>:
    +r : ChkRun <- chk.run("bend-train-dense " ++ opt, ["CORPUS=" ++ frozen, "PRESET=small4-v3", "TRAIN_STEPS=6", "TRAIN_BATCH=8", "TRAIN_MICRO=4",
      "TRAIN_LR=3e-3", "TRAIN_WARMUP=2", "TRAIN_OPT=" ++ opt, "EVAL_EVERY=3", "OUT=" ++ opt ++ ".btc"], trainer, ["+RTS", "--gpu", "off", "--threads", "4", "-RTS"])
    chk.show(r)
    chk.must("bend-train-dense " ++ opt, r)

def chk.sums(+got: List<&2, U32>, +want: List<&2, U32>, +goldens: String) -> ChkLaw:
  ChkLaw{S.eq(got, want), "the six-step trajectories' checkpoints match " ++ goldens
    ++ Bool.pick(String, S.eq(got, want), "", ": sha256sum printed\n" ++ S.str(got) ++ "where the goldens are\n" ++ S.str(want))}

# the dense trainer prints `validation_loss=X` fields
def chk.dense.verdict(+r: ChkRun, +h: List<&2, U32>, +q: ChkRun, +sums: List<&2, U32>, +g: List<&2, U32>, +goldens: String) -> IO(Unit):
  +vs = chk.dense.vals(r)
  +ws = chk.dense.vals(q)
  chk.verdict("dense-run", [ChkLaw{chk.fell(chk.nums(vs)), "the validation loss falls by more than 0.3 " ++ chk.vals(vs)},
    chk.btc1("tiny.btc", h),
    ChkLaw{chk.scored(chk.nums(ws)), "a validation set smaller than a micro-batch scores above 0 " ++ chk.vals(ws)},
    chk.sums(sums, g, goldens)])

def chk.dense.run.go(+trainer: String, +corpus: String, +frozen: String, +goldens: String) -> IO(Unit):
  do IO<Unit>:
    +r : ChkRun <- chk.run("bend-train-dense", ["CORPUS=" ++ corpus, "PRESET=tiny-v3", "TRAIN_STEPS=30", "TRAIN_BATCH=8", "TRAIN_LR=3e-3",
      "TRAIN_WARMUP=5", "OUT=tiny.btc"], trainer, ["+RTS", "--threads", "4", "-RTS"])
    chk.show(r)
    chk.must("bend-train-dense", r)
    h : List<&2, U32> <- chk.head("tiny.btc")
    # a validation set smaller than a micro-batch is scored, not 0 (run 2,
    # step 32,250: a shard's 3 windows at micro 4 logged loss 0, and
    # best_validation_loss stayed 0 for the rest of the run)
    +q : ChkRun <- chk.run("bend-train-dense (3 validation windows)", ["CORPUS=" ++ corpus, "PRESET=tiny-v3", "TRAIN_STEPS=2", "TRAIN_BATCH=8",
      "TRAIN_MICRO=4", "TRAIN_LR=3e-3", "TRAIN_WARMUP=1", "EVAL_EVERY=1", "EVAL_WINDOWS=3", "OUT=short.btc"], trainer, ["+RTS", "--gpu", "off", "--threads", "4", "-RTS"])
    chk.show(q)
    chk.must("bend-train-dense (3 validation windows)", q)
    # the trajectory itself, byte for byte: six steps of small4-v3, batch 8
    # in micro-batches of 4, AdamW and Muon, on a corpus nothing edits. A
    # layout change must leave these parameters unchanged.
    chk.ident(trainer, frozen, "adamw")
    chk.ident(trainer, frozen, "muon")
    +s : ChkRun <- chk.run("sha256sum", [], "sha256sum", ["adamw.btc", "muon.btc"])
    chk.must("sha256sum", s)
    g : List<&2, U32> <- S.read(goldens)
    chk.dense.verdict(r, h, q, S.b(chk.out(s)), g, goldens)

def chk.dense.run(xs: List<String>) -> IO(Unit):
  match xs:
    case trainer <> corpus <> frozen <> goldens <> Nil{}:
      chk.dense.run.go(trainer, corpus, frozen, goldens)
    case _:
      IO.die(Unit, 2, "usage: Checks.bend dense-run TRAINER CORPUS FROZEN GOLDENS")

# bulk-cpu ---------------------------------------------------------------------

# a run whose stdout goes to the file `to`: its stderr into the log, and it
# must exit 0
def chk.to(+what: String, +to: String, env: List<String>, prog: String, args: List<String>) -> IO(Unit):
  do IO<Unit>:
    +r : ChkRun <- chk.run.to(what, to, env, prog, args)
    IO.write(chk.err(r))
    chk.must(what, r)

def chk.build(+file: String, +exe: String) -> IO(Unit):
  do IO<Unit>:
    +r : ChkRun <- chk.run("bend " ++ file ++ " -o", [], "bend", [file, "-o", exe])
    chk.show(r)
    chk.must("bend " ++ file ++ " -o " ++ exe, r)

# a conformance program (gemm, einsum): its JS lane on Bulk.bend's
# definitions (`ref`) and its C build of BulkIo.bend's effects on the
# reference loops the same F32s (each prints them its own way: chk.same.f32),
# the reference loops and the fast kernels the same bytes
def chk.conf(+src: String, +name: String) -> IO(List<&2, ChkLaw>):
  +file = src ++ "/gpu/" ++ name ++ ".bend"
  +exe = "./" ++ name ++ ".bin"
  do IO<List<&2, ChkLaw>>:
    chk.to("bend " ++ file ++ " ref", name ++ ".js", [], "bend", [file, "ref"])
    chk.build(file, exe)
    chk.to(name ++ " BEND_FT=loop", name ++ ".loop", ["BEND_FT=loop"], exe, ["+RTS", "--gpu", "off", "--threads", "1", "-RTS"])
    a : ChkLaw <- chk.same.f32(name ++ ".js", name ++ ".loop")
    chk.to(name ++ " on 8 threads", name ++ ".fast", [], exe, ["+RTS", "--gpu", "off", "--threads", "8", "-RTS"])
    b : ChkLaw <- chk.same(name ++ ".loop", name ++ ".fast")
    return [a, b]

def chk.bulk.threads(+exe: String, +t: String) -> IO(ChkLaw):
  do IO<ChkLaw>:
    chk.to("bulk-cpu on " ++ t ++ " threads", "actual." ++ t, [], exe, ["+RTS", "--gpu", "off", "--threads", t, "-RTS"])
    chk.same("reference", "actual." ++ t)

# the seeded and adversarial cases: Bulk.bend's definitions (`ref`, pure
# Bend in C) and the reference loops against the C kernels and the default
# on 1, 8 and 16 threads
def chk.bulk(+src: String) -> IO(List<&2, ChkLaw>):
  +exe = {"./bulk-cpu.bin" : String}
  do IO<List<&2, ChkLaw>>:
    chk.build(src ++ "/tests/bulk-cpu.bend", exe)
    chk.to("bulk-cpu ref", "definitions", [], exe, ["ref", "+RTS", "--gpu", "off", "--threads", "16", "-RTS"])
    chk.to("bulk-cpu BEND_FT=loop", "reference", ["BEND_FT=loop"], exe, ["+RTS", "--gpu", "off", "--threads", "1", "-RTS"])
    d : ChkLaw <- chk.same("definitions", "reference")
    chk.to("bulk-cpu BEND_FT=c", "actual.c", ["BEND_FT=c"], exe, ["+RTS", "--gpu", "off", "--threads", "8", "-RTS"])
    c : ChkLaw <- chk.same("reference", "actual.c")
    t1 : ChkLaw <- chk.bulk.threads(exe, "1")
    t8 : ChkLaw <- chk.bulk.threads(exe, "8")
    t16 : ChkLaw <- chk.bulk.threads(exe, "16")
    return [d, c, t1, t8, t16]

def chk.bulk.cpu.go(+src: String) -> IO(Unit):
  do IO<Unit>:
    g : List<&2, ChkLaw> <- chk.conf(src, "GemmConf")
    e : List<&2, ChkLaw> <- chk.conf(src, "EinsumConf")
    b : List<&2, ChkLaw> <- chk.bulk(src)
    chk.verdict("bulk-cpu", List.concat(&2, ChkLaw, [g, e, b]))

def chk.bulk.cpu(xs: List<String>) -> IO(Unit):
  match xs:
    case src <> Nil{}:
      chk.bulk.cpu.go(src)
    case _:
      IO.die(Unit, 2, "usage: Checks.bend bulk-cpu SRC")

# same A B: the two files byte for byte (cmp's verdict) ------------------------

def chk.same.cmd(xs: List<String>) -> IO(Unit):
  match xs:
    case +a <> +b <> Nil{}:
      do IO<Unit>:
        l : ChkLaw <- chk.same(a, b)
        chk.verdict("same", [l])
    case _:
      IO.die(Unit, 2, "usage: Checks.bend same A B")

# same-f32 A B: the two files, a number either prints the same F32
def chk.same.f32.cmd(xs: List<String>) -> IO(Unit):
  match xs:
    case +a <> +b <> Nil{}:
      do IO<Unit>:
        l : ChkLaw <- chk.same.f32(a, b)
        chk.verdict("same-f32", [l])
    case _:
      IO.die(Unit, 2, "usage: Checks.bend same-f32 A B")

# Main -------------------------------------------------------------------------

def chk.usage() -> IO(Unit):
  IO.die(Unit, 2, "usage: bend Checks.bend suite | train-run TRAINER CORPUS | dense-run TRAINER CORPUS FROZEN GOLDENS | bulk-cpu SRC | same A B | same-f32 A B")

# the subcommand's number (a match cannot scrutinize a computed value)
def chk.code(+c: String) -> Nat:
  Bool.pick(Nat, String.eq(c, "suite"), 1n, Bool.pick(Nat, String.eq(c, "train-run"), 2n,
    Bool.pick(Nat, String.eq(c, "dense-run"), 3n, Bool.pick(Nat, String.eq(c, "bulk-cpu"), 4n,
    Bool.pick(Nat, String.eq(c, "same"), 5n, Bool.pick(Nat, String.eq(c, "same-f32"), 6n, 0n))))))

def chk.cmd(k: Nat, xs: List<String>) -> IO(Unit):
  match k:
    case 1n:
      chk.suite(xs)
    case 2n:
      chk.train.run(xs)
    case 3n:
      chk.dense.run(xs)
    case 4n:
      chk.bulk.cpu(xs)
    case 5n:
      chk.same.cmd(xs)
    case 6n:
      chk.same.f32.cmd(xs)
    case _:
      chk.usage()

def chk.args(xs: List<String>) -> IO(Unit):
  match xs:
    case +c <> more:
      chk.cmd(chk.code(c), more)
    case _:
      chk.usage()

def main() -> IO(Unit):
  do IO<Unit>:
    # IO.args leads with the program as invoked
    argv : List<String> <- IO.args()
    chk.args(List.tail(&1, String, argv))
