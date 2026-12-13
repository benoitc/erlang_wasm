# Measurement only. Writes rs_a.erl and rs_b.erl: 1,000 callees reached from
# 1,000 call sites in a mixed order, locally (rs_a) or remotely (rs_b).
#   python3 rs_gen.py && erlc rs_a.erl rs_b.erl
#   erl -noshell -eval 'N = 50000000, [begin {T, _} = timer:tc(rs_a, run, [K, N]),
#     io:format("~p ~.2f ns~n", [K, T * 1000 / N]) end || K <- [local, remote]], halt().'
N = 1000
def fn(i):
    return (f"f{i}(X, A) when is_integer(X), is_integer(A) -> "
            f"(A + X * {i % 7 + 1} + {i}) band 16#FFFFFFFF.")
a = ["-module(rs_a).", "-compile(nowarn_unused_function).", "-export([run/2]).",
     "-export([" + ",".join(f"f{i}/2" for i in range(N)) + "])."]
for kind in ("l", "r"):
    a.append(f"site_{kind}(I, X, A) ->")
    a.append("    case I of")
    for i in range(N):
        tgt = f"f{i}(X, A)" if kind == "l" else f"rs_b:f{i}(X, A)"
        a.append(f"        {i} -> {tgt}" + (";" if i < N - 1 else ""))
    a.append("    end.")
a += [fn(i) for i in range(N)]
a.append("""run(Kind, Iters) ->
    Seq = list_to_tuple([(I * 7919) rem 1000 || I <- lists:seq(0, 4095)]),
    case Kind of
        local -> loop_l(Iters, Seq, 0, 0);
        remote -> loop_r(Iters, Seq, 0, 0)
    end.
loop_l(0, _, _, A) -> A;
loop_l(N, Seq, J, A) ->
    I = element((J band 4095) + 1, Seq),
    loop_l(N - 1, Seq, J + 1, site_l(I, J band 255, A)).
loop_r(0, _, _, A) -> A;
loop_r(N, Seq, J, A) ->
    I = element((J band 4095) + 1, Seq),
    loop_r(N - 1, Seq, J + 1, site_r(I, J band 255, A)).""")
open("rs_a.erl", "w").write("\n".join(a) + "\n")
b = ["-module(rs_b).", "-export([" + ",".join(f"f{i}/2" for i in range(N)) + "])."]
b += [fn(i) for i in range(N)]
open("rs_b.erl", "w").write("\n".join(b) + "\n")
