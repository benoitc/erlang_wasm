#!/bin/bash
# A2 driver: builds, then timed pairs. Run detached from ~/bench-shared/pymark.
export PATH=/opt/homebrew/bin:$PATH
cd "$(dirname "$0")"
T=tree/_build/default/lib
load5() { sysctl -n vm.loadavg | awk '{print $3}'; }
ok() { awk -v rc="$1" -v a="$2" -v b="$3" \
           'BEGIN { exit !(rc == 0 && a < 4.5 && b < 8) }'; }
quiet() { while [ "$(awk -v l="$(load5)" 'BEGIN{print (l < 4.5)}')" != 1 ]
          do sleep 15; done; }
mkdir -p units out
[ "$1" = selftest ] && {
    ok 0 1.2 2.0 && echo healthy-accepted || echo healthy-REFUSED
    ok 1 1.2 2.0 && echo failed-ACCEPTED || echo failed-refused
    ok 0 5.1 2.0 && echo loaded-start-ACCEPTED || echo loaded-start-refused
    ok 0 1.2 8.3 && echo loaded-end-ACCEPTED || echo loaded-end-refused
    exit 0; }

# Kill a build past 16 GB resident or 30 minutes, while it runs.
watch() { # pid
    local start=$(date +%s) kb
    while kill -0 "$1" 2>/dev/null; do
        kb=$(ps -o rss= -p "$( (pgrep -P "$1"; echo "$1") | paste -sd, -)" \
             2>/dev/null | awk '{s += $1} END {print s + 0}')
        [ "$kb" -gt "$(awk 'BEGIN{print 16 * 1024 * 1024}')" ] && {
            echo "KILLED rss_kb=$kb" > out/watch; pkill -P "$1"; kill "$1"; }
        [ $(( $(date +%s) - start )) -gt 1800 ] && {
            echo "KILLED time" > out/watch; pkill -P "$1"; kill "$1"; }
        sleep 5
    done
}
build() { # set order
    quiet; local l0=$(load5) t; t=$(mktemp); rm -f out/watch
    /usr/bin/time -l env ERL_LIBS=$T escript build.escript \
        fixtures/py_reactor.wasm sets/$1.hot units/$1.unit > out/build.out \
        2> "$t" &
    local bp=$!; watch $bp & local wp=$!
    wait $bp; local rc=$?; kill $wp 2>/dev/null
    local line; line="$(cat out/build.out) $(cat out/watch 2>/dev/null)"
    local rss=$(awk '/maximum resident/{print $1}' "$t"); rm -f "$t"
    printf '%s\t%s\trc=%s\trss=%s\tload=%s-%s\t%s\n' "$1" "$2" "$rc" "$rss" \
        "$l0" "$(load5)" "$line" >> builds.tsv
    echo "$line" | sed -n 's/.*us=\([0-9]*\).*/\1/p' > out/last-us
    echo "$rss" > out/last-rss
}
if [ "$1" != timed ]; then
  for mode in handle entry; do
    build $mode-load 1
    if [ $mode = handle ]; then
        us=$(cat out/last-us); rss=$(cat out/last-rss)
        if [ -s out/watch ] || [ -z "$us" ] || [ "$us" -gt 1800000000 ] || \
           [ -z "$rss" ] || [ "$rss" -gt 17179869184 ]; then
            echo "STOP after handle-load: us=$us rss=$rss $(date)" \
                >> progress.log; exit 0
        fi
    fi
    build $mode-mark 1
    build $mode-mark 2
    build $mode-load 2
    echo "$mode builds done $(date)" >> progress.log
  done
fi

run() { # unit mode shape -> "rc l0 l1 fields"
    quiet; local l0=$(load5) line rc
    line=$(env ERL_LIBS=$T escript timed.escript units/$1.unit $2 $3 \
           2>> out/timed.err); rc=$?
    echo "$rc $l0 $(load5) $line"
}
pair() { # gate n unitA unitB mode shape
    local ra rb try
    for try in 1 2 3 4 5 6; do
        ra=$(run $3 $5 $6); rb=$(run $4 $5 $6)
        if ok $(echo $ra | cut -d' ' -f1-3) && \
           ok $(echo $rb | cut -d' ' -f1-3); then
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$ra" "$4" \
                "$rb" >> timed.tsv
            return
        fi
        echo "redo $1 $2 try $try: $ra | $rb" >> redo.log
    done
    echo "GAVE UP $1 $2" >> redo.log
}
sets() { # gate mode shape load mark
    for n in 1 2 3; do
        pair "$1" $n "$4" "$5" $2 $3
        pair "$1" $((n + 3)) "$5" "$4" $2 $3
    done
    echo "$1 done $(date)" >> progress.log
}
sets W-N-handle handle real handle-load handle-load
sets W-H handle real handle-load handle-mark
sets W-X handle heldout handle-load handle-mark
sets W-N-entry entry real entry-load entry-load
sets W-E entry real entry-load entry-mark
echo "ALL DONE $(date)" >> progress.log
