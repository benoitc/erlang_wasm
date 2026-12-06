#!/bin/sh
# Runs one shard of the test suites under a limit of its own.
#
#   scripts/ct-shard.sh SHARDS SHARD [MINUTES]
#
# A job that CI cancels at its time limit keeps no log, so a shard that hangs
# said nothing about where. Past MINUTES (22 unless given, under the job's
# 30) this prints the emulator's processes and threads, asks the emulator
# that runs the suites for a crash dump, and fails: the step then ends by
# itself, with its log, and `erl_crash.dump' says what every process was
# doing.
set -u
shards=$1
shard=$2
limit=$(( ${3:-22} * 60 ))
ERL_CRASH_DUMP=$PWD/erl_crash.dump
export ERL_CRASH_DUMP

rebar3 ct --suite="$(scripts/ct-shard.escript "$shards" "$shard")" &
ct=$!

(
    waited=0
    while [ "$waited" -lt "$limit" ] && kill -0 "$ct" 2>/dev/null; do
        sleep 5
        waited=$((waited + 5))
    done
    kill -0 "$ct" 2>/dev/null || exit 0
    echo "shard $shard of $shards is past $limit seconds: stopping it"
    ps -eo pid,ppid,etime,stat,args | grep -e '[b]eam' -e '[e]rl_child_setup' \
        | cut -c1-240
    # Linux only: what each thread of the emulator is waiting in.
    # `rebar3' is an escript, so the emulator has its process; where a
    # wrapper started it, the emulator is the wrapper's child.
    vm=$(pgrep -P "$ct" beam | head -1)
    vm=${vm:-$ct}
    [ "$(uname)" = Linux ] && ps -L -o tid,stat,pcpu,wchan:24,comm -p "$vm"
    kill -USR1 "$vm"
    waited=0
    while [ "$waited" -lt 180 ] && kill -0 "$ct" 2>/dev/null; do
        sleep 5
        waited=$((waited + 5))
    done
    kill -KILL "$vm" 2>/dev/null
) &

wait "$ct"
