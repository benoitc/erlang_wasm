#!/bin/sh
# On the mini, under the bench lock: fetch the rootfs, build the trees, run
# the gates. Run with nohup sh cbgo.sh > cbgo.log 2>&1 &
C=$HOME/cbench
cd $C || exit 1
if [ ! -s fix/alpine.erofs ]; then
  rm -rf ukfetch && mkdir ukfetch && tar -x -C ukfetch -f uk2.tar && mkdir -p ukfetch/priv
  (cd ukfetch && zsh -lc "escript scripts/fetch-distro.escript 0.3.0-261130-3ef745b alpine") || { echo "fetch failed"; exit 1; }
  f=$(find ukfetch -name alpine.erofs | head -1)
  [ -n "$f" ] && cp "$f" fix/alpine.erofs || { echo "no alpine.erofs"; exit 1; }
  rm -rf ukfetch
fi
echo "alpine $(md5 -q fix/alpine.erofs)"
perl -e 'alarm shift; exec @ARGV' 3600 sh setup.sh || { echo "setup failed"; exit 1; }
perl -e 'alarm shift; exec @ARGV' 10800 python3 cbrun-direct.py > results-direct.txt 2>&1
echo "run exit $?"
