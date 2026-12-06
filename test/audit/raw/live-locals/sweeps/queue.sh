#!/bin/sh
# Runs the jobs dropped in ~/sqlp/queue one at a time, lowest name first, under
# ~/bench.lock, which it takes over from the driver it replaces. A job is a
# shell script; its output goes beside it. `touch ~/sqlp/queue/STOP' ends the
# runner once the queue is empty.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
Q=$HOME/sqlp/queue
mkdir -p $Q/done ~/bench.lock
echo "erlang_wasm kw_run gates queue, $(date)" > ~/bench.lock/owner
while :; do
  J=$(ls $Q/*.sh 2>/dev/null | head -1)
  if [ -z "$J" ]; then
    [ -f $Q/STOP ] && break
    sleep 20; continue
  fi
  echo "$(date) start $(basename $J)" >> $Q/queue.log
  sh "$J" > "$J.log" 2>&1
  echo "$(date) end $(basename $J) exit=$?" >> $Q/queue.log
  mv "$J" "$J.log" $Q/done/
done
rm -rf ~/bench.lock
echo "$(date) stopped" >> $Q/queue.log
