#!/bin/sh
R="$HOME/bench-shared/pr2"
cd "$R" || exit 1
/usr/bin/python3 -I pr2-gates.py "$R" "$R/pr2.json" > pr2.txt 2>&1
/usr/bin/python3 -I quickjs.py "$R" "$HOME/bench-shared/percommit/qjs.wasm" "$R/quickjs.json" > quickjs.txt 2>&1
echo "all done" >> pr2.txt
