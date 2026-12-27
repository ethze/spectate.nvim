#!/bin/sh
# Runs every test in its own process, a few at a time.
cd "$(dirname "$0")" || exit 1
python3 - <<'P' | xargs -P 6 -I{} sh -c 'python3 test_spectate.py {} >/tmp/af.$$ 2>&1; r=$?; [ $r = 0 ] && echo "ok   {}" || { echo "FAIL {}"; cat /tmp/af.$$; }; rm -f /tmp/af.$$; exit $r'
import sys
sys.dont_write_bytecode = True
import test_spectate as t
for name in t.unittest.TestLoader().getTestCaseNames(t.Follow):
    print("Follow." + name)
P
