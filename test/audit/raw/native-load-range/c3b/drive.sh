#!/bin/bash
# Compile-time and peak-RSS pairs for C3b, native memory, full quality.
# usage: drive.sh   (from ~/bench-shared/c3b, detached)
export PATH=/opt/homebrew/bin:$PATH
cd "$(dirname "$0")"
OUT=runs.tsv
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
ok() { # rc l0 l1 -> 0 when the record is usable
    awk -v rc="$1" -v a="$2" -v b="$3" \
        'BEGIN { exit !(rc == 0 && a < 4.5 && b < 8) }'
}
one() { # side wasm hot -> prints "rc us bytes rss l0 l1 sha"
    local side=$1 wasm=$2 hot=$3 l0 l1 rc line t
    while [ "$(awk -v l="$(load5)" 'BEGIN{print (l < 4.5)}')" != 1 ]; do
        sleep 15; done
    l0=$(load5); t=$(mktemp)
    line=$(/usr/bin/time -l env ERL_LIBS=$side/_build/default/lib \
           escript ubuild.escript "$wasm" "$hot" native full \
           out/$side.unit 2> "$t"); rc=$?
    l1=$(load5)
    echo "$rc $(echo "$line" | sed -n 's/.*us=\([0-9]*\) bytes=\([0-9]*\).*/\1 \2/p') \
$(awk '/maximum resident/{print $1}' "$t") $l0 $l1 \
$(shasum -a 256 out/$side.unit 2>/dev/null | cut -c1-12)"
    rm -f "$t"
}
pair() { # set workload n first second
    local set=$1 w=$2 n=$3 a=$4 b=$5 wasm hot ra rb try
    case $w in sqlite) wasm=wasm_sqlite.wasm hot=full.hot;;
               qjs) wasm=qjs.wasm hot=qjs.hot;; esac
    for try in 1 2 3 4 5 6; do
        ra=$(one $a $wasm $hot); rb=$(one $b $wasm $hot)
        if ok $(echo $ra | cut -d' ' -f1,5,6) && \
           ok $(echo $rb | cut -d' ' -f1,5,6); then
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$set" "$w" "$n" "$a-first" "$a" "$ra" "$b" "$rb" >> $OUT
            return
        fi
        echo "redo $set $w $n try $try: $ra | $rb" >> redo.log
    done
    echo "GAVE UP $set $w $n" >> redo.log
}
mkdir -p out
[ "$1" = selftest ] && {
    ok 0 1.2 2.0 && echo healthy-accepted || echo healthy-REFUSED
    ok 1 1.2 2.0 && echo failed-ACCEPTED || echo failed-refused
    ok 0 5.1 2.0 && echo loaded-start-ACCEPTED || echo loaded-start-refused
    ok 0 1.2 8.3 && echo loaded-end-ACCEPTED || echo loaded-end-refused
    exit 0; }
for w in sqlite qjs; do
    for n in 1 2 3; do
        pair null $w $n base base2; pair null $w $((n+3)) base2 base
    done
    for n in 1 2 3; do
        pair c3b $w $n base change; pair c3b $w $((n+3)) change base
    done
    echo "$w done $(date)" >> progress.log
done
echo "ALL DONE $(date)" >> progress.log
