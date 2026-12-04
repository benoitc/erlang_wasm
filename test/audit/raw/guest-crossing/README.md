# Foreign indirect calls from generated guest blocks

The base is 0.18.1 (`6021c70`), also the initial origin/main. The change
only affects generated indirect calls which have local candidates and find
a foreign target at run time. Static tables and calls without local
candidates retain their existing paths. The original slot bounds, null
and canonical subtype checks are in `wasm_exec:indirect_target/5`. The
callee's mutable state, slot lease, generation check, depth accounting,
exception checkpoint and release still use the same crossing.

The motivating M5 Pro sampler observed 195 leaves in indirect_entry and
185 in indirect_target during update, then 144 and 166 during install.
The SIMD pick helper accounted for 89 and 44 leaves. This identifies work
on the real path; it does not isolate its wall cost. [Sampler excerpt](apk-sample.txt).

## Synthetic fixture and phases

`bench/paths/guestcross.erl` builds two modules from WAT. The kernel
exports its memory and table. Each new block imports both, exports f,
writes its own value to the shared memory and calls the kernel helper in
slot 0. The kernel calls slot 1 in a loop and checks the accumulated value.
Five distinct blocks successively occupy slot 1. This small, one-argument
fixture isolates crossing cost. Real kwemu blocks take four arguments and
can contain much more computation per crossing.

The first crossing asks for asynchronous compilation at compile_after=1.
It includes one interpreted block entry. The compiler finishes before
warm timing begins. In each diagnostic run, each replacement block
entered its generated function exactly 20 times in 20 round trips, with
zero interpreted block entries. The baseline did 80 resolutions and the
candidate did 40. The traces match the instance id, so sharing a code slot
with another instance does not count its entries. See the [baseline](profile-base.txt)
and [candidate](profile-change.txt) traces. To inspect an installed,
one-function stateful block in the caller's process, run
`guestcross:diagnose(Block, Fun)` with the bench module on the code path.
It returns the result of Fun, eligibility, slot at start, actual compiled
entries when the trace could be armed, and interpreter entries. Repeat
after publication if the slot was absent. The process must execute Fun.

Mac16,8, M4 Pro, 48 GiB, macOS 27.2 (26B123), OTP 29.1.3, four schedulers.
Each arm runs in a fresh emulator. Each row uses the minimum of five blocks
within a launch. Below are medians across launches for scale; decisions use
the paired ratios, separately in both orders. RSS is whole-process peak.

| Quality / revision | Decode + validate (µs) | Wait for background compile after first call (ms) | First call (µs) | 20,000 warm round trips (ms) | Peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| baseline / 0.18.1 | 25 | 6.08 | 31 | 15.80 | 82.4 |
| baseline / candidate | 20.5 | 6.02 | 26.5 | 12.93 | 81.9 |
| full / 0.18.1 | 26.5 | 8.54 | 29.5 | 15.96 | 83.4 |
| full / candidate | 20.5 | 8.46 | 26.5 | 12.80 | 82.8 |

Six AB and six BA pairs per quality. Warm null medians AB/BA were
1.010/0.980 and 0.989/1.012. Compile wait and RSS passed their null and
no-slowdown gates in both orders. Sub-millisecond first-call and public
compile observations are noisy even in the null. The separate traced
runs measure validation and compilation directly inside their actual
processes. Median validator times were 25/28 µs (base/change) at baseline
quality and 26/27 µs at full. Background compiler times were 7.43/7.17 ms
and 9.65/11.09 ms respectively in these traced five-block samples. These
are independent observations, not additive parts of the untraced minima.
Five-minute load ranged from 6.15 to 6.45 for the null and 7.67 to 7.84
for the comparison. [Gates](gates.md), [null](null.txt), [comparison](change.txt).

From the changed checkout, BASE names a separate, built 0.18.1 checkout.
The driver and runtime on the code path must be from the intended build.

```sh
rebar3 compile
drivers=$(mktemp -d)
ERL_LIBS=_build/default/lib erlc -o "$drivers" bench/paths/guest*.erl
raw=test/audit/raw/guest-crossing
python3 "$raw/pairs.py" "$BASE/_build/default/lib" "$PWD/_build/default/lib" "$drivers" null
python3 "$raw/pairs.py" "$BASE/_build/default/lib" "$PWD/_build/default/lib" "$drivers" change
for lib in "$BASE/_build/default/lib" "$PWD/_build/default/lib"; do
  for quality in baseline full; do
    ERL_LIBS="$lib" erl +S 4 -noshell -pa "$drivers" -run guestcross main "$quality" profile
    ERL_LIBS="$lib" erl +S 4 -noshell -pa "$drivers" -run guestcross main "$quality" phases
  done
done
```

## Mac mini replication

The M5 Pro ran the same twelve baseline/baseline and twelve A/B pairs per
quality after the guest workload finished. Warm, compiler-wait and RSS
null medians passed in both orderings. At baseline quality the warm median
was 14.36 to 11.98 ms, with paired ratios of 0.837/0.800. Compiler wait
ratios were 0.981/0.978 and peak RSS ratios were 1.019/0.985.
Full quality moved from 14.74 to 11.74 ms, ratios 0.787/0.807.
Full-quality compile wait was 8.51 to 9.09 ms; its AB/BA ratios were
1.078/1.029. Peak RSS ratios were 0.998/1.032. Full quality missed the
predeclared compile-wait gate in AB order and the RSS gate in BA order.

Four fresh launches per side traced five replacements each. Median Core
construction was 88.5/87 µs, OTP compile:forms was 7.80/8.00 ms and total
background compiler time was 8.38/8.60 ms (base/change). OTP compilation
accounted for most of the extra time in these traces. The peak RSS measure
covers the entire emulator; the runs do not localize its small increase.
The baseline quality used for translated blocks passes all three gates.
The full-quality execution gain has a measurable startup tradeoff.
[Mini null](mini-null.txt), [comparison](mini-change.txt),
[compiler phase trace](mini-full-phases.txt).

## Alpine qualification

M5 Pro Mac mini, macOS 27.0.1 (26A434), OTP 29.1.3. Each run boots the
same Alpine image, 512 MiB, one guest CPU, guest JIT on, block quality
baseline. The kernel unit was rebuilt for ABI 25 in a separate consumer
copy. All 329 selected functions compiled. The original installed block
policy and capability bits were used. There were no consumer source edits.

| Workload, host seconds | Base A1 | Change B1 | Change B2 | Base A2 |
| --- | ---: | ---: | ---: | ---: |
| ash, 30,000 iterations | 97.04 | 155.53 | 86.87 | 105.16 |
| seq 100000 piped to sort -r | 167.51 | 199.64 | 162.80 | 177.88 |
| OpenSSL AES-128-GCM | 30.08 | 30.56 | 29.86 | 29.93 |
| OpenSSL SHA-256 | 16.35 | 16.49 | 15.68 | 15.84 |
| apk update (main and community) | 213.26 | 170.77 | 162.25 | 176.96 |
| apk add jq | 213.19 | 176.07 | 178.82 | 229.88 |
| Peak emulator RSS, GiB | 1.78 | 1.52 | 2.02 | 2.28 |

Both apk phases were shorter in these two pairs. The first changed shell
and sort runs were slower by 60% and 19%; the second ordering reversed
both. Crypto times also changed direction. This four-boot qualification
does not meet the paired protocol for claiming guest speedups. The shell
counter, all 100,000 sorted lines, GCM tags and SHA digests matched, and
each freshly installed jq evaluated 6*7 to 42. Every boot reported zero
failed installations. The guest's installation counter includes blocks
which might still be interpreting.

The guest driver takes a local Alpine mirror port, an absolute host share
containing the AArch64 OpenSSL harness named crypto, and the expected ABI.
Run it from the pinned unkernel_beam build in each arm. The binary used here
has SHA-256 011d89e5c623429417989ed2867456938da102d465771ce403e1b30fac5403e8.
It runs 256 KiB then three 4 MiB passes per algorithm with the Alpine
OpenSSL 3.5.9 default provider. Wall time includes guest process startup.
The source and build instructions are in the consumer's
[crypto fixture](https://github.com/benoitc/unkernel_beam/tree/2fbf33c/bench/crypto).
The mirror and guest image are described in the consumer's
[apk fixture](https://github.com/benoitc/unkernel_beam/tree/7b2619a/bench/apk).
Mirror file hashes are in the [mirror log](mirror.txt). Reuse identical
files for both arms. [Guest driver](guest.escript), [raw output](guests.txt),
[unit build](units.txt).

```sh
escript _build/default/lib/wasm/scripts/wasm-units.escript _build/default/lib/unkernel_beam
/usr/bin/time -l escript "$RAW/guest.escript" "$PORT" "$CRYPTO_SHARE" 25
```

The existing shell/sort/SHA corpus had 174 eligible functions in 174
captured blocks. Nine further captured OpenSSL blocks were also eligible.
Eligibility uses each function's unfused compiler IR. The captured files
remain outside the repository. No execution against invented kernel
state was used to infer actual entry. Functions can still interpret before
their compile finishes, on a stale or unavailable slot, for finite fuel or
an incompatible depth override, or outside the compiled subset.
[Corpus verdicts](captured.txt), [OpenSSL verdicts](crypto-captured.txt).

```sh
ERL_LIBS=_build/default/lib erl -noshell -pa "$drivers" -run guestblocks main "$LOOP" "$SORT" "$SHA"
ERL_LIBS=_build/default/lib erl -noshell -pa "$drivers" -run guestfma main
```

## Integration and independent capability checks

Update the runtime dependency and regenerate the kernel unit. Block
installation, memory/table imports, and guest capability flags need no
changes. At 0.18.1 the foreign indirect tail-call test requested one million
transfers at max_depth 4 and exhausted the stack in all three modes.
[Tail control](tail-before.txt). The [tail-call experiment](../guest-tail/README.md) records its tests
and independent measurements. Rebuild the combined runtime's units for ABI 26.

The four upstream relaxed multiply-add probes returned zero with the
interpreter, baseline and full compilation. Both signed zero cases,
infinity and NaN were checked at both lane widths. Each compiled group
counted all five calls into generated code. Keep the fused-FMA bit clear.
This result is independent of integer crypto. [Probe output](fma.txt).


## Verification

The local M4 Pro passed compile, lint, xref and dialyzer. Common Test
passed 2,028 cases and skipped eight across the optional slow/config
fixtures, Go, Linux procfs and strict docs configuration. The first run
used the system Rust compiler, which lacked the wasm32 target; the full
rerun used the installed rustup compiler and passed. On the M5 Pro, all
128 cases in wasm_core, wasm_jit_lifetime, wasm_code_slots and
wasm_relaxed_simd passed. The new single-resolution regression counted
12 on the parent and six on the candidate for six indirect calls.

## Hot OpenSSL functions from the Mac mini

The combined baseline and full compiler accepted the one function in
each of the named AES-GCM (49453cf4) and SHA-256 (28969a2c) captures.
The host sampler saw those blocks in generated code 289 and 330 times
respectively. Both generated units import wasm_exec:op2/3 for arithmetic
and wasm_simd functions including extract, replace, shift and shuffle.
Neither imports wasm_exec:run/3. In the whole-guest profiles, run itself
had 382 GCM and 118 SHA leaves, op2 had 298 and 82, and SIMD extract
had 293 and 41. Run is interpreter dispatch. A helper leaf alone does
not identify its caller. The sampler recorded leaves, so it cannot
divide the helper samples between generated and interpreted callers.
[Host profiles](https://github.com/benoitc/unkernel_beam/tree/2fbf33c/bench/crypto)
and [combined compiler imports](openssl-imports.txt).

To inspect the helper set, load each file with wasm:load_file/1, get its
module with wasm_module_cache:get/1, and pass it to wasm_jit:precompile/3
with functions set to all, the desired quality and slot 0. Decode the unit
with wasm_unit_file:decode/1 and read the BEAM imports with beam_lib:chunks/2.
