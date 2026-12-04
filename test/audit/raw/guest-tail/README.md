# Foreign indirect tail calls

The crossing optimization and foreign-tail implementation were initially
measured independently against 0.18.1 at 6021c70. Their combined runtime
uses generated ABI 26. The original Linux qualification measured ordinary
crossings. Neither change alters the embedding application's default
capability flags.

The former interpreter retained the caller across a foreign tail call.
With two modules importing a shared function table, asking for one million
hops at max_depth 4 exhausted immediately, including when compilation
was requested. The tail body was ineligible for native generation. The
first regression also failed on 0.18.1. The handler test distinguished a
second observable defect: the old tail caller caught a foreign exception
in a handler that should already have been discarded.

## Implementation and checks

* wasm_exec runs a transfer loop at the replaced frame's base depth. Each
  step settles its own instance, releases the slot lease, then starts the
  next hop. The operand stack, local handlers and locals of a tail caller
  are discarded. Ordinary caller frames resume with the actual results.
* wasm_core emits a step for return_call_indirect. There are two entries
  into the same generated body. Ordinary generated callers complete the
  chain; the step entry can return the transfer to the loop. Each new
  instruction resolves and checks the current table contents.
* wasm_jit uses the existing checked, leased crossing for a step. An
  ineligible step, a stale unit or a callee outside the unit can interpret.
  Finite fuel also interprets. Normal entry and successful step entries
  both use the existing entered counter.
* wasm_tailcall_SUITE covers both mixed directions, private globals,
  replacement, fuel, preservation of a non-tail caller's live operand,
  discarded handlers and cleanup of a passive-data checkpoint. The
  checkpoint case failed on the first trampoline prototype. Its final
  implementation scopes each hop's checkpoint, including when unwinding.

## M5 Pro measurements

Mac mini, macOS 27.0.1, OTP 29.1.3, four schedulers and max_depth 4.
Both modules own a counter. The benchmark verifies the exact counts, then
replaces slot 1 and verifies that the new instance receives the call and
the old counter stops changing. Each launch uses a fresh emulator.
The process stack and memory samples were collected every two milliseconds
approximately, in separate launches from throughput. They are sampled peaks.

| Tier | Stack words at 100k / 1M | Process bytes at 100k / 1M | Entries at 1M |
| --- | ---: | ---: | ---: |
| Interpreter | 98 / 98 | 88,848 / 88,848 | 0 |
| Baseline | 143 / 145 | 143,416 / 143,416 | 1,000,001 |
| Full | 142 / 145 | 143,416 / 143,416 | 1,000,001 |

The ordinary comparison also makes exactly one million foreign calls.
A driving loop issues two hops per iteration, keeping ordinary nesting
within the same limit. The tail chain uses one million successive transfers.
These are observed ranges from tail/ordinary/ordinary/tail launches,
not a protocol-qualified throughput claim.

| Tier | Tail, million hops/s | Ordinary, million hops/s |
| --- | ---: | ---: |
| Interpreter | 4.30 to 4.45 | 3.59 to 3.64 |
| Baseline | 3.56 to 3.59 | 2.61 to 2.66 |
| Full | 3.44 to 3.62 | 2.54 to 2.62 |

[0.18.1 control](control.txt), [final Mac mini results](tail-throughput.txt),
[127 final Mac mini test cases](tail-verified.txt). The
[earlier M4 run](initial-m4.txt) preceded the checkpoint cleanup.

Run from the branch under test. To reproduce the 0.18.1 control, change
ERL_LIBS to the separately built release while keeping this benchmark.

```sh
rebar3 compile
drivers=$(mktemp -d)
erlc -o "$drivers" bench/paths/guesttail.erl
export ERL_LIBS="$PWD/_build/default/lib"
for quality in interp baseline full; do
  for n in 100000 1000000; do
    erl +S 4 -noshell -pa "$drivers" -run guesttail main "$quality" "$n" sample
  done
  for mode in tail ordinary ordinary tail; do
    erl +S 4 -noshell -pa "$drivers" -run guesttail main "$quality" 1000000 "$mode"
  done
done
```

## Combined runtime on a Linux guest

The M5 Pro rebuilt all 367 selected kernel functions for ABI 26 with
upstream kernel b033dc7. With both commits applied, the full-quality
million-hop fixture reached 1,000,001 compiled entries at depth four.
A separate diagnostic boot used the same kernel and Alpine image for
both settings. Only the scratch host advertised different capabilities:
179 offers tail calls, and 691 also offers block chaining (bit 512).

Both guests returned Linux aarch64, the shell counter reached 1,000,
sort produced 3,000 lines, and the OpenSSL fixture verified its AES-GCM
tags and SHA-256 digests. The diagnostic counted a transfer only when
the source and destination were different instances, each with a single
function exported as f. With chaining on it counted 146,737 interpreted
and 654,060 generated transfers. Of the 800,797 receiving steps,
660,085 completed in generated code. With chaining off all four counts
were zero. Both guests freed blocks but neither reused a slot during
these shorter runs. The synthetic replacement case covers that path.
These instrumented boots establish behavior. The shipping host's flags
stay as they were. [Unit build and diagnostic output](combined-mini.txt).

## Interpreter control and verification

The first five-pair QuickJS check showed an 8.2% increase for the first
round in BA order. Its baseline/baseline control also varied widely.
The final run on the mini repeated the control with six pairs per ordering
before comparing revisions. The median null ratios for realbench rounds
1, 2 and 3 were 1.003/1.005/1.004 in AB and 1.006/1.048/1.004 in BA.
The final change/base ratios were 1.012/1.007/0.954 and
0.996/0.946/0.999 respectively. All six no-slowdown comparisons were
within the 1.03 limit. [Final null](null-final-1.txt),
[final comparison](change-final.txt), [initial comparison](quickjs.txt)
and [initial null](quickjs-null.txt).

```sh
erlc -o "$drivers" bench/paths/realbench.erl bench/paths/benchlib.erl
raw=test/audit/raw/guest-tail
python3 "$raw/qjspairs.py" "$BASE" "$BASE" "$drivers" > null.txt
python3 "$raw/check-qjs.py" null.txt
python3 "$raw/qjspairs.py" "$BASE" "$PWD" "$drivers" > change.txt
```

Compile, lint, xref and dialyzer passed. The final complete local run on
the M4 Pro passed 2,030 cases, with eight skips for optional fixtures or
platform/configuration requirements. The final mini run passed all 127
cases in the tail-call, exception, core and JIT lifetime suites.
