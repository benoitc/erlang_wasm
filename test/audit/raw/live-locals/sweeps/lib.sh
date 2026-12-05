# Shared by the sweep scripts: wait until the 5-minute load is under LOADMAX.
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
S=$HOME/sqlp
LOADMAX=${LOADMAX:-4.5}
waitq() {
  while :; do
    L=$(sysctl -n vm.loadavg | awk '{print $3}')
    awk -v l=$L -v m=$LOADMAX 'BEGIN{exit !(l<m)}' && break
    echo "$(date) waiting, load $L" >> $OUT/wait.log
    sleep 20
  done
}
# The arms of sweep I, in the order they run: forwards on odd sweeps, backwards
# on even ones, so each neighbouring pair of arms is run in both orders.
order() { # i arms...
  i=$1; shift
  if [ $((i % 2)) -eq 1 ]; then echo "$@"
  else r=""; for a in "$@"; do r="$a $r"; done; echo $r; fi
}
