#!/bin/sh
# Build the two sides of the argument-check measurement and run its gates.
#
#   test/audit/raw/component-check/run.sh CHANGE [ROOT]
#
# Run it from a checkout of component-tools. CHANGE is the commit of the
# argument check, the second of the branch; ROOT is where the trees and the
# results go ($HOME/bench-shared/component-check by default). BASE is the
# main the branch is based on, f47af10 (0.14.0) unless it is set. Each side is
# a `git archive', never a rebuild in place. Set ERL to the emulator to run,
# as on the Mac mini: ERL=/opt/homebrew/bin/erl.
set -eu
CHANGE="$1"
R="${2:-$HOME/bench-shared/component-check}"
here="$(cd "$(dirname "$0")/../../../.." && pwd)"
mkdir -p "$R"
for side in base change; do
  rm -rf "$R/ew-$side"
  mkdir -p "$R/ew-$side"
done
git -C "$here" archive "${BASE:-f47af10}" | tar -x -C "$R/ew-base"
git -C "$here" archive "$CHANGE" | tar -x -C "$R/ew-change"
for side in base change; do
  (cd "$R/ew-$side" && rebar3 compile)
done
mkdir -p "$R/cb"
erlc -o "$R/cb" "$here/bench/paths/checkbench.erl"
cp "$here/test/audit/raw/component-check/gates.py" "$R/"
{
  echo "base ${BASE:-f47af10} $(git -C "$here" rev-parse "${BASE:-f47af10}")"
  echo "change $(git -C "$here" rev-parse "$CHANGE")"
  echo "checkbench $(shasum -a 256 "$here/bench/paths/checkbench.erl" | cut -d' ' -f1)"
  echo "gates.py $(shasum -a 256 "$R/gates.py" | cut -d' ' -f1)"
  echo "otp $(${ERL:-erl} -noshell -eval 'io:format("~s", [erlang:system_info(otp_release)]), halt().')"
} > "$R/manifest.txt"
cd "$R"
/usr/bin/python3 -I gates.py "$R" "$R/gates.json" > gates.txt 2>&1
echo "all done" >> gates.txt
