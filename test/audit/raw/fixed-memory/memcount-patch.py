#!/usr/bin/env python3
"""The counting build behind "Where a kernel's accesses go": patches an
erlang_wasm 0.14.0 tree's src/wasm_core.erl so generated code calls
wasm_memcount (this directory) at every access to memory 0 through the cache.
Counting only, never timing: the calls cost far more than an access.

    memcount-patch.py EW_TREE
"""
import sys
p = sys.argv[1] + "/src/wasm_core.erl"
s = open(p).read()
def rep(old, new):
    global s
    assert s.count(old) == 1, old
    s = s.replace(old, new)
rep("atomic(F, Args) -> cerl:c_call(cerl:c_atom(atomics), cerl:c_atom(F), Args).",
    "atomic(F, Args) -> cerl:c_call(cerl:c_atom(atomics), cerl:c_atom(F), Args).\n\n"
    "mc(I, Body) -> cerl:c_seq(cerl:c_call(cerl:c_atom(wasm_memcount), cerl:c_atom(count), [cerl:abstract(I)]), Body).\n"
    "mc_access(A, Body) -> cerl:c_seq(cerl:c_call(cerl:c_atom(wasm_memcount), cerl:c_atom(access), [A]), Body).")
# At the site: 1 first-entry hit, 5 straddle sent to the helper; the address
# is recorded before either test.
rep("""        cerl:c_let([Pg], bif('bsr', [A, Ts]),
          all([bif('=<', [bif('+', [Bit, cerl:abstract(N * 8)]),
                          cerl:abstract(64)])],
              all([bif('=:=', [Pg, TP])], Hit, Out),
              Slow)))).""",
"""        cerl:c_let([Pg], bif('bsr', [A, Ts]),
          mc_access(A,
          all([bif('=<', [bif('+', [Bit, cerl:abstract(N * 8)]),
                          cerl:abstract(64)])],
              all([bif('=:=', [Pg, TP])], mc(1, Hit), Out),
              mc(5, Slow)))))).""")
# In the miss function: 2 second-entry hit, 3 refill, 4 image page, 6 helper.
rep("""    Slow = Keep(helper(Dir, Mut, N, Kind, A, Val)),
    Hit2 = cerl:c_let([Ix], bif('+', [TB2, addr_word(A)]),
                      Done(Do(TA2, Ix), {TP2, TA2, TB2, TP, TA, TB})),""",
"""    Slow = mc(6, Keep(helper(Dir, Mut, N, Kind, A, Val))),
    Hit2 = mc(2, cerl:c_let([Ix], bif('+', [TB2, addr_word(A)]),
                      Done(Do(TA2, Ix), {TP2, TA2, TB2, TP, TA, TB}))),""")
rep("""                   cerl:c_let([Ix], word_index(A, Sh),
                              Refill(Do(Ck, Ix), Ck, Ix))))),
    Image = image_region(Dir, Mut, Mem, A, N, Kind, Bit, Val,
                         Slow, {Keep, Refill}),""",
"""                   cerl:c_let([Ix], word_index(A, Sh),
                              mc(3, Refill(Do(Ck, Ix), Ck, Ix)))))),
    Image = mc(4, image_region(Dir, Mut, Mem, A, N, Kind, Bit, Val,
                         Slow, {Keep, Refill})),""")
# 8-byte integer loads and stores whose word is a bignum: 8/9, 10/11.
rep("""decode_word(_Int, Raw) ->
    W = cerl:c_var('Rw'),
    cerl:c_case(Raw,
                [cerl:c_clause([W], bif('=<', [W, cerl:abstract(?SMALL)]), W),
                 cerl:c_clause([W], bif('<', [W, cerl:abstract(?S64)]), W),
                 cerl:c_clause([W], cerl:abstract(true),
                               bif('-', [W, cerl:abstract(?P64)]))]).""",
"""decode_word(_Int, Raw) ->
    W = cerl:c_var('Rw'),
    cerl:c_case(Raw,
                [cerl:c_clause([W], bif('=<', [W, cerl:abstract(?SMALL)]), mc(8, W)),
                 cerl:c_clause([W], bif('<', [W, cerl:abstract(?S64)]), mc(9, W)),
                 cerl:c_clause([W], cerl:abstract(true),
                               mc(9, bif('-', [W, cerl:abstract(?P64)])))]).""")
rep("""unsigned_word(_Int, V) ->
    W = cerl:c_var('Uw'),
    cerl:c_case(V,
                [cerl:c_clause([W], bif('>=', [W, cerl:abstract(0)]), W),
                 cerl:c_clause([W], cerl:abstract(true),
                               bif('+', [W, cerl:abstract(?P64)]))]).""",
"""unsigned_word(_Int, V) ->
    W = cerl:c_var('Uw'),
    cerl:c_case(V,
                [cerl:c_clause([W], bif('>=', [W, cerl:abstract(0)]), mc(10, W)),
                 cerl:c_clause([W], cerl:abstract(true),
                               mc(11, bif('+', [W, cerl:abstract(?P64)])))]).""")
open(p, "w").write(s)
