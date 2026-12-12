#!/bin/bash
# Checkpoint 3 driver: every set in gates.md, nulls before their gate.
# Run detached from ~/bench-shared/nr, after setup.sh:
#   nohup ./drive.sh > drive.log 2>&1 &
#   ./drive.sh selftest      the acceptance check on three records
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
D=$PWD
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
# A run counts when it exited 0, proved what it ran (ok=1), started under
# 4.5 and ended under 8.
ok() { # rc l0 l1 line...
    local rc=$1 a=$2 b=$3; shift 3
    case " $* " in *" ok=1 "*) ;; *) return 1 ;; esac
    awk -v rc="$rc" -v a="$a" -v b="$b" \
        'BEGIN { exit !(rc == 0 && a < 4.5 && b < 8) }'
}
quiet() { while [ "$(awk -v l="$(load5)" 'BEGIN{print (l < 4.5)}')" != 1 ]
          do sleep 15; done; }
if [ "$1" = selftest ]; then
    ok 0 1.2 2.0 median_us=1 ok=1 && echo healthy-accepted || echo healthy-REFUSED
    ok 1 1.2 2.0 ok=0 why=x && echo failed-ACCEPTED || echo failed-refused
    ok 0 1.2 2.0 median_us=1 ok=0 why=x && echo unproved-ACCEPTED || echo unproved-refused
    ok 0 5.1 2.0 median_us=1 ok=1 && echo loaded-start-ACCEPTED || echo loaded-start-refused
    ok 0 1.2 8.3 median_us=1 ok=1 && echo loaded-end-ACCEPTED || echo loaded-end-refused
    exit 0
fi
mkdir -p out/cold
CU=$D/units; IM=$D/img; QI=$D/qimg; IB=$D/img-base
# A side is "TREE ARGS...", the arguments of nr.escript; COLD is replaced by
# a fresh empty directory for each run.
run() { # tree args... -> "rc l0 l1 line"
    local tree=$1; shift
    local args=() a
    for a in "$@"; do
        if [ "$a" = COLD ]; then a=$(mktemp -d "$D/out/cold/c.XXXXXX"); fi
        args+=("$a")
    done
    quiet; local l0=$(load5) line rc
    line=$(cd "$D/$tree" && env ERL_LIBS="$D/$tree/_build/default/lib" \
           escript "$D/nr.escript" "${args[@]}" 2>> "$D/out/err.log")
    rc=$?
    echo "$rc $l0 $(load5) $line"
}
pair() { # set n order base change   (base and change are quoted sides)
    local rb rc try
    for try in 1 2 3 4 5 6; do
        if [ "$3" = bf ]; then rb=$(run $4); rc=$(run $5)
        else rc=$(run $5); rb=$(run $4); fi
        if ok $rb && ok $rc; then
            printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$rb" "$rc" \
                >> timed.tsv
            return 0
        fi
        echo "redo $1 $2 $3 try $try: $rb | $rc" >> redo.log
        case "$rb $rc" in *"ok=0"*) echo "UNPROVED $1 $2: $rb | $rc" >> redo.log
                                     return 1 ;; esac
    done
    echo "GAVE UP $1 $2 $3" >> redo.log
    return 1
}
sets() { # set pairs-per-ordering base change
    local n
    for n in $(seq 1 "$2"); do
        pair "$1" "$n" bf "$3" "$4" || return 1
        pair "$1" "$n" cf "$3" "$4" || return 1
    done
    echo "$1 done $(date)" >> progress.log
}
# A null set, run again until it passes, at most three times.
null() { # set base-side
    local k
    for k in 1 2 3; do
        sets "$1.$k" 6 "$2" "$2" || return 1
        python3 report.py null "$1.$k" >> progress.log && return 0
    done
    echo "NULL FAILED THREE TIMES $1" >> progress.log
    return 1
}
U() { echo "$CU/$1.unit"; }

W_H="change warm py W handle off default $(U handle-w) $IM"
N_H="change warm py N handle off default none $IM"
W_L="change warm py W entry off default $(U entry-w) $IM"
N_L="change warm py N entry off default none $IM"
W_A="change warm py W entry on default $(U entry-w) $IM"
N_A="change warm py N entry on default none $IM"
W_F="change cold py W handle $(U handle-w) COLD"
N_F="change cold py N handle none COLD"
W_R="change restore py W none $IM"
N_R="change restore py N none $IM"
B_R="base restore py W none $IB"
NC_H="change warm py NC handle off default $(U handle-n) $IM"
NC_L="change warm py NC entry off default $(U entry-n) $IM"
N_0="change warm py N handle off 0 none $IM"
QW="change warm qjs W handle off default $(U qjs-w) $QI"
QN="change warm qjs N handle off default none $QI"
QWF="change cold qjs W handle $(U qjs-w) COLD"
QNF="change cold qjs N handle none COLD"

null NW-H "$W_H" && null NN-H "$N_H" && sets G-H 6 "$W_H" "$N_H"
null NW-L "$W_L" && null NN-L "$N_L" && sets G-L 6 "$W_L" "$N_L"
sets R-A 6 "$W_A" "$N_A"
null NW-F "$W_F" && null NN-F "$N_F" && sets G-F 6 "$W_F" "$N_F"
sets G-R 3 "$W_R" "$N_R"
sets R-B 3 "$B_R" "$W_R"
sets NC-H 3 "$W_H" "$NC_H"
sets NC-L 3 "$W_L" "$NC_L"
sets F-0 3 "$N_H" "$N_0"
sets QJS-W 3 "$QW" "$QN"
sets QJS-F 3 "$QWF" "$QNF"
echo "ALL DONE $(date)" >> progress.log
