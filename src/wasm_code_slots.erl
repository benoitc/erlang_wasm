-module(wasm_code_slots).
-moduledoc """
Who is still using a piece of generated code, and when its slot may be reused.

You get here if you turn a WebAssembly module into a BEAM module. Read this
before you load one, because loading generated code is the part of a compiler
that goes wrong quietly: the code runs, the numbers look good, and the failure
arrives later as a process killed mid-call or a call that resolved to the wrong
module.

## What it is

A fixed pool of slots. Each slot owns one **pre-interned module name**,
`wasm_code_0` through `wasm_code_255`, written into this module's source and
interned when it is compiled. Nothing derived from a user's module ever becomes
an atom, which is the property that matters: the atom table is node-wide and
never reclaimed, so a generated name taken from a module's own bytes is a
permanent leak with a remote attacker holding the tap.

Two pools. The first sixty-four slots take any unit. The other 192 take only
a small one, which `wasm_jit` decides before it claims (`claim_loading/4`): a
guest JIT keeps dozens of small modules compiled at once, and they fit there
without taking the slots the large units need, while what the small slots can
hold together stays bounded. A claim takes a free slot before one whose code
nobody is running, and only then gives that code's slot to a new module.

A slot is claimed for a *content key* -- whatever the caller uses to identify a
module, normally its hash -- and is held by **leases**. There are two kinds and
both are load-bearing:

- an **instance** lease, taken when an instance that may run this code exists
- a **call** lease, taken for the duration of a call into it

An instance can be destroyed while a call into it is still running, so
releasing the instance's lease must not let the code be replaced underneath the
call. Reuse happens only when the last lease of either kind is gone.

The two are taken by different mechanisms, and that is a measurement rather
than an inconsistency. An instance lease is rare and is a `gen_server` call,
about 5.8 us, which buys a monitor so that a dead holder gives its lease back.
A call lease is on the call path -- an interpreted call costs 44 ns -- so it is
one `atomics` increment on a per-slot counter, about 20 ns, the same shape
`wasm_heap` uses for execution leases.

## When to use it

    case wasm_code_slots:claim_loading(Key, {instance, Ref}, self()) of
        {compile, Mod, Token} ->
            case load(Mod, generate()) of
                ok    -> wasm_code_slots:publish(Token);
                error -> wasm_code_slots:abort(Token)
            end;
        {resident, _Mod} -> ok;
        loading          -> interpret;
        {error, no_slot} -> interpret
    end,
    ...
    case wasm_code_slots:lease_call(Mod, Key) of
        {ok, _Gen} ->
            try Mod:F(Args) after wasm_code_slots:release_call(Mod) end;
        stale ->
            interpret
    end,
    ...
    ok = wasm_code_slots:release(Key, {instance, Ref}).

**Nothing enters a slot between the reservation and `publish/1`.** The counter
stays at its exclusive value for the whole reservation, which is what stops a
second caller running the slot's previous occupant while the new binary is
still being compiled.

`claim_loading/3` answers `{error, no_slot}` when every general slot is held
(`claim_loading/4` with `small` looks in the small pool first), and `loading`
when somebody else is already filling this key in. **Neither is a
failure**, both are the signal to interpret this module instead. A compiler
that cannot fall back has to either kill a caller or grow the atom table, and
both are worse than being slower.

**Code built ahead of time claims the slots it was built for.** A unit file
carries the slot of each of its units, so `claim_slots/4` takes those slots
or none, for one unit as for a group: only when each is free or holds code
nobody leases, and never a second row for a key already resident or loading.
`publish/2` records the function indexes the code holds, which `functions/1`
answers and `wasm_jit:compiled_functions/1` reads.

## A group of units

A module large enough to compile in parts is a **group**: a head and up to
seven followers, which call each other by module name. Those calls do not
pass the stamp check generated code makes on entry, which is what makes
reusing a slot safe, so a group is safe because of how it is held instead:

- it is claimed together (`claim_followers/2`, `claim_slots/4`), published
  together (`publish_group/2`) and given up together (`abort_group/1`);
- a call leases the head, and the head's lease covers every unit;
- a follower is never taken on its own;
- a group is taken back only when its head's call counter is zero and none of
  its units has old code still running. It is **never repaired**: a call
  lease a killed process never gave back keeps the group resident for its own
  module for the life of the node.

A single unit keeps the repair, because its stamp check covers any caller
that loses the race. `wasm_jit_lifetime_SUITE` holds both halves.

## What else it holds

The server owns the tier's tables, so a few jobs that read or write them
live here too. You normally reach all of them through `wasm_jit`; this table
says where each one is when you need to change it.

| job | functions |
| --- | --- |
| claiming a slot and publishing its code | `claim_loading/3,4`, `claim_slot/4`, `publish/1,2`, `abort/1` |
| claiming, publishing and giving up a group | `claim_followers/2`, `claim_slots/4`, `publish_group/2`, `abort_group/1`, `followers/1` |
| instance and call leases | `lease/3`, `release/2`, `lease_ref/1`, `lease_at/2`, `release_at/2`, `lease_call/1,2`, `release_call/1`, `calls_in/1` |
| finding a key's slot and what it holds | `lookup/1`, `resident_module/1`, `resident/0`, `home/1`, `slot_module/1`, `functions/1`, `slots/0,1`, `general/0` |
| counting calls toward `compile_after` | `hot/2` |
| how many compiles run at once, and the heap words they may take together | `compilers/0`, `acquire/2`, `release_budget/0`, `budget/0` |
| the verdict on a cache directory, given once per path for `wasm_code_cache` and `wasm_snapshot_storage_file` | `cache_verdict/2`, `forget_cache_verdicts/0` |
| why recent compiles did not happen | `record_diagnostic/4`, `diagnostics/0`, `clear_diagnostics/0` |
| a warning about a bad tier setting, given once | `observe_config/1,2` |

## What it deliberately does not do

It never calls `code:purge/1`, which kills processes still running old code.
Reuse goes through `code:soft_purge/1`, and a slot whose old code is still
running is left alone and reported as unavailable rather than taken.

**`code:soft_purge/1` is the authority and the call leases are a hint.** It was
the
other way round once and could not be: a lease is given back in an `after`,
which does not run when a process is killed untrappably, and killing a process
is how a runaway invocation is stopped here. Leases leak, so they cannot be what
decides whether a slot may be taken.

What makes reuse safe is not here at all. Generated code carries the stamp it
was built for and refuses a caller carrying another, which is atomic with the
call in a way no lease can be. See `wasm_core:module/6`. That is why a stuck
counter can be repaired from `code:soft_purge/1` without a race.

`code:soft_purge/1` runs *inside this server*, so every claim, publish and
lease queues behind an operation whose cost grows with the number of live
processes on the node. It is a known serialisation point, kept deliberately:
moving it out re-opens the window the reservation exists to close, and nothing
has measured it as a problem.

It does not survive a process killed outright. `exit(Pid, kill)` skips the
`after` that would give a call lease back, and that slot's counter stays
raised. A single unit's is repaired when its slot is next taken and
`code:soft_purge/1` finds no old code running there. A group's never is: the
group stays resident for its own module, and another module wanting its slots
interprets instead, which is the fallback this module exists to provide, so
this costs speed and never safety. `wasm_heap` accepts the same exposure on
the same reasoning.
""".
-behaviour(gen_server).

-export([start_link/0, ensure_table/0]).
-export([claim_loading/3, claim_loading/4, claim_slot/4]).
-export([publish/1, publish/2, abort/1]).
-export([claim_followers/2, claim_slots/4, publish_group/2, abort_group/1,
         followers/1, general/0]).
-export([functions/1]).
-export([lease/3, release/2, lookup/1, slots/0, slots/1, compilers/0,
         slot_module/1, resident/0]).
-export([lease_ref/1, lease_at/2, release_at/2]).
-export([resident_module/1, home/1]).
-export([lease_call/1, lease_call/2, release_call/1, calls_in/1]).
-export([hot/2]).
-export([cache_verdict/2, forget_cache_verdicts/0]).
-export([record_diagnostic/4, diagnostics/0, clear_diagnostics/0]).
-export([observe_config/1, observe_config/2]).
-export([acquire/2, release_budget/0, budget/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-export_type([key/0, lease/0, token/0]).

-type key() :: term().
-type lease() :: {instance, reference()} | {call, reference()} | {manual, term()}.
%% Names the reservation, not the slot: `{Name, Generation}'.
-type token() :: {module(), non_neg_integer()}.

%% The pool size is fixed here rather than configured, because the names are
%% atoms and the set of atoms this module can ever create has to be decidable
%% by reading it. Raising it means editing this list, which is the point.
%%
%% Two pools. The first `?GENERAL' names take any unit; the others take only a
%% small one, a module compiled whole whose lowered code is at most
%% `wasm_jit''s bound, so that the code they can hold together stays bounded
%% while a guest JIT keeps hundreds of blocks compiled at once.
-define(GENERAL, 64).
%% How many compilers may run at once. Not the general pool's size: a
%% compiler copies the instance it compiles, and the pool grew to hold the
%% units of a group, not to run more compiles at once.
-define(COMPILERS, 16).
-define(NAMES, ['wasm_code_0', 'wasm_code_1', 'wasm_code_2', 'wasm_code_3',
                'wasm_code_4', 'wasm_code_5', 'wasm_code_6', 'wasm_code_7',
                'wasm_code_8', 'wasm_code_9', 'wasm_code_10', 'wasm_code_11',
                'wasm_code_12', 'wasm_code_13', 'wasm_code_14', 'wasm_code_15',
                'wasm_code_16', 'wasm_code_17', 'wasm_code_18', 'wasm_code_19',
                'wasm_code_20', 'wasm_code_21', 'wasm_code_22', 'wasm_code_23',
                'wasm_code_24', 'wasm_code_25', 'wasm_code_26', 'wasm_code_27',
                'wasm_code_28', 'wasm_code_29', 'wasm_code_30', 'wasm_code_31',
                'wasm_code_32', 'wasm_code_33', 'wasm_code_34', 'wasm_code_35',
                'wasm_code_36', 'wasm_code_37', 'wasm_code_38', 'wasm_code_39',
                'wasm_code_40', 'wasm_code_41', 'wasm_code_42', 'wasm_code_43',
                'wasm_code_44', 'wasm_code_45', 'wasm_code_46', 'wasm_code_47',
                'wasm_code_48', 'wasm_code_49', 'wasm_code_50', 'wasm_code_51',
                'wasm_code_52', 'wasm_code_53', 'wasm_code_54', 'wasm_code_55',
                'wasm_code_56', 'wasm_code_57', 'wasm_code_58', 'wasm_code_59',
                'wasm_code_60', 'wasm_code_61', 'wasm_code_62', 'wasm_code_63',
                'wasm_code_64', 'wasm_code_65', 'wasm_code_66', 'wasm_code_67',
                'wasm_code_68', 'wasm_code_69', 'wasm_code_70', 'wasm_code_71',
                'wasm_code_72', 'wasm_code_73', 'wasm_code_74', 'wasm_code_75',
                'wasm_code_76', 'wasm_code_77', 'wasm_code_78', 'wasm_code_79',
                'wasm_code_80', 'wasm_code_81', 'wasm_code_82', 'wasm_code_83',
                'wasm_code_84', 'wasm_code_85', 'wasm_code_86', 'wasm_code_87',
                'wasm_code_88', 'wasm_code_89', 'wasm_code_90', 'wasm_code_91',
                'wasm_code_92', 'wasm_code_93', 'wasm_code_94', 'wasm_code_95',
                'wasm_code_96', 'wasm_code_97', 'wasm_code_98', 'wasm_code_99',
                'wasm_code_100', 'wasm_code_101', 'wasm_code_102',
                'wasm_code_103', 'wasm_code_104', 'wasm_code_105',
                'wasm_code_106', 'wasm_code_107', 'wasm_code_108',
                'wasm_code_109', 'wasm_code_110', 'wasm_code_111',
                'wasm_code_112', 'wasm_code_113', 'wasm_code_114',
                'wasm_code_115', 'wasm_code_116', 'wasm_code_117',
                'wasm_code_118', 'wasm_code_119', 'wasm_code_120',
                'wasm_code_121', 'wasm_code_122', 'wasm_code_123',
                'wasm_code_124', 'wasm_code_125', 'wasm_code_126',
                'wasm_code_127', 'wasm_code_128', 'wasm_code_129',
                'wasm_code_130', 'wasm_code_131', 'wasm_code_132',
                'wasm_code_133', 'wasm_code_134', 'wasm_code_135',
                'wasm_code_136', 'wasm_code_137', 'wasm_code_138',
                'wasm_code_139', 'wasm_code_140', 'wasm_code_141',
                'wasm_code_142', 'wasm_code_143', 'wasm_code_144',
                'wasm_code_145', 'wasm_code_146', 'wasm_code_147',
                'wasm_code_148', 'wasm_code_149', 'wasm_code_150',
                'wasm_code_151', 'wasm_code_152', 'wasm_code_153',
                'wasm_code_154', 'wasm_code_155', 'wasm_code_156',
                'wasm_code_157', 'wasm_code_158', 'wasm_code_159',
                'wasm_code_160', 'wasm_code_161', 'wasm_code_162',
                'wasm_code_163', 'wasm_code_164', 'wasm_code_165',
                'wasm_code_166', 'wasm_code_167', 'wasm_code_168',
                'wasm_code_169', 'wasm_code_170', 'wasm_code_171',
                'wasm_code_172', 'wasm_code_173', 'wasm_code_174',
                'wasm_code_175', 'wasm_code_176', 'wasm_code_177',
                'wasm_code_178', 'wasm_code_179', 'wasm_code_180',
                'wasm_code_181', 'wasm_code_182', 'wasm_code_183',
                'wasm_code_184', 'wasm_code_185', 'wasm_code_186',
                'wasm_code_187', 'wasm_code_188', 'wasm_code_189',
                'wasm_code_190', 'wasm_code_191', 'wasm_code_192',
                'wasm_code_193', 'wasm_code_194', 'wasm_code_195',
                'wasm_code_196', 'wasm_code_197', 'wasm_code_198',
                'wasm_code_199', 'wasm_code_200', 'wasm_code_201',
                'wasm_code_202', 'wasm_code_203', 'wasm_code_204',
                'wasm_code_205', 'wasm_code_206', 'wasm_code_207',
                'wasm_code_208', 'wasm_code_209', 'wasm_code_210',
                'wasm_code_211', 'wasm_code_212', 'wasm_code_213',
                'wasm_code_214', 'wasm_code_215', 'wasm_code_216',
                'wasm_code_217', 'wasm_code_218', 'wasm_code_219',
                'wasm_code_220', 'wasm_code_221', 'wasm_code_222',
                'wasm_code_223', 'wasm_code_224', 'wasm_code_225',
                'wasm_code_226', 'wasm_code_227', 'wasm_code_228',
                'wasm_code_229', 'wasm_code_230', 'wasm_code_231',
                'wasm_code_232', 'wasm_code_233', 'wasm_code_234',
                'wasm_code_235', 'wasm_code_236', 'wasm_code_237',
                'wasm_code_238', 'wasm_code_239', 'wasm_code_240',
                'wasm_code_241', 'wasm_code_242', 'wasm_code_243',
                'wasm_code_244', 'wasm_code_245', 'wasm_code_246',
                'wasm_code_247', 'wasm_code_248', 'wasm_code_249',
                'wasm_code_250', 'wasm_code_251', 'wasm_code_252',
                'wasm_code_253', 'wasm_code_254', 'wasm_code_255']).
-define(NAME_TUPLE, {'wasm_code_0', 'wasm_code_1', 'wasm_code_2', 'wasm_code_3',
                     'wasm_code_4', 'wasm_code_5', 'wasm_code_6', 'wasm_code_7',
                     'wasm_code_8', 'wasm_code_9', 'wasm_code_10',
                     'wasm_code_11', 'wasm_code_12', 'wasm_code_13',
                     'wasm_code_14', 'wasm_code_15', 'wasm_code_16',
                     'wasm_code_17', 'wasm_code_18', 'wasm_code_19',
                     'wasm_code_20', 'wasm_code_21', 'wasm_code_22',
                     'wasm_code_23', 'wasm_code_24', 'wasm_code_25',
                     'wasm_code_26', 'wasm_code_27', 'wasm_code_28',
                     'wasm_code_29', 'wasm_code_30', 'wasm_code_31',
                     'wasm_code_32', 'wasm_code_33', 'wasm_code_34',
                     'wasm_code_35', 'wasm_code_36', 'wasm_code_37',
                     'wasm_code_38', 'wasm_code_39', 'wasm_code_40',
                     'wasm_code_41', 'wasm_code_42', 'wasm_code_43',
                     'wasm_code_44', 'wasm_code_45', 'wasm_code_46',
                     'wasm_code_47', 'wasm_code_48', 'wasm_code_49',
                     'wasm_code_50', 'wasm_code_51', 'wasm_code_52',
                     'wasm_code_53', 'wasm_code_54', 'wasm_code_55',
                     'wasm_code_56', 'wasm_code_57', 'wasm_code_58',
                     'wasm_code_59', 'wasm_code_60', 'wasm_code_61',
                     'wasm_code_62', 'wasm_code_63', 'wasm_code_64',
                     'wasm_code_65', 'wasm_code_66', 'wasm_code_67',
                     'wasm_code_68', 'wasm_code_69', 'wasm_code_70',
                     'wasm_code_71', 'wasm_code_72', 'wasm_code_73',
                     'wasm_code_74', 'wasm_code_75', 'wasm_code_76',
                     'wasm_code_77', 'wasm_code_78', 'wasm_code_79',
                     'wasm_code_80', 'wasm_code_81', 'wasm_code_82',
                     'wasm_code_83', 'wasm_code_84', 'wasm_code_85',
                     'wasm_code_86', 'wasm_code_87', 'wasm_code_88',
                     'wasm_code_89', 'wasm_code_90', 'wasm_code_91',
                     'wasm_code_92', 'wasm_code_93', 'wasm_code_94',
                     'wasm_code_95', 'wasm_code_96', 'wasm_code_97',
                     'wasm_code_98', 'wasm_code_99', 'wasm_code_100',
                     'wasm_code_101', 'wasm_code_102', 'wasm_code_103',
                     'wasm_code_104', 'wasm_code_105', 'wasm_code_106',
                     'wasm_code_107', 'wasm_code_108', 'wasm_code_109',
                     'wasm_code_110', 'wasm_code_111', 'wasm_code_112',
                     'wasm_code_113', 'wasm_code_114', 'wasm_code_115',
                     'wasm_code_116', 'wasm_code_117', 'wasm_code_118',
                     'wasm_code_119', 'wasm_code_120', 'wasm_code_121',
                     'wasm_code_122', 'wasm_code_123', 'wasm_code_124',
                     'wasm_code_125', 'wasm_code_126', 'wasm_code_127',
                     'wasm_code_128', 'wasm_code_129', 'wasm_code_130',
                     'wasm_code_131', 'wasm_code_132', 'wasm_code_133',
                     'wasm_code_134', 'wasm_code_135', 'wasm_code_136',
                     'wasm_code_137', 'wasm_code_138', 'wasm_code_139',
                     'wasm_code_140', 'wasm_code_141', 'wasm_code_142',
                     'wasm_code_143', 'wasm_code_144', 'wasm_code_145',
                     'wasm_code_146', 'wasm_code_147', 'wasm_code_148',
                     'wasm_code_149', 'wasm_code_150', 'wasm_code_151',
                     'wasm_code_152', 'wasm_code_153', 'wasm_code_154',
                     'wasm_code_155', 'wasm_code_156', 'wasm_code_157',
                     'wasm_code_158', 'wasm_code_159', 'wasm_code_160',
                     'wasm_code_161', 'wasm_code_162', 'wasm_code_163',
                     'wasm_code_164', 'wasm_code_165', 'wasm_code_166',
                     'wasm_code_167', 'wasm_code_168', 'wasm_code_169',
                     'wasm_code_170', 'wasm_code_171', 'wasm_code_172',
                     'wasm_code_173', 'wasm_code_174', 'wasm_code_175',
                     'wasm_code_176', 'wasm_code_177', 'wasm_code_178',
                     'wasm_code_179', 'wasm_code_180', 'wasm_code_181',
                     'wasm_code_182', 'wasm_code_183', 'wasm_code_184',
                     'wasm_code_185', 'wasm_code_186', 'wasm_code_187',
                     'wasm_code_188', 'wasm_code_189', 'wasm_code_190',
                     'wasm_code_191', 'wasm_code_192', 'wasm_code_193',
                     'wasm_code_194', 'wasm_code_195', 'wasm_code_196',
                     'wasm_code_197', 'wasm_code_198', 'wasm_code_199',
                     'wasm_code_200', 'wasm_code_201', 'wasm_code_202',
                     'wasm_code_203', 'wasm_code_204', 'wasm_code_205',
                     'wasm_code_206', 'wasm_code_207', 'wasm_code_208',
                     'wasm_code_209', 'wasm_code_210', 'wasm_code_211',
                     'wasm_code_212', 'wasm_code_213', 'wasm_code_214',
                     'wasm_code_215', 'wasm_code_216', 'wasm_code_217',
                     'wasm_code_218', 'wasm_code_219', 'wasm_code_220',
                     'wasm_code_221', 'wasm_code_222', 'wasm_code_223',
                     'wasm_code_224', 'wasm_code_225', 'wasm_code_226',
                     'wasm_code_227', 'wasm_code_228', 'wasm_code_229',
                     'wasm_code_230', 'wasm_code_231', 'wasm_code_232',
                     'wasm_code_233', 'wasm_code_234', 'wasm_code_235',
                     'wasm_code_236', 'wasm_code_237', 'wasm_code_238',
                     'wasm_code_239', 'wasm_code_240', 'wasm_code_241',
                     'wasm_code_242', 'wasm_code_243', 'wasm_code_244',
                     'wasm_code_245', 'wasm_code_246', 'wasm_code_247',
                     'wasm_code_248', 'wasm_code_249', 'wasm_code_250',
                     'wasm_code_251', 'wasm_code_252', 'wasm_code_253',
                     'wasm_code_254', 'wasm_code_255'}).

%% Owned by the supervisor, so a crash here does not take the record of what is
%% loaded with it. Same reason as `wasm_holders': an ETS table dies with the
%% process that created it, and a manager that created its own would come back
%% believing no code was resident while modules were still loaded.
-define(TAB, wasm_code_slots).

%% How many times each module has been called, until it is hot enough to
%% compile. Its own table rather than a row shape in `?TAB': every reader of
%% `?TAB' walks the whole thing, and a counter row would have to be skipped by
%% each of them.
-define(CALLS, wasm_code_calls).

%% The slot each key is loading into or loaded in, so that finding a key is a
%% lookup rather than a walk over every row: `resident_module/1' runs on every
%% call that has no slot yet. Written only by the manager, next to each row that
%% changes the key a slot holds, and read by anyone, who checks the row agrees.
-define(KEYS, wasm_code_slot_keys).

%% Why the compiles that did not happen did not happen, newest last, bounded.
%% An `ordered_set' keyed by a sequence the caller supplies, so two compilers
%% recording at once are two independent inserts and never a read-modify-write.
-define(DIAG, wasm_code_diag).
-define(DIAG_ROWS, 64).

%% One row per configured cache directory: the answer to "may this path be
%% used", worked out once and then read without asking anybody.
%%
%% Its own table and **not a row shape in `?TAB'**, for a reason worth stating:
%% `init/1' below folds `?TAB' with clauses that match a four-element slot row,
%% so a row of any other shape there crashes this manager at startup and takes
%% the JIT subtree with it.
-define(PATHS, wasm_code_cache_paths).
%% Which functions the code in each slot holds, by name: `{Name, Gen, Indexes}'.
%% Written when the code is published, read by `wasm_jit:compiled_functions/1';
%% a row whose generation is not the slot's describes code that has gone.
-define(FUNS, wasm_code_slot_functions).

%% The units of a group past its head, by the head: `{Head, [Follower]}'. A
%% follower's own row says `{follower, Head}'. Its own table, for the reason
%% `?PATHS' gives.
-define(GROUPS, wasm_code_slot_groups).

%% How long a caller waits for a path to be judged. Generous, because the work
%% is a walk up a path and a `make_dir', and a caller that gives up answers
%% "no cache this time" rather than failing: the row is still filled by
%% whoever is doing the work, and the next call finds it.
-define(VERDICT_TIMEOUT, 30_000).

%% One counter per slot, holding the number of calls currently inside its code,
%% plus `?EXCL' while the manager is replacing it. Published in `persistent_term'
%% the way `wasm_engine' publishes its counters, because every process that
%% enters compiled code has to reach it without asking anybody.
%%
%% This is the same shape `wasm_heap' uses for execution leases, and for the
%% same reason: a call lease is on the call path, and a round trip there costs
%% more than the thing it guards. Measured at 5.8 us through the manager against
%% about 20 ns here.
-define(PT_COUNTERS, {?MODULE, counters}).
-define(EXCL, (1 bsl 32)).

%% `{Name, Gen, State, Leases}'.
%%
%% `State' is `free', `{loading, Key}' while somebody is compiling into it, or
%% `{resident, Key}' once the code is loaded. The three are not the same and
%% treating the first two alike is how a caller ends up running the slot's
%% *previous* occupant: the row named the new key before the new binary
%% existed.
%%
%% `Gen' is bumped on every reservation and is what a loading token carries.
%% Addressing `publish/1' by key rather than by generation would let a slow
%% compiler publish over a later reservation of the same key.
%%
%% `Leases' is a map from lease to the pid holding it, so a holder that dies is
%% noticed.
%%
%% The monitor index runs both ways. A `DOWN' arrives with the reference, and a
%% release arrives with the lease, and both have to find the other: without
%% `refs' a released lease left its monitor behind for ever, so the manager
%% accumulated one monitor per lease it had ever handed out.
%%
%% Neither map lives in the table. A monitor belongs to *this* process and is
%% meaningless after a restart, which is why `init/1' re-monitors from the rows
%% rather than reading references back.
%% `loading' monitors whoever holds a reservation. A compiler killed mid-flight
%% would otherwise hold the slot exclusively for the life of the node, taking it
%% out of the pool for good, so its `DOWN' aborts the reservation.
-record(state, {monitors = #{} :: #{reference() => {key(), lease()}},
                refs     = #{} :: #{{key(), lease()} => reference()},
                loading  = #{} :: #{reference() => token()},
                %% The bad value currently in force for each configuration
                %% key, if any. One entry per key and not a set of values: a set
                %% would retain everything anyone ever mistyped for the life of
                %% the node.
                bad_cfg  = #{}  :: #{atom() => {bad, term()}},
                %% Heap words admitted and not yet given back, and who is
                %% holding them. Monitored, because a compiler that dies must
                %% not take the node's budget with it.
                spent    = 0    :: non_neg_integer(),
                holders  = #{}  :: #{reference() => {pid(), pos_integer()}}}).

%%% ----------------------------------------------------------------- api ---

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc "Create the slot table. Called by the supervisor, before the manager.".
-spec ensure_table() -> ok.
ensure_table() ->
    case ets:info(?TAB, name) of
        undefined ->
            ?TAB = ets:new(?TAB, [named_table, public, set, {read_concurrency, true}]),
            [true = ets:insert(?TAB, {N, 0, free, #{}}) || N <- ?NAMES],
            ok;
        _ -> ok
    end,
    case ets:info(?CALLS, name) of
        undefined ->
            ?CALLS = ets:new(?CALLS, [named_table, public, set,
                                      {write_concurrency, true}]),
            ok;
        _ -> ok
    end,
    case ets:info(?KEYS, name) of
        undefined ->
            ?KEYS = ets:new(?KEYS, [named_table, public, set,
                                    {read_concurrency, true}]),
            ok;
        _ -> ok
    end,
    case ets:info(?DIAG, name) of
        undefined ->
            ?DIAG = ets:new(?DIAG, [named_table, public, ordered_set,
                                    {write_concurrency, true}]),
            ok;
        _ -> ok
    end,
    case ets:info(?PATHS, name) of
        undefined ->
            ?PATHS = ets:new(?PATHS, [named_table, public, set,
                                      {read_concurrency, true}]),
            ok;
        _ -> ok
    end,
    case ets:info(?FUNS, name) of
        undefined ->
            ?FUNS = ets:new(?FUNS, [named_table, public, set,
                                    {read_concurrency, true}]),
            ok;
        _ -> ok
    end,
    case ets:info(?GROUPS, name) of
        undefined ->
            ?GROUPS = ets:new(?GROUPS, [named_table, public, set,
                                        {read_concurrency, true}]),
            ok;
        _ -> ok
    end,
    ensure_counters().

-doc """
Record why one compile did not happen.

`Seq` comes from the caller, which holds a node-wide `atomics` counter, so this
is one insert and never a read-modify-write: two compilers recording at the same
moment cannot lose each other's row.

`Reason` must already be normalised. Nothing here bounds it, and the OTP
compiler's diagnostics and an exit reason's stacktrace are both unbounded.

A no-op when the table is not there, which is what a node that loaded these
modules without restarting the application has. Reporting a failure must never
be a failure.
""".
-spec record_diagnostic(pos_integer(), atom(), term(), term()) -> ok.
record_diagnostic(Seq, Outcome, Key, Reason) ->
    case ets:whereis(?DIAG) of
        undefined -> ok;
        _ ->
            true = ets:insert(?DIAG, {Seq, Outcome, Key, Reason,
                                      erlang:system_time(second)}),
            trim()
    end.

%% Oldest first out, and deleting a key another process has already taken is a
%% no-op, so two trims at once cost a wasted lookup and nothing else.
trim() ->
    case ets:info(?DIAG, size) > ?DIAG_ROWS of
        false -> ok;
        true ->
            case ets:first(?DIAG) of
                '$end_of_table' -> ok;
                K -> true = ets:delete(?DIAG, K), trim()
            end
    end.

-doc "Every recorded diagnostic, oldest first. `[]` when the table is absent.".
-spec diagnostics() -> [{atom(), term(), term()}].
diagnostics() ->
    case ets:whereis(?DIAG) of
        undefined -> [];
        _ -> [{O, K, R} || {_Seq, O, K, R, _At} <- ets:tab2list(?DIAG)]
    end.

-doc """
Take `Words` of the node's compile budget, or say it is not there.

A per-process heap ceiling bounds one compiler. Sixteen of them, each under it,
is still not a bound on the node, and sixteen is how many may run at once. This
is the other half: one budget the whole node draws on, in heap words, the same
unit as the per-compiler ceiling. A compile reserves the ceiling it will be held
to, so the aggregate is a sum of quantities the VM itself enforces at every
collection rather than a prediction of any kind.

`{error, busy}` means interpret and ask again later, exactly as a full slot pool
does. It is not an error and nothing is queued: a caller that waited would be
holding the unit IR it was admitted to compile while it waited.

The reservation is monitored, so a compiler that is killed gives its words back
without anything having to notice. `Budget` of 0 means no budget and answers
`ok` without taking anything, so an embedder who sets nothing pays one map
lookup and no server call.
""".
-spec acquire(pos_integer(), non_neg_integer()) -> ok | {error, busy}.
acquire(_Words, 0) -> ok;
acquire(Words, Budget) ->
    case whereis(?MODULE) of
        undefined -> ok;
        _ -> gen_server:call(?MODULE, {acquire, Words, Budget})
    end.

-doc "Give back whatever this process is holding. Safe when it holds nothing.".
-spec release_budget() -> ok.
release_budget() ->
    case whereis(?MODULE) of
        undefined -> ok;
        _ -> gen_server:call(?MODULE, release_budget)
    end.

-doc "Words currently admitted and not yet given back. For tests.".
-spec budget() -> non_neg_integer().
budget() ->
    case whereis(?MODULE) of
        undefined -> 0;
        _ -> gen_server:call(?MODULE, budget)
    end.

-doc """
Say what resolving `compile_max_heap_words` produced, and warn once if it is bad.

Told about **every** resolution and not only the failures. Without the good
ones, a value that is bad, then corrected, then mistyped the same way again
would stay silent the second time, because nothing would have told this server
the condition had cleared.

The warning is emitted *here*, inside the call, rather than by a caller acting
on a `first` reply: a caller can die between the reply and the `logger` call,
and this server would then be holding a value it believes was reported and
nobody ever saw. Exactly-once needs the decision and the saying to be the same
serialised step.

So: **once per uninterrupted occurrence of the same bad value.** Bad A three
times warns once; bad A, valid, bad A warns twice; bad A then bad B warns twice.
A manager restart re-arms it, since the held value lives in `#state{}`, and that
is right: a restarted manager has not complained about anything.

Deliberately not a diagnostics-ring row. The ring's sixty-four entries answer
"why did the last compiles that did not happen not happen", and a mistyped
environment key is not a compile that did not happen. Spending rows on it would
evict real refusals.
""".
-spec observe_config(ok | {bad, term()}) -> ok.
observe_config(What) -> observe_config(compile_max_heap_words, What).

-doc """
As `observe_config/1`, for a named configuration key.

There is more than one key now, and they must not clear each other: a valid
ceiling observation that reset the budget's held value would make the budget
warn again on its next resolution, and the "once per uninterrupted occurrence"
contract would hold for neither.
""".
-spec observe_config(atom(), ok | {bad, term()}) -> ok.
observe_config(Key, What) ->
    case whereis(?MODULE) of
        undefined -> ok;
        _ -> gen_server:call(?MODULE, {observe_config, Key, What})
    end.

-doc "Forget them. The caller's sequence is deliberately not reset with them.".
-spec clear_diagnostics() -> ok.
clear_diagnostics() ->
    case ets:whereis(?DIAG) of
        undefined -> ok;
        _ -> true = ets:delete_all_objects(?DIAG), ok
    end.

%% Separate from the table's own guard: the counters are a different resource
%% and a table that already exists says nothing about whether they do.
ensure_counters() ->
    case persistent_term:get(?PT_COUNTERS, undefined) of
        undefined ->
            persistent_term:put(?PT_COUNTERS,
                                atomics:new(length(?NAMES), [{signed, false}]));
        _ -> ok
    end,
    ok.

counters() -> persistent_term:get(?PT_COUNTERS).

-doc """
Reserve a slot for `Key`, held by `Lease` on behalf of `Owner`.

Four answers, and they are four situations rather than two:

- `{compile, Name, Token}`: the slot is yours, empty, and held exclusively
  until you `publish/1` or `abort/1`. Nothing can enter it meanwhile.
- `{resident, Name}`: already loaded. A lease was added; nothing was reloaded.
- `loading`: somebody else is filling this key in. **Interpret.** Waiting on
  another process's compilation is a latency hazard and interpreting is always
  correct.
- `{error, no_slot}`: every slot is held. Interpret.

`Owner` is monitored for the duration of the reservation as well as for the
lease, so a compiler that dies does not hold the slot for ever.
""".
-spec claim_loading(key(), lease(), pid()) ->
          {compile, module(), token()} | {resident, module()}
        | loading | {error, no_slot}.
claim_loading(Key, Lease, Owner) ->
    claim_loading(Key, Lease, Owner, any).

-doc """
As `claim_loading/3`, saying which pool the code may go into: `any` for the
first `?GENERAL` slots, which take any unit, or `small` for a unit small enough
for the others as well, which are tried first.
""".
-spec claim_loading(key(), lease(), pid(), any | small) ->
          {compile, module(), token()} | {resident, module()}
        | loading | {error, no_slot}.
claim_loading(Key, Lease, Owner, Class) ->
    gen_server:call(?MODULE, {claim_loading, Key, Lease, Owner, Class}).

-doc """
As `claim_loading/3`, for one slot named by index from 1, which is the only
one compiled code built ahead of time can load into.

`Key` resident anywhere is a lease on it and `{resident, Name}`, and loading
anywhere is `loading`, exactly as `claim_loading/3` answers: one key never
has two rows. Otherwise the slot is taken only when it holds nothing, or
holds code nobody has a lease on; anything else is `slot_busy`.
""".
-spec claim_slot(key(), pos_integer(), lease(), pid()) ->
          {resident, module()} | loading | slot_busy
          | {compile, module(), token()}.
claim_slot(Key, Slot, Lease, Owner) ->
    gen_server:call(?MODULE, {claim_slot, Key, Slot, Lease, Owner}).

-doc """
Finish a reservation, after `code:load_binary/3` has succeeded.

Answers `stale` when the slot has moved on to a later reservation, which is what
the generation in the token is for: a compiler slow enough to be overtaken must
not publish over whatever took its place.
""".
-spec publish(token()) -> ok | stale.
publish(Token) -> gen_server:call(?MODULE, {publish, Token}).

-doc "As `publish/1`, recording the function indexes the code holds.".
-spec publish(token(), [non_neg_integer()]) -> ok | stale.
publish({Name, Gen} = Token, Functions) ->
    case publish(Token) of
        ok -> true = ets:insert(?FUNS, {Name, Gen, Functions}), ok;
        stale -> stale
    end.

-doc """
The function indexes the code in slot `Name` holds, as published, or `error`
when the slot holds nothing or code published without them.
""".
-spec functions(module()) -> {ok, [non_neg_integer()]} | error.
functions(Name) ->
    case {ets:lookup(?TAB, Name), ets:lookup(?FUNS, Name)} of
        {[{Name, Gen, {resident, _}, _}], [{Name, Gen, Fs}]} -> {ok, Fs};
        _ -> error
    end.

-doc """
Give up a reservation. The slot goes back to the pool, and so do the
followers of a group's head.
""".
-spec abort(token()) -> ok.
abort(Token) -> gen_server:call(?MODULE, {abort, Token}).

-doc """
Add `N` slots to the reservation `Token` names, as the rest of its group.

A module compiled into several units is one group: the head, the slot the
reservation already holds, and followers. The units call each other
directly, by module name, without the stamp check `invoke/6` makes, so they
are claimed, published and reclaimed together and never one at a time.
Each follower is held exclusively until `publish_group/2` or
`abort_group/1`, as the head is. Takes any slot that takes any unit.

`{error, no_slot}` when there are not `N` to take; the head's reservation
is left as it was.
""".
-spec claim_followers(token(), pos_integer()) ->
          {ok, [module()]} | {error, no_slot}.
claim_followers(Token, N) ->
    gen_server:call(?MODULE, {claim_followers, Token, N}).

-doc """
As `claim_slot/4`, for a group: the head in the first of `Slots`, by index
from 1, and followers in the rest, which is what a unit file of several
units was built for.

`Key` resident or loading anywhere answers as `claim_slot/4` does.
Otherwise every slot is taken, when each holds nothing or code nobody has a
lease on, or the answer is `slot_busy`. A claim that fails part of the way
leaves the slots it had already taken empty, unloading the idle code they
held: a head left without its followers would call slots that may hold
another module's code.
""".
-spec claim_slots(key(), [pos_integer(), ...], lease(), pid()) ->
          {resident, module()} | loading | slot_busy
          | {compile, [module()], token()}.
claim_slots(Key, Slots, Lease, Owner) ->
    gen_server:call(?MODULE, {claim_slots, Key, Slots, Lease, Owner}).

-doc """
Publish a group: the head as `publish/2` does, recording every function the
group holds, and its followers with it. Load every unit first.
""".
-spec publish_group(token(), [non_neg_integer()]) -> ok | stale.
publish_group(Token, Functions) -> publish(Token, Functions).

-doc "Give up a group's reservation, head and followers.".
-spec abort_group(token()) -> ok.
abort_group(Token) -> abort(Token).

-doc "The slots of the group headed by `Head`, past it; `[]` for one unit.".
-spec followers(module()) -> [module()].
followers(Head) ->
    case ets:lookup(?GROUPS, Head) of
        [{Head, Fs}] -> Fs;
        [] -> []
    end.

-doc "Another lease on a slot already claimed for `Key`.".
-spec lease(key(), lease(), pid()) -> ok | {error, not_resident}.
lease(Key, Lease, Owner) -> gen_server:call(?MODULE, {lease, Key, Lease, Owner}).

-doc """
Give up one lease. The slot becomes reusable when the last one goes, and not
before: an instance lease released while a call is still running leaves the
code exactly where it is.
""".
-spec release(key(), lease()) -> ok.
release(Key, Lease) -> gen_server:call(?MODULE, {release, Key, Lease}).

-doc """
Take a call lease on a slot, by the module name `claim/3` answered with.

This is the one on the call path, so it is an `atomics` increment and not a
message: about 20 ns against the 5.8 us a manager round trip costs. It names
the *slot* rather than the key, because "do not replace this code while I am
inside it" is a property of the slot.

Answers `stale` rather than waiting when the slot is held exclusively, which is
a reservation in progress. Interpret in that case.

Pair it with `release_call/1` under `try ... after`, so a throw still gives it
back. A process killed outright leaves the count raised and that slot is then
never reused, which costs speed and never safety: a caller who cannot get a
slot interprets instead, which is what this module is built to do.
""".
-spec lease_call(module()) -> ok | stale.
lease_call(Name) -> take(counters(), slot_index(Name)).

-doc """
Take a call lease and check that the slot still holds the code you meant.

The counter protects the *slot*; it says nothing about which module is in it.
A caller that remembered a name can be overtaken by a reuse between remembering
and leasing, and would then run somebody else's code. This takes the lease
first, so nothing can change underneath the check, and gives it back if the
answer is no.
""".
-spec lease_call(module(), key()) -> {ok, non_neg_integer()} | stale.
lease_call(Name, Key) ->
    Ref = counters(),
    Idx = slot_index(Name),
    case take(Ref, Idx) of
        stale -> stale;
        ok ->
            case row(Name) of
                {Gen, {resident, Key}} -> {ok, Gen};
                _ -> atomics:sub(Ref, Idx, 1), stale
            end
    end.

%% The generation as well as the state. The generation is what generated code
%% is built against, so a caller has to hand it on: see `wasm_core:module/6`.
row(Name) ->
    case ets:lookup(?TAB, Name) of
        [{_N, Gen, St, _L}] -> {Gen, St};
        [] -> undefined
    end.

%% Never waits. The exclusive hold used to last one `code:soft_purge/1' and
%% spinning on it terminated; a *reservation* holds it for as long as a
%% compilation takes, and blocking a call on somebody else's compilation is a
%% latency hazard. So a caller that cannot get in is told so and interprets,
%% which is what this module exists to make possible.
take(Ref, Idx) ->
    case atomics:add_get(Ref, Idx, 1) >= ?EXCL of
        false -> ok;
        true -> atomics:sub(Ref, Idx, 1), stale
    end.

-doc """
The counter and index a slot's call lease uses, resolved once.

`lease_call/2` looks both up on every call, and so does `release_call/1`: a
`persistent_term:get` and a name-to-index dispatch, four times across a call
that may be a few hundred nanoseconds. They are fixed for the life of a slot
name, so a caller that will enter the same code repeatedly resolves them once
and uses `lease_at/2` and `release_at/2`.
""".
-spec lease_ref(module()) -> {atomics:atomics_ref(), pos_integer()}.
lease_ref(Name) -> {counters(), slot_index(Name)}.

-doc """
Take a call lease on an already-resolved slot.

The same counter `lease_call/2` takes, without the row lookup that checks which
key the slot holds. That check is for a caller which remembered a slot and was
overtaken by a reuse, and it is not the only thing standing in the way: generated
code refuses a caller whose stamp is not the one it was built for. A caller whose
stamp is the module's own content hash therefore does not need the row, because
another module's code cannot match that hash. A caller identified by a
`reference()` has no stamp but the slot generation, which only the row can give,
and keeps using `lease_call/2`.
""".
-spec lease_at(atomics:atomics_ref(), pos_integer()) -> ok | stale.
lease_at(Ref, Idx) -> take(Ref, Idx).

-doc "Give back a lease taken with `lease_at/2`.".
-spec release_at(atomics:atomics_ref(), pos_integer()) -> ok.
release_at(Ref, Idx) -> atomics:sub(Ref, Idx, 1).

-doc "Give back a call lease.".
-spec release_call(module()) -> ok.
release_call(Name) ->
    atomics:sub(counters(), slot_index(Name), 1).

%% Written out rather than derived, for the same reason `?NAMES' is: this
%% module's whole safety argument is that you can read what it does with atoms.
%% `wasm_code_slots_SUITE' asserts these agree with `?NAMES', so the two cannot
%% drift.
slot_index('wasm_code_0') -> 1;
slot_index('wasm_code_1') -> 2;
slot_index('wasm_code_2') -> 3;
slot_index('wasm_code_3') -> 4;
slot_index('wasm_code_4') -> 5;
slot_index('wasm_code_5') -> 6;
slot_index('wasm_code_6') -> 7;
slot_index('wasm_code_7') -> 8;
slot_index('wasm_code_8') -> 9;
slot_index('wasm_code_9') -> 10;
slot_index('wasm_code_10') -> 11;
slot_index('wasm_code_11') -> 12;
slot_index('wasm_code_12') -> 13;
slot_index('wasm_code_13') -> 14;
slot_index('wasm_code_14') -> 15;
slot_index('wasm_code_15') -> 16;
slot_index('wasm_code_16') -> 17;
slot_index('wasm_code_17') -> 18;
slot_index('wasm_code_18') -> 19;
slot_index('wasm_code_19') -> 20;
slot_index('wasm_code_20') -> 21;
slot_index('wasm_code_21') -> 22;
slot_index('wasm_code_22') -> 23;
slot_index('wasm_code_23') -> 24;
slot_index('wasm_code_24') -> 25;
slot_index('wasm_code_25') -> 26;
slot_index('wasm_code_26') -> 27;
slot_index('wasm_code_27') -> 28;
slot_index('wasm_code_28') -> 29;
slot_index('wasm_code_29') -> 30;
slot_index('wasm_code_30') -> 31;
slot_index('wasm_code_31') -> 32;
slot_index('wasm_code_32') -> 33;
slot_index('wasm_code_33') -> 34;
slot_index('wasm_code_34') -> 35;
slot_index('wasm_code_35') -> 36;
slot_index('wasm_code_36') -> 37;
slot_index('wasm_code_37') -> 38;
slot_index('wasm_code_38') -> 39;
slot_index('wasm_code_39') -> 40;
slot_index('wasm_code_40') -> 41;
slot_index('wasm_code_41') -> 42;
slot_index('wasm_code_42') -> 43;
slot_index('wasm_code_43') -> 44;
slot_index('wasm_code_44') -> 45;
slot_index('wasm_code_45') -> 46;
slot_index('wasm_code_46') -> 47;
slot_index('wasm_code_47') -> 48;
slot_index('wasm_code_48') -> 49;
slot_index('wasm_code_49') -> 50;
slot_index('wasm_code_50') -> 51;
slot_index('wasm_code_51') -> 52;
slot_index('wasm_code_52') -> 53;
slot_index('wasm_code_53') -> 54;
slot_index('wasm_code_54') -> 55;
slot_index('wasm_code_55') -> 56;
slot_index('wasm_code_56') -> 57;
slot_index('wasm_code_57') -> 58;
slot_index('wasm_code_58') -> 59;
slot_index('wasm_code_59') -> 60;
slot_index('wasm_code_60') -> 61;
slot_index('wasm_code_61') -> 62;
slot_index('wasm_code_62') -> 63;
slot_index('wasm_code_63') -> 64;
slot_index('wasm_code_64') -> 65;
slot_index('wasm_code_65') -> 66;
slot_index('wasm_code_66') -> 67;
slot_index('wasm_code_67') -> 68;
slot_index('wasm_code_68') -> 69;
slot_index('wasm_code_69') -> 70;
slot_index('wasm_code_70') -> 71;
slot_index('wasm_code_71') -> 72;
slot_index('wasm_code_72') -> 73;
slot_index('wasm_code_73') -> 74;
slot_index('wasm_code_74') -> 75;
slot_index('wasm_code_75') -> 76;
slot_index('wasm_code_76') -> 77;
slot_index('wasm_code_77') -> 78;
slot_index('wasm_code_78') -> 79;
slot_index('wasm_code_79') -> 80;
slot_index('wasm_code_80') -> 81;
slot_index('wasm_code_81') -> 82;
slot_index('wasm_code_82') -> 83;
slot_index('wasm_code_83') -> 84;
slot_index('wasm_code_84') -> 85;
slot_index('wasm_code_85') -> 86;
slot_index('wasm_code_86') -> 87;
slot_index('wasm_code_87') -> 88;
slot_index('wasm_code_88') -> 89;
slot_index('wasm_code_89') -> 90;
slot_index('wasm_code_90') -> 91;
slot_index('wasm_code_91') -> 92;
slot_index('wasm_code_92') -> 93;
slot_index('wasm_code_93') -> 94;
slot_index('wasm_code_94') -> 95;
slot_index('wasm_code_95') -> 96;
slot_index('wasm_code_96') -> 97;
slot_index('wasm_code_97') -> 98;
slot_index('wasm_code_98') -> 99;
slot_index('wasm_code_99') -> 100;
slot_index('wasm_code_100') -> 101;
slot_index('wasm_code_101') -> 102;
slot_index('wasm_code_102') -> 103;
slot_index('wasm_code_103') -> 104;
slot_index('wasm_code_104') -> 105;
slot_index('wasm_code_105') -> 106;
slot_index('wasm_code_106') -> 107;
slot_index('wasm_code_107') -> 108;
slot_index('wasm_code_108') -> 109;
slot_index('wasm_code_109') -> 110;
slot_index('wasm_code_110') -> 111;
slot_index('wasm_code_111') -> 112;
slot_index('wasm_code_112') -> 113;
slot_index('wasm_code_113') -> 114;
slot_index('wasm_code_114') -> 115;
slot_index('wasm_code_115') -> 116;
slot_index('wasm_code_116') -> 117;
slot_index('wasm_code_117') -> 118;
slot_index('wasm_code_118') -> 119;
slot_index('wasm_code_119') -> 120;
slot_index('wasm_code_120') -> 121;
slot_index('wasm_code_121') -> 122;
slot_index('wasm_code_122') -> 123;
slot_index('wasm_code_123') -> 124;
slot_index('wasm_code_124') -> 125;
slot_index('wasm_code_125') -> 126;
slot_index('wasm_code_126') -> 127;
slot_index('wasm_code_127') -> 128;
slot_index('wasm_code_128') -> 129;
slot_index('wasm_code_129') -> 130;
slot_index('wasm_code_130') -> 131;
slot_index('wasm_code_131') -> 132;
slot_index('wasm_code_132') -> 133;
slot_index('wasm_code_133') -> 134;
slot_index('wasm_code_134') -> 135;
slot_index('wasm_code_135') -> 136;
slot_index('wasm_code_136') -> 137;
slot_index('wasm_code_137') -> 138;
slot_index('wasm_code_138') -> 139;
slot_index('wasm_code_139') -> 140;
slot_index('wasm_code_140') -> 141;
slot_index('wasm_code_141') -> 142;
slot_index('wasm_code_142') -> 143;
slot_index('wasm_code_143') -> 144;
slot_index('wasm_code_144') -> 145;
slot_index('wasm_code_145') -> 146;
slot_index('wasm_code_146') -> 147;
slot_index('wasm_code_147') -> 148;
slot_index('wasm_code_148') -> 149;
slot_index('wasm_code_149') -> 150;
slot_index('wasm_code_150') -> 151;
slot_index('wasm_code_151') -> 152;
slot_index('wasm_code_152') -> 153;
slot_index('wasm_code_153') -> 154;
slot_index('wasm_code_154') -> 155;
slot_index('wasm_code_155') -> 156;
slot_index('wasm_code_156') -> 157;
slot_index('wasm_code_157') -> 158;
slot_index('wasm_code_158') -> 159;
slot_index('wasm_code_159') -> 160;
slot_index('wasm_code_160') -> 161;
slot_index('wasm_code_161') -> 162;
slot_index('wasm_code_162') -> 163;
slot_index('wasm_code_163') -> 164;
slot_index('wasm_code_164') -> 165;
slot_index('wasm_code_165') -> 166;
slot_index('wasm_code_166') -> 167;
slot_index('wasm_code_167') -> 168;
slot_index('wasm_code_168') -> 169;
slot_index('wasm_code_169') -> 170;
slot_index('wasm_code_170') -> 171;
slot_index('wasm_code_171') -> 172;
slot_index('wasm_code_172') -> 173;
slot_index('wasm_code_173') -> 174;
slot_index('wasm_code_174') -> 175;
slot_index('wasm_code_175') -> 176;
slot_index('wasm_code_176') -> 177;
slot_index('wasm_code_177') -> 178;
slot_index('wasm_code_178') -> 179;
slot_index('wasm_code_179') -> 180;
slot_index('wasm_code_180') -> 181;
slot_index('wasm_code_181') -> 182;
slot_index('wasm_code_182') -> 183;
slot_index('wasm_code_183') -> 184;
slot_index('wasm_code_184') -> 185;
slot_index('wasm_code_185') -> 186;
slot_index('wasm_code_186') -> 187;
slot_index('wasm_code_187') -> 188;
slot_index('wasm_code_188') -> 189;
slot_index('wasm_code_189') -> 190;
slot_index('wasm_code_190') -> 191;
slot_index('wasm_code_191') -> 192;
slot_index('wasm_code_192') -> 193;
slot_index('wasm_code_193') -> 194;
slot_index('wasm_code_194') -> 195;
slot_index('wasm_code_195') -> 196;
slot_index('wasm_code_196') -> 197;
slot_index('wasm_code_197') -> 198;
slot_index('wasm_code_198') -> 199;
slot_index('wasm_code_199') -> 200;
slot_index('wasm_code_200') -> 201;
slot_index('wasm_code_201') -> 202;
slot_index('wasm_code_202') -> 203;
slot_index('wasm_code_203') -> 204;
slot_index('wasm_code_204') -> 205;
slot_index('wasm_code_205') -> 206;
slot_index('wasm_code_206') -> 207;
slot_index('wasm_code_207') -> 208;
slot_index('wasm_code_208') -> 209;
slot_index('wasm_code_209') -> 210;
slot_index('wasm_code_210') -> 211;
slot_index('wasm_code_211') -> 212;
slot_index('wasm_code_212') -> 213;
slot_index('wasm_code_213') -> 214;
slot_index('wasm_code_214') -> 215;
slot_index('wasm_code_215') -> 216;
slot_index('wasm_code_216') -> 217;
slot_index('wasm_code_217') -> 218;
slot_index('wasm_code_218') -> 219;
slot_index('wasm_code_219') -> 220;
slot_index('wasm_code_220') -> 221;
slot_index('wasm_code_221') -> 222;
slot_index('wasm_code_222') -> 223;
slot_index('wasm_code_223') -> 224;
slot_index('wasm_code_224') -> 225;
slot_index('wasm_code_225') -> 226;
slot_index('wasm_code_226') -> 227;
slot_index('wasm_code_227') -> 228;
slot_index('wasm_code_228') -> 229;
slot_index('wasm_code_229') -> 230;
slot_index('wasm_code_230') -> 231;
slot_index('wasm_code_231') -> 232;
slot_index('wasm_code_232') -> 233;
slot_index('wasm_code_233') -> 234;
slot_index('wasm_code_234') -> 235;
slot_index('wasm_code_235') -> 236;
slot_index('wasm_code_236') -> 237;
slot_index('wasm_code_237') -> 238;
slot_index('wasm_code_238') -> 239;
slot_index('wasm_code_239') -> 240;
slot_index('wasm_code_240') -> 241;
slot_index('wasm_code_241') -> 242;
slot_index('wasm_code_242') -> 243;
slot_index('wasm_code_243') -> 244;
slot_index('wasm_code_244') -> 245;
slot_index('wasm_code_245') -> 246;
slot_index('wasm_code_246') -> 247;
slot_index('wasm_code_247') -> 248;
slot_index('wasm_code_248') -> 249;
slot_index('wasm_code_249') -> 250;
slot_index('wasm_code_250') -> 251;
slot_index('wasm_code_251') -> 252;
slot_index('wasm_code_252') -> 253;
slot_index('wasm_code_253') -> 254;
slot_index('wasm_code_254') -> 255;
slot_index('wasm_code_255') -> 256.

-doc """
Count one call on a module, and say whether it has reached `After`.

Counts per module rather than per instance: a workload of short-lived instances
would otherwise never get hot. The row is dropped the moment the threshold is
reached, so this costs an `ets:update_counter/3` during warmup and nothing at
all afterwards, and the table does not grow with every module ever seen.
""".
-spec hot(key(), pos_integer()) -> boolean().
hot(Identity, After) ->
    case ets:update_counter(?CALLS, Identity, {2, 1}, {Identity, 0}) >= After of
        false -> false;
        true -> true = ets:delete(?CALLS, Identity), true
    end.

-doc "How many calls are inside a slot's code. For tests.".
-spec calls_in(module()) -> non_neg_integer().
calls_in(Name) -> atomics:get(counters(), slot_index(Name)).

-doc """
The module `Key` is resident in, as a lookup rather than a listing.

On the path **every** tier-enabled call takes from an instance that has not yet
adopted, so it is two lookups, the key's index and then its row, and not a walk
over the 256 rows built for the caller to filter. Asking the gen_server instead cost 320
microseconds a call on a three-microsecond one.

It used to run only when a module was hot. `wasm_jit`'s `maybe_adopt` now asks it
first and consults the threshold only when the answer is `error`, because
whether code already exists and whether to start making some are two questions
and only the second wants pacing.
""".
-spec resident_module(key()) -> {ok, module()} | error.
resident_module(Key) ->
    case find(Key) of
        {ok, {N, _G, {resident, _}, _}} -> {ok, N};
        _ -> error
    end.

-doc """
The module `Key` is loaded into, without taking a lease.

Reading without claiming is the point: `wasm_jit:await/2` uses it to tell a
module that is still compiling from one that is ready, and claiming there would
take the free slot away from the compiler that is filling it.
""".
-spec lookup(key()) -> {ok, module()} | error.
lookup(Key) -> resident_module(Key).

-doc "Every slot name, in order. The complete set of atoms this module makes.".
-spec slots() -> [module()].
slots() -> ?NAMES.

-doc """
The slots a claim of one class may take, in order: `any` the general ones,
`small` every one.
""".
-spec slots(any | small) -> [module()].
slots(any) -> lists:sublist(?NAMES, ?GENERAL);
slots(small) -> ?NAMES.

-doc """
How many compilers may run at once: sixteen, fewer than the 64 slots that
take any unit. That pool grew to hold the units of a group, not to run more
compiles.

Not one for each slot. A compiler copies the instance it compiles, up to tens
of megabytes, and the small pool exists to hold many small units at once, not
to fill them all at once.
""".
-spec compilers() -> pos_integer().
compilers() -> ?COMPILERS.

-doc """
The slot a key prefers among the slots that take any unit, by index from 1:
where its compiled code goes when that slot is free.

A compiled module carries its slot's name, so code built for one slot loads
only into that slot. `wasm:precompile/2` builds a unit for this one, and a
group's head for this one and its other units for the slots after it.
""".
-spec home(key()) -> pos_integer().
home(Key) -> erlang:phash2(Key, ?GENERAL) + 1.

-doc "How many slots take any unit: the general pool, numbered first.".
-spec general() -> pos_integer().
general() -> ?GENERAL.

-doc """
The module name in one slot, by index.

`lists:nth/2` over the name list is fine where a slot is resolved once per
invocation and not where it is resolved per call, which is what re-entry from
the interpreter made it. A tuple index instead, and the tuple is a literal.
""".
-spec slot_module(pos_integer()) -> module().
slot_module(Slot) -> element(Slot, ?NAME_TUPLE).

-doc """
`{Name, Key, LeaseCount}` for every slot that holds a unit or a group's head.
A group's other units are left out; `followers/1` answers them.
""".
-spec resident() -> [{module(), key(), non_neg_integer()}].
resident() ->
    [{N, K, map_size(L)} || {N, _G, {resident, K}, L} <- ets:tab2list(?TAB)].

-doc """
The verdict for one cache directory, worked out once however many ask at once.

`Init` is a fun rather than a module and function **on purpose**: this server
must not name `wasm_code_cache`, because that module calls this one and a
static edge back would make another module cycle, and
`wasm_architecture_SUITE` asserts the exact set.

Serialising matters more than it looks. Creating a cache directory is
`make_dir`, then a chmod, and `make_dir` respects the umask: a second process
validating between the two sees a world-writable directory, refuses it, and
records that refusal for the life of the node. Running the whole of create,
chmod, check, validate, warn and record inside this call is what stops one
process reading another's half-built directory.

Nothing it can do is allowed to take this server down: any exception from
`Init` is caught and becomes a refusal, because a cache is an optimisation and
a stat that answered `eacces` must not restart the JIT subtree.
""".
-spec cache_verdict(term(), fun(() -> term())) -> term().
cache_verdict(Path, Init) ->
    gen_server:call(?MODULE, {cache_verdict, Path, Init}, ?VERDICT_TIMEOUT).

-doc "Forget every cache-directory verdict. For tests.".
-spec forget_cache_verdicts() -> ok.
forget_cache_verdicts() ->
    _ = ets:info(?PATHS, name) =/= undefined andalso ets:delete_all_objects(?PATHS),
    ok.

%%% -------------------------------------------------------------- server ---

init([]) ->
    ok = ensure_table(),
    %% Rebuild the monitors from the table, so a restart does not lose track of
    %% who is holding what. The rows outlive this process by design.
    {Ms, Rs} = lists:foldl(
           fun({_N, _G, free, _}, Acc) -> Acc;
              ({_N, _G, St, Leases}, Acc) ->
                   K = element(2, St),
                   maps:fold(fun(L, Pid, {A, B}) when is_pid(Pid) ->
                                     Ref = erlang:monitor(process, Pid),
                                     {A#{Ref => {K, L}}, B#{{K, L} => Ref}};
                                (_, _, A) -> A
                             end, Acc, Leases)
           end, {#{}, #{}}, ets:tab2list(?TAB)),
    %% A reservation does not survive the manager. Its owner was monitored by
    %% the process that just died, so nothing would ever abort it, and the slot
    %% would stay exclusively held for the life of the node. Freeing them here
    %% is safe because nothing has been loaded into them yet, by definition.
    [begin
         true = ets:insert(?TAB, {N, G, free, #{}}),
         ok = release_hold(N)
     end || {N, G, {loading, _}, _} <- ets:tab2list(?TAB)],
    %% And the followers of a reservation, for the same reason.
    Resident = [N || {N, _G, {resident, _}, _} <- ets:tab2list(?TAB)],
    [begin
         true = ets:insert(?TAB, {N, G, free, #{}}),
         ok = release_hold(N)
     end || {N, G, {follower, H}, _} <- ets:tab2list(?TAB),
            not lists:member(H, Resident)],
    [true = ets:delete(?GROUPS, H) || {H, _} <- ets:tab2list(?GROUPS),
                                      not lists:member(H, Resident)],
    %% The index is rebuilt from the rows, which are the record.
    true = ets:delete_all_objects(?KEYS),
    [true = ets:insert(?KEYS, {K, N})
     || {N, _G, {resident, K}, _} <- ets:tab2list(?TAB)],
    {ok, #state{monitors = Ms, refs = Rs}}.

%% **The re-read is the election.** A caller looked in `?PATHS', missed, and
%% queued here; by the time this runs, whoever was ahead of it in the queue may
%% already have filled the row. Without looking again, every queued caller runs
%% its own `Init': one `make_dir' attempt each, one uid probe each, and one
%% warning each for a single path, so "warned once per path" would quietly mean
%% "once per concurrent caller".
handle_call({cache_verdict, Path, Init}, _From, S) ->
    case ets:lookup(?PATHS, Path) of
        [{Path, Verdict}] ->
            {reply, Verdict, S};
        [] ->
            %% Nothing `Init' does may take this server down with it. A cache
            %% is an optimisation; a stat that answered `eacces' must not
            %% restart the JIT subtree.
            Verdict = try Init()
                      catch C:R -> {refused, {crashed, {C, R}}}
                      end,
            true = ets:insert(?PATHS, {Path, Verdict}),
            {reply, Verdict, S}
    end;

handle_call({observe_config, Key, What}, _From, #state{bad_cfg = C} = S) ->
    case {maps:get(Key, C, ok), What} of
        %% Unchanged, so it has already been said.
        {Same, Same} ->
            {reply, ok, S};
        {_, ok} ->
            {reply, ok, S#state{bad_cfg = maps:remove(Key, C)}};
        {_, {bad, Raw}} ->
            complain(Key, Raw),
            {reply, ok, S#state{bad_cfg = C#{Key => {bad, Raw}}}}
    end;
handle_call({acquire, Words, Budget}, {Pid, _}, #state{spent = Spent} = S) ->
    %% Admitted when there is room, and *always* admitted when nothing is out:
    %% a single request larger than the whole budget must still compile, or a
    %% budget set below one guest's hot set would refuse it for ever rather
    %% than bounding anything.
    case Spent + Words =< Budget orelse Spent =:= 0 of
        false ->
            {reply, {error, busy}, S};
        true ->
            Ref = erlang:monitor(process, Pid),
            {reply, ok, S#state{spent = Spent + Words,
                                holders = (S#state.holders)#{Ref => {Pid, Words}}}}
    end;
handle_call(release_budget, {Pid, _}, S) ->
    {reply, ok, give_back(Pid, S)};
handle_call(budget, _From, #state{spent = Spent} = S) ->
    {reply, Spent, S};
handle_call({claim_loading, Key, Lease, Owner}, From, S) ->
    handle_call({claim_loading, Key, Lease, Owner, any}, From, S);
handle_call({claim_loading, Key, Lease, Owner, Class}, _From, S) ->
    case find(Key) of
        %% Somebody else is filling this in. Interpret rather than wait.
        {ok, {_N, _G, {loading, _}, _}} ->
            {reply, loading, S};
        {ok, {Name, Gen, {resident, _} = St, Leases}} ->
            {reply, {resident, Name}, add(Name, Gen, St, Leases, Lease, Owner, S)};
        error ->
            reserve(Key, Class, Lease, Owner, S)
    end;

handle_call({claim_slot, Key, Slot, Lease, Owner}, _From, S) ->
    case find(Key) of
        {ok, {_N, _G, {loading, _}, _}} ->
            {reply, loading, S};
        {ok, {Name, Gen, {resident, _} = St, Leases}} ->
            {reply, {resident, Name}, add(Name, Gen, St, Leases, Lease, Owner, S)};
        error ->
            Name = slot_module(Slot),
            [{Name, _, St, L}] = ets:lookup(?TAB, Name),
            %% `reusable/1' reads only the counter, not the row, so a slot
            %% loading or leased for another key is ruled out here.
            Free = St =:= free orelse
                   (map_size(L) =:= 0 andalso element(1, St) =:= resident),
            case Free andalso reusable([Name]) of
                {ok, Name} -> take(Name, Key, Lease, Owner, S);
                _ -> {reply, slot_busy, S}
            end
    end;

handle_call({publish, {Name, Gen} = Token}, _From, S) ->
    case ets:lookup(?TAB, Name) of
        [{Name, Gen, {loading, Key}, Leases}] ->
            true = ets:insert(?TAB, {Name, Gen, {resident, Key}, Leases}),
            %% Only now. Until this line the code is not there, and a call lease
            %% taken before it would be a lease on the previous occupant. A
            %% follower's hold goes with its head's: nothing leases a follower,
            %% and its counter is what a reclaim reads.
            [ok = release_hold(F) || F <- followers(Name)],
            ok = release_hold(Name),
            {reply, ok, unwatch(Token, S)};
        _ ->
            {reply, stale, S}
    end;

handle_call({abort, {Name, Gen} = Token}, _From, S) ->
    case ets:lookup(?TAB, Name) of
        [{Name, Gen, {loading, Key}, Leases}] ->
            S1 = lists:foldl(fun(L, A) -> unmonitor(Key, L, A) end,
                             S, maps:keys(Leases)),
            true = ets:insert(?TAB, {Name, Gen, free, #{}}),
            true = ets:delete(?KEYS, Key),
            ok = disband(Name),
            ok = release_hold(Name),
            {reply, ok, unwatch(Token, S1)};
        _ ->
            {reply, ok, S}
    end;

handle_call({claim_followers, {Head, Gen}, N}, _From, S) ->
    case ets:lookup(?TAB, Head) of
        [{Head, Gen, {loading, _}, _}] ->
            case take_followers(Head, N, []) of
                {ok, Fs} ->
                    true = ets:insert(?GROUPS, {Head, followers(Head) ++ Fs}),
                    {reply, {ok, Fs}, S};
                error ->
                    {reply, {error, no_slot}, S}
            end;
        _ ->
            {reply, {error, no_slot}, S}
    end;

handle_call({claim_slots, Key, Slots, Lease, Owner}, _From, S) ->
    case find(Key) of
        {ok, {_N, _G, {loading, _}, _}} ->
            {reply, loading, S};
        {ok, {Name, Gen, {resident, _} = St, Leases}} ->
            {reply, {resident, Name},
             add(Name, Gen, St, Leases, Lease, Owner, S)};
        error ->
            [Head | Fs] = Names = [slot_module(X) || X <- Slots],
            case take_named(Names, []) of
                ok ->
                    {reply, {compile, Head, Token}, S1} =
                        take(Head, Key, Lease, Owner, S),
                    [ok = follow(F, Head) || F <- Fs],
                    Fs =/= [] andalso ets:insert(?GROUPS, {Head, Fs}),
                    {reply, {compile, Names, Token}, S1};
                error ->
                    {reply, slot_busy, S}
            end
    end;

handle_call({lease, Key, Lease, Owner}, _From, S) ->
    case find(Key) of
        {ok, {Name, Gen, {resident, _} = St, Leases}} ->
            {reply, ok, add(Name, Gen, St, Leases, Lease, Owner, S)};
        _ -> {reply, {error, not_resident}, S}
    end;

handle_call({release, Key, Lease}, _From, S) ->
    {reply, ok, drop(Key, Lease, S)};

handle_call(_Req, _From, S) -> {reply, {error, unknown}, S}.

%% Take a free slot and hold it exclusively until the caller publishes or
%% aborts. `free_slot/1' leaves the counter at `?EXCL', and it stays there: that
%% is the whole difference from the old `claim/3', which released it before the
%% binary existed.
reserve(Key, Class, Lease, Owner, S) ->
    case free_slot(Key, Class) of
        {ok, Name} -> take(Name, Key, Lease, Owner, S);
        %% Interpret it. Every alternative is worse.
        error -> {reply, {error, no_slot}, S}
    end.

%% A slot already held exclusively: the loading row, the lease and the
%% compiler's monitor.
take(Name, Key, Lease, Owner, #state{loading = Ls} = S) ->
    [{Name, Gen0, Old, _}] = ets:lookup(?TAB, Name),
    Gen = Gen0 + 1,
    ok = unindex(Old),
    true = ets:insert(?TAB, {Name, Gen, {loading, Key}, #{}}),
    true = ets:insert(?KEYS, {Key, Name}),
    S1 = add(Name, Gen, {loading, Key}, #{}, Lease, Owner, S),
    Ref = erlang:monitor(process, Owner),
    Token = {Name, Gen},
    {reply, {compile, Name, Token}, S1#state{loading = Ls#{Ref => Token}}}.

unwatch(Token, #state{loading = Ls} = S) ->
    case [R || {R, T} <- maps:to_list(Ls), T =:= Token] of
        [Ref] ->
            _ = erlang:demonitor(Ref, [flush]),
            S#state{loading = maps:remove(Ref, Ls)};
        [] -> S
    end.

handle_cast(_Msg, S) -> {noreply, S}.

%% A holder that dies gives its lease back. An instance whose owner is killed
%% mid-call still has the call's lease, held by whichever process is running
%% it, so the code survives exactly as long as something is inside it.
handle_info({'DOWN', Ref, process, _Pid, _Reason},
            #state{holders = Hs} = S0) when is_map_key(Ref, Hs) ->
    {_, Words} = map_get(Ref, Hs),
    {noreply, S0#state{spent = S0#state.spent - Words,
                       holders = maps:remove(Ref, Hs)}};
handle_info({'DOWN', Ref, process, _Pid, _Reason},
            #state{monitors = Ms, loading = Ls} = S) ->
    case maps:find(Ref, Ls) of
        %% A compiler that died. Its reservation holds the slot exclusively and
        %% nothing else will ever give it back.
        {ok, Token} ->
            {reply, ok, S1} = handle_call({abort, Token}, self(), S),
            {noreply, S1#state{loading = maps:remove(Ref, Ls)}};
        error ->
            case maps:find(Ref, Ms) of
                %% `drop/3' clears both indexes, so the reference does not need
                %% taking out here as well.
                {ok, {Key, Lease}} -> {noreply, drop(Key, Lease, S)};
                error -> {noreply, S}
            end
    end;
handle_info(_Info, S) -> {noreply, S}.

%%% ------------------------------------------------------------- internal ---

%% Said here, inside the serialised call, for the reason `observe_config/1`
%% gives: a caller told "you are first" can die before it says anything, and
%% this server would then hold a value it believes was reported.
complain(compile_max_heap_words = Key, Raw) ->
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    logger:warning("wasm: ~s is ~p, which is not a whole number of words "
                   "between ~p and ~p; compiling with no heap ceiling",
                   [Key, Raw, Min, (1 bsl 59) - 1]);
complain(compile_budget_words = Key, _Raw) ->
    logger:warning("wasm: ~s is set and is ignored. It counted IR words, which "
                   "nothing reports; the budget is now ~s and counts heap "
                   "words, the same unit as compile_max_heap_words",
                   [Key, compile_budget_heap_words]);
complain(compile_budget_heap_words = Key, no_ceiling) ->
    logger:warning("wasm: ~s is set but compile_max_heap_words is not, so it "
                   "bounds nothing and is ignored. The budget admits compilers "
                   "each bounded by the ceiling, so without one there is "
                   "nothing to aggregate", [Key]);
complain(compile_budget_heap_words = Key, Raw) ->
    logger:warning("wasm: ~s is ~p, which is not a whole number of heap words; "
                   "compiling with no budget", [Key, Raw]).

%% Everything `Pid` is holding, which is at most one reservation but is written
%% as a fold so a second one could never leak.
give_back(Pid, #state{spent = Spent, holders = Hs} = S) ->
    Mine = [{R, W} || {R, {P, W}} <- maps:to_list(Hs), P =:= Pid],
    lists:foldl(fun ({Ref, Words}, Acc) ->
                    true = erlang:demonitor(Ref, [flush]),
                    Acc#state{spent = Acc#state.spent - Words,
                              holders = maps:remove(Ref, Acc#state.holders)}
                end, S#state{spent = Spent}, Mine).


%% Both a loading and a resident slot answer, because a caller arriving while
%% somebody else is filling one in has to be told to interpret rather than being
%% handed a name whose code is not there yet.
find(Key) ->
    case ets:lookup(?KEYS, Key) of
        [{_, Name}] ->
            %% The row is the record. A reader racing the manager can find the
            %% index a step ahead of it or behind it, and then the two disagree.
            case ets:lookup(?TAB, Name) of
                [{_, _, {_, Key}, _} = Row] -> {ok, Row};
                _ -> error
            end;
        [] -> error
    end.

%% The key a row held is no longer in any slot once the row changes key.
unindex({follower, _}) -> ok;
unindex({_, Key}) -> true = ets:delete(?KEYS, Key), ok;
unindex(free) -> ok.

%% A slot is free if it holds nothing, or if it holds something nobody is using
%% *and* the old code can be dropped without killing a process. `soft_purge/1`
%% answering false means a lease was released while a call was still inside,
%% which is a bug in the caller; refusing the slot turns that bug into slower
%% code rather than a killed process.
%% A slot is a candidate when nothing holds it, and is only actually taken once
%% its call counter has been raised to `?EXCL' from zero. The counter is what
%% makes this safe against a call lease taken between the two, because that
%% lease is an increment on the same word: either it gets in first and the
%% exchange fails, or the exchange gets in first and the lease backs out.
%%
%% The slot stays held until `release_hold/1', which the claim runs after the
%% row is written, so nothing can enter code that is still being replaced.
free_slot(Key, Class) ->
    Rows = ets:tab2list(?TAB),
    Free = in_order([N || {N, _G, free, _L} <- Rows]),
    Idle = in_order([N || {N, _G, {resident, _}, L} <- Rows,
                          map_size(L) =:= 0]),
    %% A free slot before one whose code nobody is running. Taking the home
    %% slot first whatever it held replaced a module's code while slots stood
    %% empty, and the module then interpreted until it asked again.
    reusable(order(Key, Class, Free) ++ order(Key, Class, Idle)).

in_order(Names) ->
    lists:sort(fun(A, B) -> slot_index(A) =< slot_index(B) end, Names).

%% `any' takes only the general slots. A small unit fills the small pool first
%% and a general slot only when that is full, so the general slots stay for the
%% units only they can take.
order(Key, any, Names) ->
    prefer(Key, [N || N <- Names, slot_index(N) =< ?GENERAL]);
order(Key, small, Names) ->
    {General, Small} =
        lists:partition(fun(N) -> slot_index(N) =< ?GENERAL end, Names),
    prefer_small(Key, Small) ++ prefer(Key, General).

%% A module's own slot first.
%%
%% A compiled artifact carries its module name in its BEAM file, so a cached one
%% is only usable in the slot it was built for. Giving every module a home slot
%% derived from its key makes the cache hit across restarts instead of depending
%% on which slot happened to be free. It is a preference and never a
%% requirement: any free slot will do, and this only decides the order.
prefer(Key, Empty) ->
    first(element(home(Key), ?NAME_TUPLE), Empty).

prefer_small(Key, Empty) ->
    Index = ?GENERAL + 1 + erlang:phash2(Key, length(?NAMES) - ?GENERAL),
    first(element(Index, ?NAME_TUPLE), Empty).

first(Home, Empty) ->
    case lists:member(Home, Empty) of
        true -> [Home | Empty -- [Home]];
        false -> Empty
    end.

reusable([]) -> error;
reusable([N | Rest]) ->
    case followers(N) of
        [] ->
            case take_exclusive(N) of
                ok ->
                    case purgeable(N) of
                        true -> {ok, N};
                        false -> ok = release_hold(N), reusable(Rest)
                    end;
                error -> reusable(Rest)
            end;
        Fs ->
            case take_group(N, Fs) of
                ok -> {ok, N};
                error -> reusable(Rest)
            end
    end.

%% **A group is never repaired.** Its units call each other by module name and
%% not through `invoke/6', so the stamp check that makes repairing a single
%% unit safe is not on that path. `repair/3' takes a slot whose counter is
%% raised and whose old code nobody runs, and the counter may be raised by a
%% call still inside the *current* code: a single unit loses nothing by it,
%% since the call carries on in that code, now old, and calls only itself. A
%% head taken that way would carry on too and call its followers by name,
%% which by then could hold another module's code.
%%
%% So a group is taken only when its head's counter is zero, every call has
%% left, and none of its units has old code still running. A call lease that
%% a killed process never gave back keeps the group where it is for its own
%% module, for the life of the node; it is never given to another one.
take_group(Head, Fs) ->
    Ref = counters(),
    case atomics:compare_exchange(Ref, slot_index(Head), 0, ?EXCL) of
        ok ->
            Held = [F || F <- Fs,
                         atomics:compare_exchange(Ref, slot_index(F), 0,
                                                  ?EXCL) =:= ok],
            case length(Held) =:= length(Fs)
                andalso lists:all(fun purgeable/1, [Head | Fs]) of
                true ->
                    ok = disband(Head);
                false ->
                    [ok = release_hold(X) || X <- [Head | Held]],
                    error
            end;
        _ ->
            error
    end.

%% The followers of `Head' go back to the pool. Their code stays loaded until
%% a slot is reused, and nothing reaches it: only the group's own units name
%% them, and the head is being replaced or given back with them.
disband(Head) ->
    [begin
         [{F, G, _, _}] = ets:lookup(?TAB, F),
         true = ets:insert(?TAB, {F, G + 1, free, #{}}),
         true = ets:delete(?FUNS, F),
         ok = release_hold(F)
     end || F <- followers(Head)],
    true = ets:delete(?GROUPS, Head),
    ok.

%% Followers for a head, from the slots that take any unit, held exclusively
%% as the head is.
take_followers(_Head, 0, Acc) ->
    {ok, lists:reverse(Acc)};
take_followers(Head, N, Acc) ->
    Rows = ets:tab2list(?TAB),
    General = fun(X) -> slot_index(X) =< ?GENERAL end,
    Free = in_order([X || {X, _G, free, _L} <- Rows, General(X)]),
    Idle = in_order([X || {X, _G, {resident, _}, L} <- Rows,
                          map_size(L) =:= 0, General(X)]),
    case reusable(Free ++ Idle) of
        {ok, F} ->
            ok = follow(F, Head),
            take_followers(Head, N - 1, [F | Acc]);
        error ->
            [ok = unfollow(F) || F <- Acc],
            error
    end.

%% Every named slot, held exclusively, or none.
take_named([], _Held) ->
    ok;
take_named([N | Ns], Held) ->
    [{N, _, St, L}] = ets:lookup(?TAB, N),
    Free = St =:= free orelse
           (map_size(L) =:= 0 andalso element(1, St) =:= resident),
    case Free andalso not lists:member(N, Held) andalso reusable([N]) of
        {ok, N} -> take_named(Ns, [N | Held]);
        _ ->
            %% Emptied rather than handed back as they were: taking a group's
            %% head gave its followers back, and a head left resident without
            %% them would call slots that may hold another module's code.
            [ok = give_up(X) || X <- Held],
            error
    end.

give_up(N) ->
    [{N, Gen, Old, _}] = ets:lookup(?TAB, N),
    ok = unindex(Old),
    true = ets:delete(?FUNS, N),
    true = ets:insert(?TAB, {N, Gen + 1, free, #{}}),
    release_hold(N).

%% A slot already held exclusively becomes a follower of `Head'.
follow(F, Head) ->
    [{F, Gen0, Old, _}] = ets:lookup(?TAB, F),
    ok = unindex(Old),
    true = ets:delete(?FUNS, F),
    true = ets:insert(?TAB, {F, Gen0 + 1, {follower, Head}, #{}}),
    ok.

%% And back, when the group cannot be completed.
unfollow(F) ->
    [{F, Gen, _, _}] = ets:lookup(?TAB, F),
    true = ets:insert(?TAB, {F, Gen, free, #{}}),
    release_hold(F).

%% Raise the counter to the exclusive hold: from zero when every call lease was
%% given back, and from whatever is stuck there when one was not.
%%
%% A lease is released in an `after`, and an `after` does not run when a process
%% is killed untrappably. `exit(Pid, kill)` is how an embedder stops a runaway
%% invocation on this runtime, so leaked leases are ordinary rather than a
%% caller bug. Without this, killed callers pin every slot one by one and nothing
%% is ever compiled again for the life of the node.
%%
%% Repairing it is only sound because the counter no longer carries
%% correctness. It used to be the only thing stopping a caller that had chosen a
%% slot from entering it after somebody else refilled it, and `code:soft_purge/1`
%% cannot see that caller: between `lease_call/2` and `Mod:invoke/6` the process
%% holds a lease and is not yet in the code. What stops it now is that generated
%% code checks the generation it was built for against the one the caller was
%% promised, which is atomic with the call in a way no lease can be. A caller
%% that loses this race is told `stale` by the callee and interprets.
take_exclusive(N) ->
    Ix = slot_index(N),
    case atomics:compare_exchange(counters(), Ix, 0, ?EXCL) of
        ok -> ok;
        Stuck when Stuck > 0, Stuck < ?EXCL -> repair(N, Ix, Stuck);
        %% Already exclusively held. Not this slot.
        _ -> error
    end.

repair(N, Ix, Stuck) ->
    case purgeable(N) of
        false -> error;
        true ->
            case atomics:compare_exchange(counters(), Ix, Stuck, ?EXCL) of
                ok -> ok;
                _ -> error
            end
    end.

purgeable(N) ->
    case code:is_loaded(N) of
        false -> true;
        {file, _} -> code:soft_purge(N)
    end.

release_hold(N) ->
    atomics:sub(counters(), slot_index(N), ?EXCL).

add(Name, Gen, St, Leases, Lease, Owner, #state{monitors = Ms, refs = Rs} = S) ->
    Key = element(2, St),
    case maps:is_key(Lease, Leases) of
        true ->
            true = ets:insert(?TAB, {Name, Gen, St, Leases}),
            S;
        false ->
            Ref = erlang:monitor(process, Owner),
            true = ets:insert(?TAB, {Name, Gen, St, Leases#{Lease => Owner}}),
            S#state{monitors = Ms#{Ref => {Key, Lease}},
                    refs = Rs#{{Key, Lease} => Ref}}
    end.

drop(Key, Lease, S) ->
    S1 = unmonitor(Key, Lease, S),
    case find(Key) of
        error -> S1;
        {ok, {Name, Gen, St, Leases}} ->
            Left = maps:remove(Lease, Leases),
            %% The key stays on the slot with no leases. Claiming it again is
            %% then a hit rather than a reload, and the slot is still available
            %% to anything that needs one.
            true = ets:insert(?TAB, {Name, Gen, St, Left}),
            S1
    end.

%% `flush' because the holder may have died between the release and here, in
%% which case a `DOWN' is already in the mailbox naming a lease that is gone.
unmonitor(Key, Lease, #state{monitors = Ms, refs = Rs} = S) ->
    case maps:take({Key, Lease}, Rs) of
        error -> S;
        {Ref, Rs1} ->
            _ = erlang:demonitor(Ref, [flush]),
            S#state{monitors = maps:remove(Ref, Ms), refs = Rs1}
    end.
