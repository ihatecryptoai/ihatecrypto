#!/bin/zsh
# The definition of done: every agent runs it before it says «done». It stops at the first failure and says what failed.
#   1. swift build, the tests' build and swift test (passed/failed counts), then ./lint.sh
#   2. uitest scenarios on the Dev copy's debug API (port 51790; never the installed app on 51789), with a picture of
#      the window after each; a Dev built before the newest source is rebuilt here, while the tests run
#   3. a separate Claude reviews each picture against the design rules below: a fresh eye, not the author's
# What runs follows what changed since the last green (the owner, 2026-11-19: a UI change needs no chat model, and the
# model made every run slow and different):
#   only Tests or code under the window        build, tests, lint
#   the window's code (Sources/IhatecryptoApp)  + the "smoke" scenarios without a model (the local parsers draw the
#                                                 cards: seconds, the same card every run) and their review
#   what the model reads or writes (CHAT below)  + the same scenarios through the chat model
# Green = everything passed: .build/done/summary.json (what ran, counts, verdicts, pictures), then .build/done/stamp
# with the time this run started, so an edit made while it ran stays unchecked.
#   ./done.sh                          the checks what changed needs; logs, pictures and reviews in .build/done/
#   ./done.sh [scenario words…]        those scenarios, through the chat model (a change in what the chat answers)
#   ./done.sh --no-model [words…]      those scenarios without the model
#   ./done.sh --skip "why"             the change didn't touch what this checks: only record that
#   ./done.sh --stale                  the project's Stop hook: exit 2 while Sources or Tests changed after the last stamp
cd "${0:A:h}"
OUT=.build/done STAMP=.build/done/stamp
mkdir -p $OUT
case $1 in
--stale)
  grep -qE '"stop_hook_active": ?true' && exit 0   # stdin is the hook's JSON; remind once, never loop
  [[ -f $STAMP && -z $(find Sources Tests -type f -newer $STAMP -print -quit) ]] && exit 0
  echo 'App/Sources or App/Tests changed after the last App/done.sh. Run App/done.sh (it picks the checks from what changed; words run those scenarios through the model) until it is green (the change needs none of it: App/done.sh --skip "why"), then say done.' >&2
  exit 2;;
--skip)
  [[ -n $2 ]] || { echo 'Say why: ./done.sh --skip "why"' >&2; exit 1 }
  echo "$(date '+%F %R')  skip: $2" >> $OUT/history; touch $STAMP; exit 0;;
esac

model=1 nomodel=0
[[ $1 == --no-model ]] && { model=0 nomodel=1; shift }
words=("$@")
# What changed since the last green picks the UI step: the window's code → the smoke scenarios; what the model reads or
# writes (the forms, its prompts, the model clients, Jev) → through the model. No stamp yet: everything counts as changed.
# The window and the local parsers that draw its cards → the smoke scenarios; the model's own code → through the model;
# the build's own files (the package, lint, the Xcode project, this script) → build, tests, lint.
CHAT='^Sources/(IhatecryptoCore/(Normalize|ModelEdit|ModelExam|ChatLanguage)\.swift|IhatecryptoApp/(Agent|ChatReplies|Workspace)\.swift|LLM/.*\.swift|Guard/Jev/.*\.swift)$'
changed=(${(f)"$(if [[ -f $STAMP ]]; then find Sources Tests Tools/uitest.py Tools/uitest-scenarios.json Package.swift Package.resolved lint.sh done.sh Xcode/project.yml -type f -newer $STAMP 2>/dev/null; else find Sources -type f; fi)"})
ui_changed=${#${(M)changed:#(Sources/IhatecryptoApp/*|Sources/IhatecryptoCore/*|Tools/uitest*)}}
chat_changed=$(print -l $changed | grep -cE $CHAT)
if (( ! $#words )); then
  (( nomodel )) || (( model = chat_changed ))
  (( ui_changed || chat_changed )) && words=(smoke)
fi
# Nothing changed since the last green and nothing asked for: nothing to check.
if (( ! $#words && ! $#changed )); then echo "nothing in Sources, Tests or the UI tests changed since the last green: nothing to check"; exit 0; fi
# For the owner's analytics: each stage's seconds, and one JSON line per run in runs.jsonl (it accumulates).
zmodload zsh/datetime
typeset -A took
t0=$EPOCHSECONDS stage_at=$EPOCHSECONDS stage_name=
tier=$( (( ! $#words )) && echo build || { (( model )) && echo chat || echo ui } )
stage() { [[ -n $stage_name ]] && took[$stage_name]=$(( EPOCHSECONDS - stage_at )); stage_name=$1 stage_at=$EPOCHSECONDS; [[ -n $1 ]] && echo "── $1" }
record() {  # $1 = green | failed: <what>
  stage ""
  local times="" k; for k in ${(k)took}; do times+="${times:+, }\"$k\": ${took[$k]}"; done
  print -r -- "{\"at\": \"$(date '+%FT%T%z')\", \"head\": \"$(git rev-parse --short HEAD)\", \"tier\": \"$tier\", \"model\": $(( model && $#words ? 1 : 0 )), \"words\": \"${words[*]}\", \"result\": \"${1//\"/'}\", \"seconds\": $(( EPOCHSECONDS - t0 )), \"stages\": {$times}}" >> $OUT/runs.jsonl
  echo "$(date '+%F %R')  ${words[*]}  $1  ($tier, $(( EPOCHSECONDS - t0 )) s)" >> $OUT/history
}
fail() { [[ -n $devpid ]] && wait $devpid 2>/dev/null; echo "\nNOT DONE: $1" >&2; record "failed: ${1%%:*}"; exit 1 }
# One run at a time per checkout: a second one would wipe this one's pictures and drive the same Dev window at once.
zmodload zsh/system
: >> $OUT/lock   # flock doesn't create it
zsystem flock -t 0 -f lock $OUT/lock 2>/dev/null \
  || { echo "another ./done.sh runs in this checkout: waiting for it"; zsystem flock -f lock $OUT/lock || fail "the lock: $OUT/lock" }
rm -rf $OUT/*.log(N) $OUT/shots $OUT/small $OUT/review $OUT/summary.json
touch $OUT/started   # after the lock: a run waiting for it mustn't move this one's start

stage build
{ swift build && swift build --build-tests } > $OUT/build.log 2>&1 \
  || { grep -m 20 'error:' $OUT/build.log || tail -20 $OUT/build.log; fail "swift build: $PWD/$OUT/build.log" }

# The UI step needs a Dev built after the newest source: rebuilt now, beside the tests (two minutes saved).
devstale() {
  local pid=$(lsof -nP -iTCP:51790 -sTCP:LISTEN -t | head -1) newest=(Sources/**/*(.om[1]))
  [[ -z $pid ]] && return 0
  local bin=$(ps -o comm= -p $pid) started=$(date -j -f '%a %b %d %T %Y' "$(LC_ALL=C ps -o lstart= -p $pid)" +%s 2>/dev/null)
  ! (( $(stat -f %m "$bin") >= $(stat -f %m $newest) && ${started:-0} >= $(stat -f %m "$bin") ))
}
devpid=
if (( $#words )) && devstale; then
  echo "── Dev: rebuilding beside the tests ($OUT/dev.log)"
  DEV_FOR_DONE=$$ Tools/dev.sh relaunch --build > $OUT/dev.log 2>&1 &
  devpid=$!
fi

stage tests
# Only the test targets the change can reach (Tools/affected-tests.py): a window change runs the window's 118 tests, not
# all 934. The package's files, an unclaimed file or no stamp run them all.
filter=$( (( $#changed )) && print -l $changed | python3 Tools/affected-tests.py || echo all )
# The executor's and the RPC clients' waits between reads (for real exchanges) at 2 %: the tests' stubs answer at once
# (networkPause, Debug only). 62 s → 9 s for WalletTests.
export IHATECRYPTO_TEST_PAUSE=0.02
case $filter in
all)  echo "all test targets"; swift test --skip-build > $OUT/test.log 2>&1; rc=$?;;
none) echo "no test target reaches what changed"; : > $OUT/test.log; rc=0;;
*)    echo "the test targets the change reaches: $(print -r -- $filter | tr -d '^()\\' | sed 's/\.$//')"; swift test --skip-build --filter $filter > $OUT/test.log 2>&1; rc=$?;;
esac
# Swift Testing: a «✘ Test … failed after» line per failed test, and a «Test run with N tests» line per run (several).
failed=$(grep -E '^[^ ]+ Test .* failed after' $OUT/test.log | grep -vc ' Test run with ')
total=$(awk '/ Test run with [0-9]+ tests? /{for (i = 1; i < NF; i++) if ($i == "with") { s += $(i + 1); break }} END {print s + 0}' $OUT/test.log)
passed=$(( total - failed ))
echo "$passed passed, $failed failed"
(( rc == 0 )) || { grep -E '^[^ ]+ Test .* failed after|error:' $OUT/test.log | grep -v ' Test run with ' | head -20
                   fail "swift test ($failed failed): $PWD/$OUT/test.log" }

stage lint
./lint.sh > $OUT/lint.log 2>&1 || { head -30 $OUT/lint.log; fail "./lint.sh: $PWD/$OUT/lint.log" }

stage UI
# The token is in the sandbox's container; a Dev from before the sandbox kept it outside.
api() { curl -sf -m 3 -o /dev/null -H "Authorization: Bearer $(cat ~/Library/Containers/app.ihatecrypto.mac.dev/Data/Library/Application\ Support/ihatecrypto-dev/debug-token 2>/dev/null || cat ~/Library/Application\ Support/ihatecrypto-dev/debug-token 2>/dev/null)" http://127.0.0.1:51790/state }
if [[ -n $devpid ]]; then
  wait $devpid || fail "the Dev rebuild: $PWD/$OUT/dev.log ($(tail -1 $OUT/dev.log))"
fi
if (( ! $#words )); then
  ui="skipped: nothing the window shows changed since the last green (./done.sh <words> runs those scenarios)"
elif ! api; then
  fail "the UI step needs the Dev copy's debug API on 51790 and it doesn't answer: open ~/Applications/'ihatecrypto Dev.app', turn on Settings › Debugging › Local debug API, run again."
else
  devstale && fail "the Dev copy runs a build older than Sources: Tools/dev.sh relaunch --build (Dev was busy when this run tried), run again."
  mkdir -p $OUT/shots
  # «smoke» is the set, not a word in a name: uitest.py runs the smoke scenarios when it gets no words.
  [[ $words == smoke ]] && set -- || set -- $words
  (( model )) && echo "through the chat model" || echo "without a model: the local parsers draw the cards"
  env -u IHATECRYPTO_APP UITEST_SHOTS=$PWD/$OUT/shots UITEST_NO_MODEL=$(( !model )) UITEST_SMOKE=1 python3 Tools/uitest.py "$@" | tee $OUT/uitest.log
  (( pipestatus[1] == 0 )) || fail "uitest: $PWD/$OUT/uitest.log"
  ui=$(tail -1 $OUT/uitest.log)
fi
[[ $ui == skipped* ]] && echo "$ui"   # uitest already printed its own last line

shots=($OUT/shots/*.png(N))
if [[ $ui != skipped* ]]; then
  (( $#shots )) || fail "the UI step left no pictures: no scenario name contains «${words[*]}», all were skipped, or screencapture lacks the Screen Recording right"
  stage "design review"
  read -r -d '' RULES <<'EOF'
You are a strict design reviewer for ihatecrypto, a macOS wallet. The picture is its main window right after a UI test sent the chat message of the scenario named above. Layout: a wallet rail on the left, a canvas with framed boards and cards, a floating chat panel. The look is monochrome with one orange accent.

Check the window against these rules:
1. Nothing sticks out: no text, button, chip, logo, badge or shadow crosses its card's edge, nothing overlaps, and no text is cut off or ended with an ellipsis «…», a row's grey second line included (the owner, 2026-11-10: shorter words or a second line, never «…»).
2. Text wraps well in every language (Russian is the longest): no lonely last word on a line of a title, pill, button or card title; button labels stay on one line; a pill or bubble hugs its text instead of stretching across.
3. Orange is rare: the one main button, a selected edge, switches and small links. Never orange text or icons on an orange fill; secondary buttons, menus and pickers are muted (grey fill, normal text). No system-blue buttons, no red buttons.
4. What the chat made is a card on the canvas, and the chat says one short line about it. The model's plain answer has no frame; a framed card in the chat only for a result, a failure or a checklist. Ways to go on are selectable cards inside the chat, under the reply that offered them, at most one marked recommended.
5. A money move is drawn as route step cards with an arrow between every pair: the state in words («Done», «Now») at the picture's top left and nothing in the top-right corner, a kind and a place with its logo («FROM · Solana», «INTO · Jupiter Lend», «BUY · ON BASE»), the amount or title, and a grey «MONEY · NOW → AFTER» (or «WAS → NOW») box with real amounts. A card shows the amount itself, never only «all <coin>».
6. One thing is selected at a time: only the selected or open item has the accent edge. The current wallet or account has a check mark, the others say «Switch», never «In use» or «Use». No bare «Any» on chips.
7. An address is shown whole (two lines are fine) with a Copy button; a copy action is an icon and a word. Buttons carry icons.
8. No card repeats what its neighbour already shows; no empty, placeholder or broken element; the newest board is on top.
9. Readable: enough contrast, labels no smaller than about 11 pt, section headers in one style (capitals, grey).

Intended, not errors: the boards on the canvas are drawn at the zoom in the zoom bar (88 % means 11 pt in the app shows as about 9.7 pt in the picture): judge a size against that zoom; a canvas card partly under the open floating chat panel (the chat floats over the canvas, which pans: the owner kept it on 2026-11-19); the DEV and Test tags and the orange «Debug API» badge by the zoom; a canvas's name in the rail's list is one line, and a long one ends with «…» there and runs past like a ticker under the pointer (the owner kept it on 2026-11-10, the one exception to rule 1); the portfolio is a board on the canvas that runs past the window's bottom edge, and the floating zoom bar (100 %, Fit) sits on top of whatever is under it, so rows it covers there are not an error; a route card's picture is a coin scene whose shapes may be cut by the picture's own frame; the canvas is bigger than the window, so a board cut by the window's edge is normal; a card may wait with Confirm and Cancel inside the chat field, summed up there as a receipt (what it is, how much goes where, «you pay» / «blockchain fees» / «arrives» cells): the owner's pick of 2026-11-05, not a duplicate of the canvas; the chat's messages scroll, so a card cut by the chat panel's top edge is scrolled, not broken; the chat panel floats over the canvas, so a board, a card or a line of the canvas that runs under it is covered by the panel, not cut off or overlapping by mistake (the owner, 2026-11-14: the window is taken as it is; what is inside the panel itself is still held to rule 1); a small square badge by the text cursor in the chat field is macOS's keyboard-layout indicator, not the app's; the portfolio board shows grey placeholder rows while balances refresh; amounts are tiny (a test wallet); the window may be inactive, so switches and tints can look grey.

Answer: the first line is exactly «ОЦЕНКА: хорошо» or «ОЦЕНКА: плохо». «плохо» only if a person would say at first glance that the window looks sloppy or broken, or rule 1 or 3 is clearly broken. Then up to five of the most visible problems, one per line: «- [rule N] where → what is wrong → how to fix», in English. No praise, no nitpicks.
EOF
  mkdir -p $OUT/small $OUT/review
  review() {  # $1 = a picture, named «NN <scenario>»
    local r=$OUT/review/${1:t:r}
    python3 -I - "Scenario: ${${1:t:r}#?? }"$'\n\n'"$RULES" $1 > $r.jsonl <<'EOF'
import base64, json, sys
text, *images = sys.argv[1:]
content = [{"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": base64.b64encode(open(p, "rb").read()).decode()}}
           for p in images] + [{"type": "text", "text": text}]
print(json.dumps({"type": "user", "message": {"role": "user", "content": content}}))
EOF
    # Model and effort from the verify tier in ~/.claude/workflows/swarm.js.
    claude -p --input-format stream-json --output-format stream-json --verbose --model claude-sonnet-5-5 --effort medium \
      --tools "" --setting-sources "" --strict-mcp-config --no-session-persistence < $r.jsonl 2> $r.err \
      | python3 -I -c 'import json, sys
for line in sys.stdin:
    try: m = json.loads(line)
    except ValueError: continue
    if m.get("type") == "result": print(m.get("result") or "")' > $r.txt
  }
  n=0
  for f in $shots; do
    sips -Z 1600 $f --out $OUT/small/${f:t} > /dev/null
    review $OUT/small/${f:t} &
    (( ++n % 8 )) || wait   # all of a smoke run at once (7 pictures): each reviewer is a node process of ~200 MB
  done
  wait
  bad=0
  for f in $shots; do
    t=$OUT/review/${f:t:r}.txt
    echo "── ${f:t:r}"
    if [[ -s $t ]]; then cat $t; else echo "the reviewer didn't answer: $PWD/${t:r}.err"; fi
    grep -q 'ОЦЕНКА: хорошо' $t 2>/dev/null || bad=1
  done
  (( bad )) && fail "design review said «плохо» or didn't answer. Look at the pictures yourself ($PWD/$OUT/shots), fix, run again."
fi

record green
python3 -I - $PWD/$OUT $passed $failed "$ui" $(git rev-parse --short HEAD) $words <<'EOF'
import glob, json, os, sys, time
out, passed, failed, ui, head, *words = sys.argv[1:]
reviews = []
for shot in sorted(glob.glob(os.path.join(out, "shots", "*.png"))):
    txt = os.path.join(out, "review", os.path.basename(shot)[:-4] + ".txt")
    reviews.append({"screenshot": shot, "verdict": "хорошо" if "ОЦЕНКА: хорошо" in open(txt).read() else "плохо", "review": txt})
json.dump({"at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "head": head, "words": words,
           "ran": ["swift build", "swift build --build-tests", "swift test --skip-build", "./lint.sh"]
                  + ([] if ui.startswith("skipped") else ["Tools/uitest.py", "design review"]),
           "tests": {"passed": int(passed), "failed": int(failed)}, "lint": "clean", "ui": ui, "reviews": reviews,
           "run": json.loads(open(os.path.join(out, "runs.jsonl")).read().splitlines()[-1])},
          open(os.path.join(out, "summary.json"), "w"), ensure_ascii=False, indent=2)
EOF
# The start's time: what changed while this ran isn't checked. A --skip made meanwhile (newer) is kept, not undone.
[[ $STAMP -nt $OUT/started ]] || touch -r $OUT/started $STAMP
echo "\nDONE: green in $(( EPOCHSECONDS - t0 )) s ($tier). $PWD/$OUT/summary.json · every run: $PWD/$OUT/runs.jsonl"
