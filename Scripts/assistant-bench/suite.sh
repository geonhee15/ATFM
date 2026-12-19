#!/bin/bash
# suite.sh <tag> — every scenario several times against build/ATFM.app (./build.sh debug first), then the summary.
# A: a two-action task · B: the user touches while the model thinks · C: stopped with the button held ·
# D: the app in front changes before a click · E: new words in the middle of an answer · F0/F: the watcher reads
# a screen that stays / that the user leaves · G: new words at the permission card · H: marks, then the app
# changes · I: the service is busy once for the conversation and once for the hands.
HERE="$(cd "$(dirname "$0")" && pwd)"; T=${1:-run}; r() { "$HERE/run.sh" "$T" "$@" >/dev/null 2>&1; }
for i in 1 2 3 4 5; do r A-new 9 "idle:99999;call;right:;allow!;wait:5!;close" $i; done
for i in 1 2 3 4 5; do r A-old 9 "idle:99999;call;right:;allow!;wait:5!;close" $i; done
for i in 1 2 3 4 5 6 7 8 9 10; do r B 9 "idle:99999;call;right:;allow!;wait:1.6!;idle:0!;wait:4.5!;close" $i; done
for i in 1 2 3; do r C 7 "idle:99999;call;right:;allow!;wait:1.6!;stop!;wait:2!;close" $i; done
for i in 1 2 3; do r D 9 "idle:99999;call;right:;allow!;wait:1.2!;scene:Safari|com.apple.Safari|뉴스!;wait:5!;close" $i; done
for i in 1 2 3; do r E 9 "idle:99999;call;right:첫 질문!;wait:0.8!;say:둘째 질문!;wait:5!;close" $i; done
for i in 1 2 3; do r F0 8 "watch;look!;wait:5!;close" $i; done
for i in 1 2 3; do r F 8 "watch;look!;wait:0.5!;scene:Safari|com.apple.Safari|뉴스!;wait:5!;close" $i; done
for i in 1 2 3; do r G 8 "idle:99999;call;right:;say:아니 그거 말고 메모장에!;wait:3!;close" $i; done
for i in 1 2 3; do r H 9 "idle:99999;call;right:어디 눌러?;wait:1.5!;scene:Safari|com.apple.Safari|뉴스!;wait:2!;close" $i; done
for i in 1 2 3; do r I 12 "idle:99999;call;right:;allow!;wait:7!;close" $i; done
/usr/bin/python3 -I "$HERE/analyze.py" "$T"
