#!/bin/bash
# Every set in gates.md, each family's null before its gates. Run detached
# from ~/bench-shared/wfs, after setup.sh:
#   nohup ./drive.sh > drive.log 2>&1 &
#   ./drive.sh selftest      the acceptance check on five records
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
cd "$(dirname "$0")"
D=$PWD
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
ok() { # rc l0 l1 line...
    local rc=$1 a=$2 b=$3; shift 3
    case " $* " in *" ok=1 "*) ;; *) return 1 ;; esac
    awk -v rc="$rc" -v a="$a" -v b="$b" \
        'BEGIN { exit !(rc == 0 && a < 4.5 && b < 8) }'
}
quiet() { while [ "$(awk -v l="$(load5)" 'BEGIN{print (l < 4.5)}')" != 1 ]
          do sleep 15; done; }
if [ "$1" = selftest ]; then
    ok 0 1.2 2.0 st_native_us=1 ok=1 && echo healthy-accepted || echo healthy-REFUSED
    ok 1 1.2 2.0 ok=0 why=x && echo failed-ACCEPTED || echo failed-refused
    ok 0 1.2 2.0 st_native_us=1 ok=0 && echo unproved-ACCEPTED || echo unproved-refused
    ok 0 5.1 2.0 st_native_us=1 ok=1 && echo loaded-start-ACCEPTED || echo loaded-start-refused
    ok 0 1.2 8.3 st_native_us=1 ok=1 && echo loaded-end-ACCEPTED || echo loaded-end-refused
    exit 0
fi
mkdir -p out
run() { # tree family -> "rc l0 l1 line"
    quiet; local l0=$(load5) line rc
    line=$(cd "$D/$1" && env ERL_LIBS="$D/$1/_build/test/lib" \
           escript "$D/wfs.escript" "$2" "$D/data" 2>> "$D/out/err.log")
    rc=$?
    echo "$rc $l0 $(load5) $line"
}
pair() { # set n order base-tree change-tree family
    local rb rc try
    for try in 1 2 3 4 5 6; do
        if [ "$3" = bf ]; then rb=$(run $4 $6); rc=$(run $5 $6)
        else rc=$(run $5 $6); rb=$(run $4 $6); fi
        if ok $rb && ok $rc; then
            printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$rb" "$rc" >> timed.tsv
            return 0
        fi
        echo "redo $1 $2 $3 try $try: $rb | $rc" >> redo.log
        case "$rb $rc" in *"ok=0"*) echo "UNPROVED $1 $2" >> redo.log; return 1 ;; esac
    done
    echo "GAVE UP $1 $2 $3" >> redo.log
    return 1
}
sets() { # set pairs base-tree change-tree family
    local n
    for n in $(seq 1 "$2"); do
        pair "$1" "$n" bf "$3" "$4" "$5" || return 1
        pair "$1" "$n" cf "$3" "$4" "$5" || return 1
    done
    echo "$1 done $(date)" >> progress.log
}
null() { # set family
    local k
    for k in 1 2 3; do
        sets "$1.$k" 6 base base "$2" || return 1
        python3 report.py null "$1.$k" >> progress.log && return 0
    done
    echo "NULL FAILED THREE TIMES $1" >> progress.log
    return 1
}
null N-STREAM stream && sets G-STREAM 6 base change stream
null N-DIR dir && sets G-DIR 6 base change dir
null N-P1 p1 && sets G-P1 6 base change p1
echo "ALL DONE $(date)" >> progress.log
