#!/bin/bash
# Every set in gates.md, each arm's null before its gates, the 29.2 arm
# first. Run detached from ~/bench-shared/p292, after setup.sh:
#   nohup ./drive.sh > drive.log 2>&1 &
#   ./drive.sh selftest      the acceptance check on six records
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
D=$PWD
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
ok() { # comprehension rc l0 l1 line...
    local want=$1 rc=$2 a=$3 b=$4; shift 4
    case " $* " in *" ok=1 "*) ;; *) return 1 ;; esac
    case " $* " in *" comprehension=$want "*) ;; *) return 1 ;; esac
    awk -v rc="$rc" -v a="$a" -v b="$b" \
        'BEGIN { exit !(rc == 0 && a < 4.5 && b < 8) }'
}
quiet() { while [ "$(awk -v l="$(load5)" 'BEGIN{print (l < 4.5)}')" != 1 ]
          do sleep 15; done; }
if [ "$1" = selftest ]; then
    ok 1 0 1.2 2.0 r4k_ns=1 comprehension=1 ok=1 && echo healthy-accepted || echo healthy-REFUSED
    ok 1 1 1.2 2.0 ok=0 && echo failed-ACCEPTED || echo failed-refused
    ok 1 0 1.2 2.0 r4k_ns=1 comprehension=1 ok=0 && echo wrong-bytes-ACCEPTED || echo wrong-bytes-refused
    ok 1 0 1.2 2.0 r4k_ns=1 comprehension=0 ok=1 && echo wrong-tree-ACCEPTED || echo wrong-tree-refused
    ok 1 0 5.1 2.0 r4k_ns=1 comprehension=1 ok=1 && echo loaded-start-ACCEPTED || echo loaded-start-refused
    ok 1 0 1.2 8.3 r4k_ns=1 comprehension=1 ok=1 && echo loaded-end-ACCEPTED || echo loaded-end-refused
    exit 0
fi
mkdir -p out
run() { # tree -> "rc l0 l1 line"
    quiet; local l0=$(load5) line rc
    line=$(cd "$D/$1" && env ERL_LIBS="$D/$1/_build/test/lib" \
           escript "$D/otp292.escript" 2>> "$D/out/err.log")
    rc=$?
    echo "$rc $l0 $(load5) $line"
}
want() { case $1 in change*) echo 1 ;; *) echo 0 ;; esac; }
pair() { # set n order base-tree change-tree
    local rb rc try
    for try in 1 2 3 4 5 6; do
        if [ "$3" = bf ]; then rb=$(run $4); rc=$(run $5)
        else rc=$(run $5); rb=$(run $4); fi
        if ok "$(want $4)" $rb && ok "$(want $5)" $rc; then
            printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$rb" "$rc" >> timed.tsv
            return 0
        fi
        echo "redo $1 $2 $3 try $try: $rb | $rc" >> redo.log
        case "$rb $rc" in *"ok=0"*) echo "WRONG BYTES $1 $2" >> redo.log; return 1 ;; esac
    done
    echo "GAVE UP $1 $2 $3" >> redo.log
    return 1
}
sets() { # set pairs base-tree change-tree
    local n
    for n in $(seq 1 "$2"); do
        pair "$1" "$n" bf "$3" "$4" || return 1
        pair "$1" "$n" cf "$3" "$4" || return 1
    done
    echo "$1 done $(date)" >> progress.log
}
null() { # set base-tree
    local k
    for k in 1 2 3; do
        sets "$1.$k" 6 "$2" "$2" || return 1
        python3 report.py null "$1.$k" >> progress.log && return 0
    done
    echo "NULL FAILED THREE TIMES $1" >> progress.log
    return 1
}
sets D-292-chg 6 base-292 change-292
sets D-292-inl 6 base-292 change-inl-292
sets D-291-chg 6 base change
sets D-291-inl 6 base change-inl
echo "DIAG DONE $(date)" >> progress.log
