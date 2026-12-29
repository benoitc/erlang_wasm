#!/bin/sh
# Paired runs of two trees, A and B, each launch in a fresh emulator.
#   drive.sh A B ARM PAIRS OUT
# ARM is `qjs' (realbench, interpreter only), `compile' (compilephases time
# qjs 5), `instantiate' or `prepare' (componentinst ARM filewrite), or
# `path:NAME' (pathbench NAME, the figure of its first line).
# Each pair runs A then B, or B then A, alternating, so both orderings get
# PAIRS / 2 pairs. A launch counts only when the 5-minute load average is
# below 8 when it starts and when it ends; it is retried up to six times.
# One line per launch: pair order side load_start load_end figure.
set -eu
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
A=$1 B=$2 ARM=$3 PAIRS=$4 OUT=$5
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
quiet() { awk -v l="$1" 'BEGIN { exit !(l < 8) }'; }

launch() {
    tree=$1
    cd "$tree"
    case $ARM in
        qjs)
            ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \
                -run realbench main qjs 2>&1 |
                awk -F'\t' '/qjs-30k-js-iterations run/ {
                    sub(/ ms/, "", $2); print $2 }' |
                sort -n | head -1 ;;
        compile)
            ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \
                -run compilephases main time qjs 5 2>&1 |
                grep -o 'total_us => [0-9]*' | head -1 | awk '{print $3}' ;;
        path:*)
            ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \
                -run pathbench main "${ARM#path:}" 2>&1 |
                awk -F'\t' 'NF == 2 { print $2; exit }' ;;
        instantiate|prepare)
            ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \
                -run componentinst main "$ARM" filewrite 2>&1 |
                grep -o 'us_per_call => [0-9.]*' | head -1 | awk '{print $3}' ;;
    esac
}

one() {
    pair=$1 order=$2 side=$3 tree=$4
    tries=0
    while :; do
        tries=$((tries + 1))
        l0=$(load5)
        if ! quiet "$l0"; then sleep 30; [ $tries -lt 6 ] && continue; fi
        fig=$(launch "$tree")
        l1=$(load5)
        if quiet "$l0" && quiet "$l1" && [ -n "$fig" ]; then
            echo "$pair $order $side $l0 $l1 $fig" >> "$OUT"
            return
        fi
        if [ $tries -ge 6 ]; then
            echo "$pair $order $side $l0 $l1 gave-up" >> "$OUT"
            return
        fi
    done
}

i=1
while [ $i -le "$PAIRS" ]; do
    if [ $((i % 2)) -eq 1 ]; then
        one $i AB A "$A"; one $i AB B "$B"
    else
        one $i BA B "$B"; one $i BA A "$A"
    fi
    i=$((i + 1))
done
echo done >> "$OUT"
