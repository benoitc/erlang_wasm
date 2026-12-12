#!/bin/bash
# On the mini, in ~/bench-shared/wfs: unpack and build both trees in the
# test profile, which defines TEST, give the base the same test-only export
# the change has, and make the data the runs read.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
D=$HOME/bench-shared/wfs
cd "$D"
for s in base change; do
  rm -rf $s && mkdir $s && tar -xzf $s.tgz -C $s
done
# The base exports the two 0.3 imports to the harness as the change does.
python3 - <<'PY'
p = "base/src/wasi/wasi_p3_filesystem.erl"
s = open(p).read()
old = "-export([filesystem/1]).\n"
new = old + "\n-ifdef(TEST).\n-export([read_via_stream/2, read_directory/1]).\n-endif.\n"
assert s.count(old) == 1
open(p, "w").write(s.replace(old, new, 1))
PY
for s in base change; do
  (cd $s && rebar3 as test compile >/dev/null 2>&1 && echo "built $s")
  (cd $s && ERL_LIBS=$D/$s/_build/test/lib erl -noshell -eval '
     {module, M} = code:ensure_loaded(wasi_p3_filesystem),
     true = erlang:function_exported(M, read_via_stream, 2),
     true = erlang:function_exported(M, read_directory, 1),
     io:format("exports ok~n"), halt().')
done
nm change/priv/wasi_file_nif.so | grep -q readdir_types && echo "change NIF has readdir_types"
nm base/priv/wasi_file_nif.so | grep -q readdir_types && echo "BASE HAS readdir_types" || echo "base NIF is main's"
rm -rf data out timed.tsv redo.log progress.log && mkdir -p data
(cd change && ERL_LIBS=$D/change/_build/test/lib escript $D/wfs.escript setup $D/data)
ls data | head; ls data/d500 | wc -l
echo "setup done $(date)"
