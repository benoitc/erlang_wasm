# The wasm_storage tree for step 1b. The cold compile sweep itself (G3) runs
# on the second host, so that this one keeps to the timed runs.
. $HOME/sqlp/scripts/lib.sh
cd $S
rsync -a --exclude _build --exclude _checkouts ws-main2/ ws-i644/
mkdir -p ws-i644/_checkouts && ln -sfn $S/ew-i644 ws-i644/_checkouts/wasm
(cd ws-i644 && rebar3 as test compile > $S/out/build-ws-i644.log 2>&1)
