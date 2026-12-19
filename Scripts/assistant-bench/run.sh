#!/bin/bash
# run.sh <tag> <scenario> <seconds> <play> [n] — one run of the Assistant against the local stand-in server.
# Made-up screen, no real input, no real API. Raw logs stay in $OUT/<tag>/<scenario>-<n>.
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${ATFM_BENCH_OUT:-${TMPDIR:-/tmp}/atfm-assistant-bench}"; R="$OUT/$1/$2-${5:-1}"; rm -rf "$R"; mkdir -p "$R/data"
PORT=$((20000 + RANDOM % 20000))
/usr/bin/python3 -I "$HERE/stub.py" $PORT "$R/req.log" "$HERE/scenarios/${2%0}.json" > "$R/stub.out" 2>&1 & STUB=$!
perl -e 'select(undef,undef,undef,0.6)'
cd "$ROOT"
env ATFM_DEBUG_CLAUDE_KEY=stub-key-not-real ATFM_DEBUG_CLAUDE_URL=http://127.0.0.1:$PORT ATFM_DEBUG_ASSISTANT=x ATFM_DEBUG_ASSISTANT_PLAY="$4" ATFM_DEBUG_DATA_DIR="$R/data" ATFM_DEBUG_SCHOOL_SAMPLE=1 ATFM_DEBUG_FILTER=off ATFM_DEBUG_NOTCH=off ATFM_DEBUG_NOWPLAYING_SAMPLE=none perl -e "alarm $3; exec @ARGV" build/ATFM.app/Contents/MacOS/ATFM > "$R/app.log" 2>&1
kill $STUB 2>/dev/null
grep -c "ATFM assistant" "$R/app.log"
