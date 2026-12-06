#!/bin/bash
# End-to-end tests: the real watcher, download popup, screenshot pill, Tidy window and menu bar,
# with every button pressed by code (NEATLY_UI_TEST). Never touches your files: each test gets its own
# temp folder with a fake home (NEATLY_HOME), its own data (NEATLY_DATA_DIR) and screenshot folder.
# Runs headless: nothing appears on screen, nothing takes focus.
#
#   swift build --product neatly && swift build -c release --product neatly-eval && Tests/e2e/run.sh [filter]
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
B=${NEATLY_BIN:-$ROOT/.build/debug/neatly}
E=${NEATLY_EVAL:-$ROOT/.build/release/neatly-eval}
W=$(mktemp -d /tmp/neatly-e2e.XXXXXX)
export NEATLY_HEADLESS=1   # never show a window or take focus while testing
export NEATLY_NOTIFY=".test$$"   # our own "show window" signal: never reaches the neatly you actually run
FILTER=${1:-}
# Whatever happens, stop everything this run started (watchers, Tidy windows) when it ends.
# A Tidy window started from a file list has neither in its command line: find it by its test data folder.
AGENT=dev.neatly.e2e.$$   # a launchd job standing in for the App Store version's "Open at login" agent
cleanup() {
    launchctl bootout "gui/$(id -u)/$AGENT" 2>/dev/null   # first: launchd would start a killed copy again
    pkill -f "$W" 2>/dev/null; pkill -f "neatly-e2e" 2>/dev/null
    for p in $(pgrep -f "neatly tidy"); do ps eww -p "$p" 2>/dev/null | grep -q "NEATLY_DATA_DIR=$W" && kill "$p"; done
}
trap cleanup EXIT
pass=0; fail=0; failed=()

check() {   # check "what" 'shell condition'
    if eval "$2"; then echo "  ✓ $1"; pass=$((pass + 1)); else echo "  ✗ $1"; fail=$((fail + 1)); failed+=("$CUR: $1"); fi
}
waitfor() { for _ in $(seq 1 "${2:-60}"); do eval "$1" && return 0; sleep 1; done; return 1; }
setup() {
    CUR=$1; T=$W/$1
    mkdir -p "$T/home/courses-fall26/cs334" "$T/home/finance" "$T/dl" "$T/shots" "$T/data" "$T/stage"
    export NEATLY_DATA_DIR=$T/data NEATLY_HOME=$T/home NEATLY_SCREENSHOT_DIR=$T/shots
    # Most checks look for exact file names: use the compact style (the default, Title Case with spaces, has its own test).
    [ "${KEEP_DEFAULT_STYLE:-}" = 1 ] || "$B" style --sep dash --case lower >/dev/null 2>&1
    echo "• $1"
}
start() { NEATLY_UI_TEST="$1" "$B" --watch "$T/dl" --ask --screenshots --timeout "${2:-3}" ${3:-} > "$T/log" 2>&1 & PID=$!; sleep 3; }   # $3: extra flags
stop() { kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; }
make() { "$E" --make "$1" "$T/stage" 2>/dev/null | tail -1; }        # a test file, with its "downloaded from" data
arrive() { mv "$1" "$T/dl/"; }                                         # a download finishing = a file appearing
corr() { python3 -c "import json,sys;d=[json.loads(l) for l in open('$T/data/corrections.jsonl')];print(d[-1].get('$1'))" 2>/dev/null; }
want() { [ -z "$FILTER" ] || [[ "$1" == *"$FILTER"* ]]; }
shot() { "$E" --make shot-recipe "$T/stage" >/dev/null 2>&1; mv "$T/stage/Screenshot 2026-10-09 at 11.26.48.png" "$T/shots/"; }

# Warm up: the first run of a new build loads the on-device model (~45 s).
"$B" --force "$ROOT/Package.swift" >/dev/null 2>&1

# ─── Downloads ──────────────────────────────────────────────────────────────
if want dl-save; then setup dl-save; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor 'ls "$T"/home/courses-fall26/cs334/*.pdf >/dev/null 2>&1' 90
    check "moved to the course folder with the suggested name" '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]'
    check "nothing left in Downloads" '[ -z "$(ls "$T/dl")" ]'
    check "logged as your answer (not auto)" '[ "$(corr auto)" = "None" ] && [ "$(corr chosen)" = "cs334-syllabus" ]'
    check "undo info stored on the file" 'xattr "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" | grep -q dev.neatly.original-name'
    "$B" undo "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" >/dev/null
    check "undo puts it back in Downloads with its old name" '[ -f "$T/dl/8812_4471.pdf" ]'
    stop; fi

if want dl-edit; then setup dl-edit; start "dialog:edit:my-os-syllabus"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/my-os-syllabus.pdf" ]' 90
    check "your typed name is used" '[ -f "$T/home/courses-fall26/cs334/my-os-syllabus.pdf" ]'
    check "edit logged for learning" '[ "$(corr chosen)" = "my-os-syllabus" ] && [ "$(corr suggested)" = "cs334-syllabus" ]'
    check "your name is marked as yours" 'xattr "$T/home/courses-fall26/cs334/my-os-syllabus.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want dl-typed-path; then setup dl-typed-path; start "dialog:edit:$T/home/finance/typed-here"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/finance/typed-here.pdf" ]' 90
    check "a typed path moves it there" '[ -f "$T/home/finance/typed-here.pdf" ]'
    stop; fi

if want dl-keep; then setup dl-keep; start "dialog:keep"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "left as is" "$T/log"' 90
    check "Leave as is: same name, still in Downloads" '[ -f "$T/dl/8812_4471.pdf" ]'
    check "never asked again (keep mark)" 'xattr "$T/dl/8812_4471.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want dl-place; then setup dl-place; start "dialog:place:$T/home/finance"
    arrive "$(make turkcell-invoice)"
    waitfor 'ls "$T"/home/finance/*.pdf >/dev/null 2>&1' 90
    check "Select place puts it in the chosen folder" 'ls "$T"/home/finance/invoice-turkcell*.pdf >/dev/null 2>&1'
    stop; fi

if want dl-outside-home; then setup dl-outside-home; start "dialog:edit:/private/tmp/typed-outside"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a typed path outside your home is refused (stays in Downloads)" '[ -f "$T/dl/typed-outside.pdf" ] && [ ! -e /private/tmp/typed-outside.pdf ]'
    stop; fi

# Choose Folder…: "Save Here" in the picker saves right away (the hook goes through the same code as the picker).
if want dl-place-saves; then setup dl-place-saves; start "dialog:place:$T/home/finance" 600
    arrive "$(make turkcell-invoice)"
    waitfor 'ls "$T"/home/finance/*.pdf >/dev/null 2>&1' 90
    check "picking a folder saves at once, no extra Save click, no countdown" 'ls "$T"/home/finance/invoice-turkcell*.pdf >/dev/null 2>&1'
    check "…logged as your choice (not auto)" '[ "$(corr auto)" = "None" ] && [ "$(corr chosenFolder)" = "$T/home/finance" ]'
    check "…in History with the new folder" 'grep -q "finance.\{1,2\}invoice-turkcell" "$T/data/history.jsonl"'
    check "…marked as yours (never asked again)" 'xattr "$T"/home/finance/invoice-turkcell*.pdf | grep -q dev.neatly.keep'
    "$B" undo "$T"/home/finance/invoice-turkcell*.pdf >/dev/null
    check "…undo puts it back in Downloads with its old name" '[ -f "$T/dl/$(ls "$T/dl" | head -1)" ] && [ -z "$(ls "$T/home/finance")" ]'
    stop; fi

if want dl-place-new; then setup dl-place-new; start "dialog:place:$T/home/new place/2026"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a new folder (made in the picker) is created and used" 'ls "$T/home/new place/2026/"invoice-turkcell*.pdf >/dev/null 2>&1'
    stop; fi

if want dl-place-unicode; then setup dl-place-unicode; mkdir -p "$T/home/Ders Notları — Güz"; start "dialog:place:$T/home/Ders Notları — Güz"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "folder with spaces, Turkish letters and a dash" 'ls "$T/home/Ders Notları — Güz/"invoice-turkcell*.pdf >/dev/null 2>&1'
    stop; fi

if want dl-place-downloads; then setup dl-place-downloads; start "dialog:place:$T/dl"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "picking Downloads: renamed, stays in Downloads" 'ls "$T"/dl/invoice-turkcell*.pdf >/dev/null 2>&1 && [ "$(ls "$T/dl" | wc -l | tr -d " ")" = 1 ]'
    stop; fi

if want dl-place-anywhere; then setup dl-place-anywhere; mkdir -p "$W/elsewhere-$CUR"; start "dialog:place:$W/elsewhere-$CUR"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a picked folder outside your home (another drive, say) is used" 'ls "$W/elsewhere-$CUR/"invoice-turkcell*.pdf >/dev/null 2>&1'
    stop; fi

if want dl-place-symlink; then setup dl-place-symlink; ln -s "$T/home/finance" "$T/home/fin-link"; start "dialog:place:$T/home/fin-link"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a folder reached through a link works" 'ls "$T"/home/finance/invoice-turkcell*.pdf >/dev/null 2>&1'
    stop; fi

if want dl-place-taken; then setup dl-place-taken; start "dialog:place:$T/home/finance"
    f=$(make turkcell-invoice)
    arrive "$f"; waitfor 'grep -q "saved as" "$T/log"' 90
    first=$(ls "$T/home/finance")
    check "first file saved" '[ -n "$first" ]'
    cp "$T/home/finance/$first" "$T/stage/keep.pdf"
    stop; start "dialog:edit:$T/home/finance/${first%.pdf}"
    arrive "$(make cs-syllabus)"
    waitfor '[ "$(ls "$T/home/finance" | wc -l | tr -d " ")" = 2 ]' 90
    check "same name already there: nothing overwritten, the new one gets -2" 'cmp -s "$T/home/finance/$first" "$T/stage/keep.pdf" && ls "$T/home/finance" | grep -q -- "-2.pdf"'
    stop; fi

if want dl-place-readonly; then setup dl-place-readonly; mkdir -p "$T/home/locked"; chmod 555 "$T/home/locked"; start "dialog:place:$T/home/locked"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a folder you can't write to: renamed, kept in Downloads" 'ls "$T"/dl/invoice-turkcell*.pdf >/dev/null 2>&1 && [ -z "$(ls "$T/home/locked")" ]'
    check "…and says so instead of failing quietly" 'grep -q "notice: Couldn.t save in" "$T/log"'
    chmod 755 "$T/home/locked"
    stop; fi

if want dl-place-gone; then setup dl-place-gone; start "dialog:place:/Volumes/neatly-unplugged-drive-$$"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a drive that was unplugged: kept in Downloads, says so" 'ls "$T"/dl/invoice-turkcell*.pdf >/dev/null 2>&1 && grep -q "notice: Couldn.t save in" "$T/log"'
    stop; fi

if want dl-place-rule; then setup dl-place-rule
    NEATLY_DATA_DIR=$T/data "$B" style --length short >/dev/null
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['rules']={'learn.northfield.edu':'$T/home/finance'};json.dump(d,open(p,'w'))"
    mkdir -p "$T/home/other"; start "dialog:place:$T/home/other"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "picking another folder beats your rule for this file" 'ls "$T"/home/other/*.pdf >/dev/null 2>&1 && [ -z "$(ls "$T/home/finance")" ]'
    stop; fi

if want dl-place-many; then setup dl-place-many; start "dialog:place:$T/home/finance"
    arrive "$(make turkcell-invoice)"; sleep 1; arrive "$(make cs-syllabus)"
    waitfor '[ "$(ls "$T/home/finance" | wc -l | tr -d " ")" = 2 ]' 120
    check "two downloads in a row, each picked: both land there" '[ "$(ls "$T/home/finance" | wc -l | tr -d " ")" = 2 ] && [ -z "$(ls "$T/dl")" ]'
    stop; fi

# Several downloads at once ("Download all"): one popup for the group, not one per file.
three() { a=$(make cs-syllabus); b=$(make turkcell-invoice); c=$(make northfield-transcript); arrive "$a"; arrive "$b"; arrive "$c"; }
if want dl-batch-folder; then setup dl-batch-folder; start "batch:folder:Semester Papers"
    three
    waitfor '[ "$(ls "$T/dl/Semester Papers" 2>/dev/null | wc -l | tr -d " ")" = 3 ]' 120
    check "one popup for the group" '[ "$(grep -c "one popup for all" "$T/log")" = 1 ] && ! grep -q "folder:" "$T/log"'
    check "all three in the new folder" '[ "$(ls "$T/dl/Semester Papers" | wc -l | tr -d " ")" = 3 ] && [ "$(ls "$T/dl")" = "Semester Papers" ]'
    check "each one named" '[ -f "$T/dl/Semester Papers/cs334-syllabus.pdf" ] && ! ls "$T/dl/Semester Papers" | grep -q "^[0-9_]*\.pdf$"'
    sleep 2
    check "the new names aren't asked about again" '[ "$(grep -c "one popup for all" "$T/log")" = 1 ] && ! grep -q "→.*skip" "$T/log"'
    "$B" undo "$T/dl/Semester Papers/cs334-syllabus.pdf" >/dev/null
    check "undo puts a file back in Downloads" '[ -f "$T/dl/8812_4471.pdf" ]'
    stop; fi

if want dl-batch-wait; then setup dl-batch-wait; start "batch:wait" 3
    three
    waitfor '[ "$(ls "$T/dl" | grep -c "^[0-9_]*\.pdf$")" = 0 ] && [ -f "$T/dl/cs334-syllabus.pdf" ]' 120
    check "no answer: all renamed, all still in Downloads" '[ -f "$T/dl/cs334-syllabus.pdf" ] && [ "$(ls "$T/dl" | wc -l | tr -d " ")" = 3 ] && [ -z "$(find "$T/dl" -mindepth 1 -type d)" ]'
    check "in History as saved while you were away" '[ "$(grep -c "\"auto\":true" "$T/data/history.jsonl")" = 3 ]'
    stop; fi

# "Change nothing" chosen for when you don't answer: the group is left exactly as it arrived.
if want dl-batch-leave; then setup dl-batch-leave; start "batch:wait" 3 --leave-if-away
    three
    waitfor 'grep -q "no answer, left as is" "$T/log"' 120
    sleep 2
    check "Change nothing: no answer, no file renamed or moved" '[ -f "$T/dl/8812_4471.pdf" ] && [ "$(ls "$T/dl" | wc -l | tr -d " ")" = 3 ] && [ -z "$(find "$T/dl" -mindepth 1 -type d)" ] && ! grep -q "saved as" "$T/log"'
    check "not marked as names you chose (Tidy still offers them)" '! xattr "$T/dl/8812_4471.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want dl-batch-keep; then setup dl-batch-keep; start "batch:keep"
    three; names=$(ls "$T/dl")
    waitfor 'grep -q "left as is" "$T/log"' 120
    sleep 2
    check "Leave as Is: nothing renamed" '[ "$(ls "$T/dl")" = "$names" ]'
    stop; fi

if want dl-batch-two; then setup dl-batch-two; start "batch:keep" 2
    a=$(make cs-syllabus); b=$(make turkcell-invoice); arrive "$a"; arrive "$b"
    waitfor '[ "$(grep -c "saved as" "$T/log")" = 2 ]' 120
    check "two at once: the usual popup for each" '! grep -q "one popup for all" "$T/log" && [ "$(grep -c "saved as" "$T/log")" = 2 ]'
    stop; fi

if want dl-countdown; then setup dl-countdown; start "dialog:wait" 3
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/dl/cs334-syllabus.pdf" ]' 90
    check "no answer: renamed, but stays in Downloads (nothing moves unseen)" '[ -f "$T/dl/cs334-syllabus.pdf" ] && [ -z "$(ls "$T/home/courses-fall26/cs334")" ]'
    check "logged as auto (doesn't teach), without what the file said" '[ "$(corr auto)" = "True" ] && [ "$(corr context)" = "None" ]'
    check "in History, as saved while you were away" 'grep -q "\"auto\":true" "$T/data/history.jsonl" && grep -q "cs334-syllabus.pdf" "$T/data/history.jsonl"'
    stop; fi

if want dl-look; then setup dl-look; start "dialog:snapshot=$T/dialog.png" 4
    f=$(make cs-syllabus); cp "$f" "$T/home/courses-fall26/cs334/old-copy.pdf"; arrive "$f"
    waitfor '[ -s "$T/dialog.png" ]' 90
    check "download popup drawn (light and dark)" '[ -s "$T/dialog.png" ] && [ -s "$T/dialog-dark.png" ]'
    waitfor 'grep -q "saved as" "$T/log"' 30
    stop; fi

# "Change nothing" chosen for when you don't answer: same name, same place, even with a rule for that site.
if want dl-countdown-leave; then setup dl-countdown-leave
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['rules']={'learn.northfield.edu':'$T/home/finance'};json.dump(d,open(p,'w'))"
    start "dialog:wait" 3 --leave-if-away
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "no answer, left as is" "$T/log"' 90
    sleep 1
    check "Change nothing: no answer, same name, same place" '[ -f "$T/dl/8812_4471.pdf" ] && [ "$(ls "$T/dl" | wc -l | tr -d " ")" = 1 ] && [ -z "$(ls "$T/home/finance")" ] && ! grep -q "saved as" "$T/log"'
    check "nothing in History, no Undo pill, not marked as your choice" '! grep -q 8812_4471 "$T/data/history.jsonl" 2>/dev/null && ! xattr "$T/dl/8812_4471.pdf" | grep -q dev.neatly.keep'
    stop; fi

# A download that already has a good name keeps it exactly: the popup only offers the folder.
if want dl-good-name; then setup dl-good-name; start "dialog:save"
    f=$(make cs-syllabus); mv "$f" "$T/stage/cs334-syllabus .pdf"; arrive "$T/stage/cs334-syllabus .pdf"
    waitfor 'grep -q "saved as\|left as is\|nothing to suggest" "$T/log"' 90
    check "good name: the popup offers only the folder" 'grep -q "popup: folder only" "$T/log"'
    check "Move: same name (stray space dropped), in the suggested folder" '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ] && [ -z "$(ls "$T/dl")" ]'
    stop; fi

# A good name and no idea where it goes: nothing to suggest, so no popup at all.
if want dl-good-alone; then setup dl-good-alone; start "dialog:save"
    printf 'eggs\nmilk\nbread\n' > "$T/stage/Grocery list for Sunday.txt"; arrive "$T/stage/Grocery list for Sunday.txt"
    waitfor 'grep -q "nothing to suggest\|saved as\|left as is\|skip" "$T/log"' 90
    check "good name, no folder idea: no popup, nothing changes" 'grep -q "nothing to suggest" "$T/log" && [ -f "$T/dl/Grocery list for Sunday.txt" ]'
    stop; fi

# "Rename Only": the suggested name, and the file stays in Downloads.
if want dl-rename-only; then setup dl-rename-only; start "dialog:renameonly"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "Rename Only: renamed, stays in Downloads" '[ -f "$T/dl/cs334-syllabus.pdf" ] && [ -z "$(ls "$T/home/courses-fall26/cs334")" ]'
    stop; fi

# A rule ("Always do this") is followed even when nobody answers.
if want dl-rule; then setup dl-rule
    NEATLY_DATA_DIR=$T/data "$B" style --length short >/dev/null
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['rules']={'learn.northfield.edu':'$T/home/finance'};json.dump(d,open(p,'w'))"
    start "dialog:wait" 3
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "your rule: no answer, still goes to the rule's folder" '[ -f "$T/home/finance/cs334-syllabus.pdf" ]'
    check "the popup said it was your rule" 'grep -q "(your rule)" "$T/log"'
    stop; fi

if want dl-duplicate; then setup dl-duplicate; start "dialog:trash" 3
    f=$(make cs-syllabus); cp "$f" "$T/stage/copy.pdf"
    arrive "$f"
    waitfor 'grep -q "left as is" "$T/log"' 90
    mv "$T/stage/copy.pdf" "$T/dl/8812_4471 (1).pdf"
    waitfor 'grep -q "moved to Trash" "$T/log"' 60
    check "same file again: Move to Trash in the popup trashes the copy" '[ ! -e "$T/dl/8812_4471 (1).pdf" ] && [ -f "$T/dl/8812_4471.pdf" ]'
    stop; fi

if want dl-duplicate-wait; then setup dl-duplicate-wait; start "dialog:wait" 3
    f=$(make cs-syllabus); cp "$f" "$T/stage/copy.pdf"
    arrive "$f"
    waitfor '[ -f "$T/dl/cs334-syllabus.pdf" ]' 90
    mv "$T/stage/copy.pdf" "$T/dl/8812_4471 (1).pdf"
    waitfor '[ "$(grep -c "saved as" "$T/log")" -ge 2 ]' 60
    check "same file again, no answer: both kept, nothing trashed" '[ "$(ls "$T/dl" | wc -l | tr -d " ")" = "2" ] && ! grep -q "Trash" "$T/log"'
    stop; fi

# Not from a browser (curl, an agent): written in pieces with pauses. Must wait until it's really done.
if want dl-slow-writer; then setup dl-slow-writer; start "dialog:save" 3
    f=$(make cs-syllabus); xattr -c "$f"; size=$(stat -f %z "$f")
    half=$((size / 2))
    head -c $half "$f" > "$T/dl/8812_4471.pdf"; sleep 2
    tail -c +$((half + 1)) "$f" >> "$T/dl/8812_4471.pdf"
    waitfor 'grep -q "saved as" "$T/log"' 90
    out=$(find "$T/dl" "$T/home" -name "*.pdf" | head -1)
    check "a file written with a 2 s pause is handled once, complete" '[ "$(grep -c "→\|name ok" "$T/log")" = "1" ] && [ "$(stat -f %z "$out")" = "$size" ]'
    stop; fi

# The file changes while the popup is open: neatly doesn't act on what it saw before; it looks again.
if want dl-changed; then setup dl-changed; start "dialog:wait" 6
    f=$(make cs-syllabus); arrive "$f"
    waitfor 'grep -q "folder:" "$T/log"' 90
    echo "more" >> "$T/dl/8812_4471.pdf"
    waitfor 'grep -q "changed while" "$T/log"' 30
    check "changed while the popup was open: not renamed on old information" 'grep -q "changed while" "$T/log"'
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "…and handled again once it settled" 'grep -q "saved as" "$T/log"'
    stop; fi

if want dl-partial; then setup dl-partial; start "dialog:save"
    f=$(make turkcell-invoice); cp "$f" "$T/dl/EAF2026000123456.pdf.crdownload"; rm "$f"
    sleep 5
    check "an unfinished download is not touched" '[ -f "$T/dl/EAF2026000123456.pdf.crdownload" ] && ! grep -q "→" "$T/log"'
    mv "$T/dl/EAF2026000123456.pdf.crdownload" "$T/dl/EAF2026000123456.pdf"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "handled once, when finished" '[ "$(grep -c "→" "$T/log")" = "1" ]'
    stop; fi

if want dl-skips; then setup dl-skips; start "dialog:save"
    head -c 2000 /dev/urandom > "$T/stage/Install Thing.dmg"; arrive "$T/stage/Install Thing.dmg"
    mkdir "$T/dl/some folder"
    sleep 8
    check "installers are left alone" '[ -f "$T/dl/Install Thing.dmg" ] && ! grep -q "saved as" "$T/log"'
    check "folders are left alone" '[ -d "$T/dl/some folder" ]'
    stop; fi

if want dl-weird-names; then setup dl-weird-names; start "dialog:save"
    f=$(make northfield-transcript); mv "$f" "$T/stage/Ödev \"çözüm\" (1) — final’s copy.pdf"
    arrive "$T/stage/Ödev \"çözüm\" (1) — final’s copy.pdf"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "quotes, accents and dashes in the name: no crash, saved" 'grep -q "saved as" "$T/log"'
    stop; fi

if want dl-burst; then setup dl-burst; start "batch:rename"
    for id in cs-syllabus turkcell-invoice garanti-receipt payslip boarding-pass northfield-transcript homework lab-manual exam-schedule; do
        arrive "$(make $id)"; done
    waitfor '[ "$(grep -c "saved as" "$T/log")" -ge 8 ]' 300
    check "9 downloads at once: one popup, all named (a name that's already fine stays)" '[ "$(grep -c "one popup for all" "$T/log")" = 1 ] && [ "$(grep -c "saved as" "$T/log")" -ge 8 ]'
    check "every file still exists (renamed or with its downloaded name)" '[ "$(find "$T/dl" "$T/home" -type f | wc -l | tr -d " ")" -ge 9 ]'
    check "Downloads is empty or only renamed files" '! ls "$T/dl" | grep -q -E "^(8812_4471|EAF2026)"'
    stop
    # Stopping the watcher mid-burst leaves its requests running in macOS's shared AI service; let them drain,
    # or the next tests wait behind them (a real burst finishes normally — nobody kills neatly halfway).
    sleep 25; fi

# ─── Everyday cases found in the 2026-11-29 bug hunt ───
if want dl-finder-rename; then setup dl-finder-rename
    f=$(make cs-syllabus); mv "$f" "$T/dl/"; old=$(ls "$T/dl")                   # already there when neatly starts
    start "dialog:wait" 2
    mv "$T/dl/$old" "$T/dl/scan 2.pdf"                                            # you rename it in Finder
    sleep 8
    check "a file you rename yourself isn't a new download: your name stays" '[ -f "$T/dl/scan 2.pdf" ]'
    check "…and it's marked as yours" 'xattr "$T/dl/scan 2.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want dl-typed-ext; then setup dl-typed-ext; start "dialog:edit:my report.pdf"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a typed extension isn't doubled" 'find "$T/home" "$T/dl" -name "my report.pdf" | grep -q . && ! find "$T/home" "$T/dl" -name "*.pdf.pdf" | grep -q .'
    stop; fi

if want dl-typed-slash; then setup dl-typed-slash; start "dialog:edit:Invoice 11/2026"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "a slash in a typed name stays part of the name (not a folder)" 'find "$T/home" "$T/dl" -name "Invoice 11-2026.pdf" | grep -q .'
    stop; fi

if want dl-undo-sticks; then setup dl-undo-sticks; start "dialog:save" 2
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    "$B" undo "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" >/dev/null
    sleep 10
    check "after Undo the file isn't named and moved again" '[ -f "$T/dl/8812_4471.pdf" ] && [ ! -e "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]'
    check "…because Undo marks it as yours (screenshots and Tidy rely on that)" 'xattr "$T/dl/8812_4471.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want dl-temp-file; then setup dl-temp-file
    for i in $(seq 1 2000); do echo x > "$T/dl/old-$i.txt"; done                   # a full Downloads folder
    start "dialog:save"
    echo hi > "$T/dl/tmp-123.txt"; sleep 0.5; rm "$T/dl/tmp-123.txt"             # a temporary file, gone within a second
    sleep 4; c1=$(ps -o time= -p $PID); sleep 10; c2=$(ps -o time= -p $PID)
    secs() { echo "$1" | awk -F: '{ if (NF == 3) print $1 * 3600 + $2 * 60 + $3; else print $1 * 60 + $2 }'; }
    check "a file gone before it settled doesn't keep the watcher busy" '[ "$(echo "$(secs $c2) - $(secs $c1) < 3" | bc)" = 1 ]'
    stop; fi

if want undo-marks-yours; then setup undo-marks-yours
    f=$(make cs-syllabus); "$B" --apply "$f" >/dev/null 2>&1                     # renamed without a popup (CLI, review window)
    named=$(ls "$T/stage"/*.pdf | head -1); "$B" undo "$named" >/dev/null
    check "Undo marks the old name as yours, so the watchers don't name it again" 'xattr "$f" 2>/dev/null | grep -q dev.neatly.keep'
    fi

if want shot-german; then setup shot-german; start "none"
    "$E" --make shot-recipe "$T/stage" >/dev/null 2>&1
    mv "$T/stage/Screenshot 2026-10-09 at 11.26.48.png" "$T/shots/Bildschirmfoto 2026-10-09 um 11.26.48.png"
    waitfor 'ls "$T/shots" | grep -qv "^Bildschirmfoto"' 90
    check "a screenshot named in German is named too" 'ls "$T/shots" | grep -q -E "^(smoky|black|chili)"'
    stop; fi

# ─── Open items from the 2026-11-29 bug hunt (0.6.9) ───
if want dl-batch-close; then setup dl-batch-close; start "batch:close"
    three; names=$(ls "$T/dl")
    waitfor 'grep -q "left as is" "$T/log"' 120
    sleep 2
    check "closing the group popup (×) changes nothing" '[ "$(ls "$T/dl")" = "$names" ]'
    check "…and doesn't mark them as names you chose (like closing a single popup)" '! xattr "$T/dl/8812_4471.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want dl-access-back; then setup dl-access-back
    f=$(make cs-syllabus); mv "$f" "$T/dl/"                                      # already there
    chmod 000 "$T/dl"                                                             # not allowed to look (yet)
    start "dialog:save" 2
    waitfor 'grep -q "can.t see" "$T/log"' 10
    chmod 755 "$T/dl"; sleep 6                                                    # allowed now
    check "allowed later: the files already there aren't new downloads" '! grep -q "  →  \|name ok\|saved as" "$T/log" && [ -f "$T/dl/8812_4471.pdf" ]'
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "…and the next download is handled as usual" 'grep -q "saved as" "$T/log"'
    stop; fi

if want shot-access-back; then setup shot-access-back
    shot; chmod 000 "$T/shots"; start "none"
    waitfor 'grep -q "can.t see" "$T/log"' 10
    chmod 755 "$T/shots"; sleep 6
    check "allowed later: screenshots already there aren't renamed" '[ -f "$T/shots/Screenshot 2026-10-09 at 11.26.48.png" ]'
    stop; fi

if want shot-burst; then setup shot-burst; start "none" 40                          # each pill stays 40 s
    "$E" --make shot-recipe "$T/stage" >/dev/null 2>&1; "$E" --make shot-weather "$T/stage" >/dev/null 2>&1
    mv "$T/stage/Screenshot 2026-10-09 at 11.26.48.png" "$T/shots/"
    waitfor 'ls "$T/shots" | grep -qv "^Screenshot"' 90                           # named; its pill is up
    mv "$T/stage/Screenshot 2026-10-11 at 09.20.03.png" "$T/shots/"
    waitfor '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "0" ]' 25
    check "the next screenshot is named while the last one's pill still shows" '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "0" ]'
    stop; fi

if want copy-marks; then setup copy-marks
    printf "Meeting notes\nAgenda: budget review\n" > "$T/stage/IMG_4009.txt"
    "$B" keep "$T/stage/IMG_4009.txt" >/dev/null
    cp "$T/stage/IMG_4009.txt" "$T/stage/IMG_4009 copy.txt"                    # like Finder's Duplicate: marks come along
    check "a copy carries the original's marks along (macOS copies them)" 'xattr "$T/stage/IMG_4009 copy.txt" | grep -q dev.neatly.keep'
    check "…but they're ignored: the copy isn't treated as named by you" '! "$B" --why --no-model "$T/stage/IMG_4009 copy.txt" | grep -q "you chose"'
    check "the original stays yours" '"$B" --why --no-model "$T/stage/IMG_4009.txt" | grep -q "you chose"'
    fi

if want revert-moved; then setup revert-moved; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    stop
    mv "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" "$T/home/courses-fall26/cs334/my syllabus.pdf"   # renamed later
    NEATLY_UI_TEST="menu:History…,history:revert0" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    check "Revert finds the file after you renamed it" '[ -f "$T/dl/8812_4471.pdf" ] && [ ! -e "$T/home/courses-fall26/cs334/my syllabus.pdf" ]'
fi

if want revert-other-file; then setup revert-other-file; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    stop
    rm "$T/home/courses-fall26/cs334/cs334-syllabus.pdf"
    echo "a different file" > "$T/home/courses-fall26/cs334/cs334-syllabus.pdf"     # another file took the name
    NEATLY_UI_TEST="menu:History…,history:revert0" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    check "Revert never moves a different file that took the name" '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ] && [ ! -e "$T/dl/8812_4471.pdf" ]'
    check "…and says the file is gone" 'grep -q "Can.t find" "$T/log"'
fi

if want tidy-locked; then setup tidy-locked
    printf "Meeting notes\nAgenda: budget review and hiring plan\n" > "$T/stage/scan_0001.txt"
    chflags uchg "$T/stage/scan_0001.txt"                                          # Locked in Finder
    NEATLY_UI_TEST="edit0:budget-meeting,rename,done" "$B" tidy "$T/stage/scan_0001.txt" > "$T/log" 2>&1
    chflags nouchg "$T/stage/scan_0001.txt"
    check "a locked file isn't renamed, and the window says so" '[ -f "$T/stage/scan_0001.txt" ] && grep -q "couldn.t rename scan_0001" "$T/log"'
fi

if want import-data; then setup import-data; mkdir -p "$T/old"
    printf '{"separator":" ","lowercase":false,"learnedFrom":0,"examples":[],"rules":{"learn.northfield.edu":"%s"}}\n' "$T/home/courses-fall26" > "$T/old/style.json"
    printf '{"date":"2026-10-01T10:00:00Z","original":"8812_4471.pdf","suggested":"cs334-syllabus","chosen":"os-syllabus","via":"model"}\n' > "$T/old/corrections.jsonl"
    printf '{"id":"6F1D2C3B-0000-4000-8000-000000000001","date":"2026-10-01T10:00:00Z","kind":"download","from":"/a/8812_4471.pdf","to":"/b/os-syllabus.pdf"}\n' > "$T/old/history.jsonl"
    "$B" import-data "$T/old" > "$T/log" 2>&1
    check "moving from the website version: your rules come over" 'grep -q "learn.northfield.edu" "$T/data/style.json"'
    check "…and the names you chose, and History" 'grep -q os-syllabus "$T/data/corrections.jsonl" && grep -q 6F1D2C3B "$T/data/history.jsonl"'
    check "…while this copy's own style stays" 'grep -q "\"separator\" : \"-\"" "$T/data/style.json"'
    "$B" import-data "$T/old" > "$T/log2" 2>&1
    check "…and nothing comes over twice" '[ "$(grep -c os-syllabus "$T/data/corrections.jsonl")" = 1 ] && grep -q "nothing to import" "$T/log2"'
fi

# ─── Learning from your answers (2026-11-30) ───
# Five past answers for Turkcell invoices, all "yes, unchanged" (as the popup logs them).
seed_yes() {
    for i in 1 2 3 4 5; do
        printf '{"date":"2026-11-0%sT10:00:00Z","original":"EAF00%s.pdf","suggested":"invoice-turkcell-%s","chosen":"invoice-turkcell-%s","via":"rules[source+page1]","source":"www.turkcell.com.tr"}\n' $i $i $i $i
    done > "$T/data/corrections.jsonl"
}
if want learn-quiet; then setup learn-quiet; seed_yes; start "dialog:keep"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as\|left as is" "$T/log"' 90
    check "always said yes: renamed without a popup" 'grep -q "no popup: you always kept" "$T/log" && ls "$T"/dl/invoice-turkcell*.pdf >/dev/null 2>&1'
    check "…logged as handled quietly (not as your answer)" '[ "$(corr quiet)" = "True" ] && [ "$(corr auto)" = "True" ]'
    check "…in History, so it can be undone" 'grep -q "invoice-turkcell" "$T/data/history.jsonl"'
    stop; fi

if want learn-quiet-off; then setup learn-quiet-off; seed_yes
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['askLess']=False;json.dump(d,open(p,'w'))"
    start "dialog:keep"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as\|left as is" "$T/log"' 90
    check "\"Ask less\" off: the popup is shown as always" 'grep -q "left as is" "$T/log" && ! grep -q "no popup" "$T/log"'
    stop; fi

if want learn-quiet-edit; then setup learn-quiet-edit; seed_yes
    printf '{"date":"2026-11-06T10:00:00Z","original":"EAF006.pdf","suggested":"invoice-turkcell-6","chosen":"turkcell-bill-nov","via":"rules[source+page1]","source":"www.turkcell.com.tr"}\n' >> "$T/data/corrections.jsonl"
    start "dialog:keep"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as\|left as is" "$T/log"' 90
    check "one recent edit: the popup comes back" 'grep -q "left as is" "$T/log" && ! grep -q "no popup" "$T/log"'
    stop; fi

if want learn-later; then setup learn-later; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    stop
    "$B" feedback > "$T/fb0" 2>&1
    check "nothing changed since: nothing learned" 'grep -q "nothing new" "$T/fb0"'
    mv "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" "$T/home/courses-fall26/cs334/os syllabus.pdf"   # you rename it in Finder
    "$B" feedback > "$T/fb1" 2>&1
    check "renamed later in Finder: learned as your name" 'grep -q "renamed to os syllabus" "$T/fb1" && [ "$(corr via)" = "later" ] && [ "$(corr chosen)" = "os syllabus" ] && [ "$(corr suggested)" = "cs334-syllabus" ]'
    check "…with what the file was about (it teaches future names)" '[ "$(corr original)" = "8812_4471.pdf" ] && [ "$(corr context)" != "None" ]'
    "$B" feedback > "$T/fb2" 2>&1
    check "…only once" 'grep -q "nothing new" "$T/fb2"'
    mv "$T/home/courses-fall26/cs334/os syllabus.pdf" "$T/home/finance/"   # then you move it
    "$B" feedback > "$T/fb3" 2>&1
    check "moved later: learned as the folder for it" '[ "$(corr chosenFolder)" = "$T/home/finance" ] && [ "$(corr chosen)" = "os syllabus" ]'
fi

if want learn-undo; then setup learn-undo; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    stop
    NEATLY_UI_TEST="menu:History…,history:revert0" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    check "Revert in History: learned as \"not this name\"" '[ -f "$T/dl/8812_4471.pdf" ] && [ "$(corr via)" = "undo" ] && [ -z "$(corr chosen)" ] && [ "$(corr suggested)" = "cs334-syllabus" ]'
    "$B" feedback > "$T/fb" 2>&1
    check "…and not learned twice" 'grep -q "nothing new" "$T/fb"'
fi

if want learn-ask-again; then setup learn-ask-again; seed_yes
    "$B" stats > "$T/stats0" 2>&1
    check "stats show what neatly does without asking" 'grep "turkcell.com.tr pdf" "$T/stats0" | grep -q "rename without asking"'
    NEATLY_UI_TEST="home:askagain=0" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    check "the neatly window lists it, and \"Ask Again\" brings the popup back" 'grep -q "ask again for turkcell.com.tr pdf" "$T/log" && grep -q "turkcell.com.tr pdf" "$T/data/style.json"'
    "$B" stats > "$T/stats1" 2>&1
    check "…and the old answers no longer count" '! grep "turkcell.com.tr pdf" "$T/stats1" | grep -q "without asking"'
fi

if want learn-recent-words; then setup learn-recent-words
    # Two PDFs named in the last few minutes, both started with words you typed yourself.
    python3 -c "
import json,datetime
now=datetime.datetime.now(datetime.timezone.utc)
for i,(s,c) in enumerate([('lab-report','expo-07 lab report'),('budget-plan','expo-07 budget')]):
    d=(now-datetime.timedelta(minutes=10-i)).strftime('%Y-%m-%dT%H:%M:%SZ')
    print(json.dumps({'date':d,'original':'f%d.pdf'%i,'suggested':s,'chosen':c,'via':'model'}))
" > "$T/data/corrections.jsonl"
    start "dialog:save"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "words you just kept adding start the next name too" 'ls "$T"/dl/expo-07-*.pdf "$T"/home/*/expo-07-*.pdf 2>/dev/null | grep -q expo-07'
    check "…and the log says so" 'grep -q "your recent words" "$T/log" && [ "$(corr tag)" = "expo-07" ]'
    stop; fi

# ─── Bug hunt 2026-11-30 (rules, folders, settings, updates) ───
if want fix-folder-memory; then KEEP_DEFAULT_STYLE=1 setup fix-folder-memory; start "dialog:place:$T/home/finance"
    arrive "$(make turkcell-invoice)"
    waitfor 'ls "$T"/home/finance/*.pdf >/dev/null 2>&1' 90
    stop; start "dialog:keep"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "left as is" "$T/log"' 90
    check "Title Case names: the next invoice is suggested where you put the last one" 'grep -q "folder: home › finance" "$T/log"'
    stop; fi

if want fix-batch-rule; then setup fix-batch-rule
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['rules']={'learn.northfield.edu':'$T/home/courses-fall26/cs334'};json.dump(d,open(p,'w'))"
    f=$(make cs-syllabus); for n in a b c; do cp "$f" "$T/stage/week-$n.pdf"; done; rm "$f"
    start "batch:wait" 2
    mv "$T"/stage/week-*.pdf "$T/dl/"
    waitfor 'grep -q "saved as" "$T/log"' 120; sleep 3
    check "\"Download all\" from a site with a rule: no answer puts them in the rule's folder" '[ "$(ls "$T/home/courses-fall26/cs334" | wc -l | tr -d " ")" = 3 ] && grep -q "your rule" "$T/log"'
    stop; fi

if want fix-learn-keeps; then setup fix-learn-keeps
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['rules']={'x.org':'/tmp'};d['countdown']=30;json.dump(d,open(p,'w'))"
    mkdir -p "$T/names"; for n in "Lab Report One" "Budget Plan March" "Trip Notes Rome"; do : > "$T/names/$n.pdf"; done
    "$B" learn "$T/names" > "$T/log" 2>&1
    check "neatly learn: your style is learned, your rules and settings stay" 'grep -q "\"x.org\"" "$T/data/style.json" && grep -q "\"countdown\" : 30" "$T/data/style.json" && grep -q "\"separator\" : \" \"" "$T/data/style.json"'
fi

if want fix-settings-outside; then setup fix-settings-outside; start "dialog:keep"
    "$B" style --length detailed > /dev/null 2>&1
    waitfor 'grep -q "settings changed outside neatly" "$T/log"' 20
    check "settings changed in Terminal are picked up by the running app" 'grep -q "settings changed outside neatly" "$T/log"'
    stop; fi

if want dl-general; then setup dl-general; start "dialog:save"
    f=$(make northfield-transcript); mv "$f" "$T/stage/transcript.pdf"   # the site calls everyone's transcript "transcript.pdf"
    arrive "$T/stage/transcript.pdf"
    waitfor 'grep -q "saved as\|left as is\|name ok" "$T/log"' 90
    check "a general name (transcript.pdf) gets a specific one" 'grep -q "transcript.pdf  →  transcript-fall26" "$T/log" && ls "$T"/dl/transcript-fall26.pdf "$T"/home/*/transcript-fall26.pdf "$T"/home/*/*/transcript-fall26.pdf 2>/dev/null | grep -q fall26'
    stop; fi

if want dl-general-keep; then setup dl-general-keep; "$B" style --general keep >/dev/null
    start "dialog:save"
    f=$(make northfield-transcript); mv "$f" "$T/stage/transcript.pdf"
    arrive "$T/stage/transcript.pdf"
    waitfor 'grep -q "saved as\|left as is\|name ok\|nothing to suggest" "$T/log"' 90
    check "…unless you chose to keep general names" '! grep -q "transcript.pdf  →" "$T/log" && [ -z "$(ls "$T"/dl/transcript-fall26.pdf 2>/dev/null)" ]'
    stop; fi

# ─── How browsers really download ───
if want dl-firefox; then setup dl-firefox; start "dialog:save"
    # Firefox: an EMPTY file with the final name + a .part it writes into, then the .part replaces the empty one.
    : > "$T/dl/EAF2026000123456.pdf"; f=$(make turkcell-invoice); cp "$f" "$T/dl/EAF2026000123456.pdf.part"; rm "$f"
    sleep 4
    check "Firefox: the empty placeholder is not touched" '! grep -q "→" "$T/log" && [ -f "$T/dl/EAF2026000123456.pdf" ]'
    mv -f "$T/dl/EAF2026000123456.pdf.part" "$T/dl/EAF2026000123456.pdf"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "Firefox: the real file is handled when it lands" 'ls "$T/home/finance" "$T/dl" 2>/dev/null | grep -q invoice-turkcell'
    stop; fi

if want dl-safari; then setup dl-safari; start "dialog:save"
    # Safari: downloads into "x.pdf.download/" (a folder), then renames it to the finished file.
    mkdir "$T/dl/EAF2026000123456.pdf.download"; f=$(make turkcell-invoice); cp "$f" "$T/dl/EAF2026000123456.pdf.download/data"; sleep 3
    mv "$f" "$T/stage/real.pdf"; rm -rf "$T/dl/EAF2026000123456.pdf.download"; mv "$T/stage/real.pdf" "$T/dl/EAF2026000123456.pdf"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "Safari: handled once, after it finished" '[ "$(grep -c "→\|name ok" "$T/log")" = "1" ]'
    stop; fi

if want dl-vanished; then setup dl-vanished; start "dialog:wait" 4
    arrive "$(make cs-syllabus)"; sleep 2; rm -f "$T/dl/8812_4471.pdf"     # you deleted it while the popup was open
    sleep 8
    check "file gone while the popup is open: no crash, watcher keeps going" 'kill -0 $PID 2>/dev/null'
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "EAF2026000123456" "$T/log"' 60
    check "…and the next download still works" 'grep -q "EAF2026000123456" "$T/log"'
    stop; fi

if want dl-typed-odd; then setup dl-typed-odd; start "dialog:edit:.Q3: report"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "typed name starting with a dot doesn't hide the file" '! find "$T/home" "$T/dl" -name ".*.pdf" | grep -q .'
    check "a colon in a typed name becomes a dash" 'find "$T/home" "$T/dl" -name "*Q3- report*" | grep -q .'
    stop; fi

if want dl-locked; then setup dl-locked; start "dialog:save"
    f=$(make cs-syllabus); arrive "$f"; chflags uchg "$T/dl/8812_4471.pdf"    # locked after it arrived
    waitfor 'grep -q -E "saved as|couldn|left as is" "$T/log"' 90; sleep 2
    check "locked file: says it couldn't rename, file untouched" 'grep -q "couldn.t rename" "$T/log" && [ -f "$T/dl/8812_4471.pdf" ]'
    check "locked file: no crash, watcher keeps going" 'kill -0 $PID 2>/dev/null'
    chflags -R nouchg "$T" 2>/dev/null
    stop; fi

if want dl-no-access; then setup dl-no-access
    chmod 000 "$T/dl"
    "$B" --watch "$T/dl" --ask > "$T/log" 2>&1 & PID=$!; sleep 4
    check "no permission for Downloads: says so (not silent)" 'grep -q -i "can.t see\|no access\|permission" "$T/log"'
    chmod 755 "$T/dl"; stop; fi

# ─── Screenshots ────────────────────────────────────────────────────────────

if want shot-keep; then setup shot-keep; start "none"
    shot; waitfor 'ls "$T/shots" | grep -qv "^Screenshot"' 90
    check "named in place, no popup" 'ls "$T/shots" | grep -q -E "^(smoky|black|chili)"'
    waitfor '[ -s "$T/data/corrections.jsonl" ]' 20     # written when the pill closes
    check "pill timed out: logged as auto" '[ "$(corr auto)" = "True" ]'
    stop; fi

if want shot-edit; then setup shot-edit; start "edit:chili-night"
    shot; waitfor '[ -f "$T/shots/chili-night.png" ]' 90
    check "pill: typed name used" '[ -f "$T/shots/chili-night.png" ]'
    check "pill: edit logged as yours" '[ "$(corr chosen)" = "chili-night" ] && [ "$(corr auto)" = "None" ]'
    stop; fi

if want shot-undo; then setup shot-undo; start "undo"
    shot; waitfor 'grep -q undone "$T/log"' 90
    check "pill: Undo restores the original name" '[ -f "$T/shots/Screenshot 2026-10-09 at 11.26.48.png" ]'
    stop; fi

if want shot-redo; then setup shot-redo; start "redo"
    shot; waitfor 'grep -q -E "another name|no other name" "$T/log"' 90; sleep 25
    names=$(grep -o -E "→  [^ ]+|another name: [^ ]+" "$T/log" | awk '{print $NF}')
    check "pill: ↻ never repeats a name" '[ "$(echo "$names" | sort | uniq -d | wc -l | tr -d " ")" = "0" ]'
    stop; fi

if want shot-app; then setup shot-app; NEATLY_DATA_DIR=$T/data "$B" style --app on >/dev/null; NEATLY_FRONT_APP=Safari start "none"
    shot; waitfor 'ls "$T/shots" | grep -qv "^Screenshot"' 90
    check "app name added (…-in-safari)" 'ls "$T/shots" | grep -q -- "-in-safari"'
    stop; fi

if want shot-paused; then setup shot-paused; NEATLY_UI_TEST="menu:Pause" "$B" --watch "$T/dl" --screenshots --menubar > "$T/log" 2>&1 & PID=$!; sleep 5
    shot; sleep 8
    check "menu Pause: screenshot left alone" '[ -f "$T/shots/Screenshot 2026-10-09 at 11.26.48.png" ]'
    stop; fi

if want shot-cleanshot; then setup shot-cleanshot; start "none"
    "$E" --make shot-recipe "$T/stage" >/dev/null 2>&1
    mv "$T/stage/Screenshot 2026-10-09 at 11.26.48.png" "$T/shots/CleanShot 2026-11-12 at 10.04.11@2x.png"
    waitfor 'ls "$T/shots" | grep -qv "^CleanShot"' 90
    check "CleanShot screenshots are named too" 'ls "$T/shots" | grep -qv "^CleanShot"'
    stop; fi

if want shot-recording; then setup shot-recording; start "none"
    cp "$(cd "$(dirname "$0")" && pwd)/fixtures/recipe-recording.mov" "$T/stage/r.mov"
    mv "$T/stage/r.mov" "$T/shots/Screen Recording 2026-11-16 at 02.19.55.mov"
    waitfor 'ls "$T/shots" | grep -qv "^Screen Recording"' 90
    check "screen recordings are named too" 'ls "$T/shots" | grep -q -E "\.mov$" && ! ls "$T/shots" | grep -q "^Screen Recording"'
    stop; fi

if want shot-two; then setup shot-two; start "none"
    "$E" --make shot-recipe "$T/stage" >/dev/null 2>&1; "$E" --make shot-weather "$T/stage" >/dev/null 2>&1
    mv "$T/stage/Screenshot 2026-10-09 at 11.26.48.png" "$T/shots/"; sleep 1
    mv "$T/stage/Screenshot 2026-10-11 at 09.20.03.png" "$T/shots/"      # second one while the first pill shows
    waitfor '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "0" ]' 120
    check "two screenshots in a row: both named" '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "0" ]'
    stop; fi

# ─── Tidy ───────────────────────────────────────────────────────────────────
if want tidy; then setup tidy
    for id in shot-recipe shot-weather error-screenshot; do "$E" --make $id "$T/shots" >/dev/null 2>&1; done
    echo hi > "$T/shots/my notes for monday.txt"
    NEATLY_UI_TEST="edit0:first-one,untick1,rename,done" "$B" tidy "$T/shots" > "$T/log" 2>&1
    check "edited name used" '[ -f "$T/shots/first-one.png" ]'
    check "unticked file untouched" '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "1" ]'
    check "your own name untouched" '[ -f "$T/shots/my notes for monday.txt" ]'
    "$B" undo --last >/dev/null
    check "undo --last restores all" '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "3" ]'
    NEATLY_UI_TEST="rename,undoall,done" "$B" tidy "$T/shots" > "$T/log" 2>&1
    check "Undo All in the window restores all" '[ "$(ls "$T/shots" | grep -c "^Screenshot")" = "3" ]'
fi

# A big folder: newest first, and a time choice. Files outside the chosen time are left alone, and switching to
# a longer time names the newly shown files too (what was found before is kept).
if want tidy-span; then setup tidy-span; mkdir -p "$T/big"
    for i in $(seq -w 1 30); do printf "Meeting notes %s\nAgenda: budget review and hiring plan\n" $i > "$T/big/scan_00$i.txt"; done
    for i in $(seq -w 1 10); do touch -t "$(date -v-3d +%Y%m%d%H%M)" "$T/big/scan_00$i.txt"; done
    for i in $(seq 11 20); do touch -t "$(date -v-60d +%Y%m%d%H%M)" "$T/big/scan_00$i.txt"; done
    for i in $(seq 21 30); do touch -t "$(date -v-800d +%Y%m%d%H%M)" "$T/big/scan_00$i.txt"; done
    NEATLY_TIDY_MTIME=1 NEATLY_TIDY_SPAN=7 NEATLY_UI_TEST="span:365,rename,done" "$B" tidy "$T/big" > "$T/log" 2>&1
    check "started with the last 7 days: 10 files read first" '[ "$(grep -m10 "tidy: scan" "$T/log" | grep -c "scan_00\(0[1-9]\|10\)")" = 10 ]'
    check "switched to the last year: those 20 renamed" '[ "$(ls "$T/big" | grep -c "^scan_")" = 10 ]'
    check "older files (outside the time) left alone" '[ "$(ls "$T/big" | grep -c "^scan_00[23]")" = 10 ] && [ -f "$T/big/scan_0030.txt" ]'
fi

# A file neatly can't read stays editable: type a name, Rename works (v0.3.0 locked the field — dead end).
if want tidy-noidea; then setup tidy-noidea
    echo "x" > "$T/stage/certificate_of_attendance.doc"
    NEATLY_UI_TEST="edit0:attendance-certificate,rename,done" "$B" tidy "$T/stage/certificate_of_attendance.doc" > "$T/log" 2>&1
    check "no suggestion, but typing a name and Rename works" '[ -f "$T/stage/attendance-certificate.doc" ]'
fi

# ─── History: Revert, Always do this, Undo Last Download ───────────────────────
if want history; then setup history; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    stop
    NEATLY_UI_TEST="menu:History…,history:always0,history:snapshot=$T/history.png,history:revert0" \
        "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 6; stop
    check "Revert puts the download back in Downloads with its old name" '[ -f "$T/dl/8812_4471.pdf" ] && [ ! -e "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]'
    check "…and marks it put back" 'grep -q "\"reverted\":true" "$T/data/history.jsonl"'
    check "Always do this saves a rule for the site" 'grep -q "learn.northfield.edu" "$T/data/style.json"'
    check "History window drawn (light and dark)" '[ -s "$T/history.png" ] && [ -s "$T/history-dark.png" ]'
    NEATLY_UI_TEST="menu:Undo Last Download" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 4; stop
    check "Undo Last Download with nothing left: says so, no crash" 'grep -q -i "no item\|nothing" "$T/log"'
fi

if want undo-download; then setup undo-download; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]' 90
    stop
    NEATLY_UI_TEST="menu:Undo “cs334-syllabus.pdf”" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 4; stop
    check "menu Undo Last Download puts it back" '[ -f "$T/dl/8812_4471.pdf" ]'
    check "…and says so" 'grep -q "notice: Put back" "$T/log"'
fi

if want forget; then setup forget; start "dialog:save"
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90; stop
    NEATLY_UI_TEST="home:forget=1,home:online=off" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 4; stop
    check "Forget my history deletes the learning log and History" '[ ! -e "$T/data/corrections.jsonl" ] && [ ! -e "$T/data/history.jsonl" ]'
    check "online lookups can be turned off" 'grep -q "\"onlineLookups\" : false" "$T/data/style.json"'
    NEATLY_UI_TEST="home:uninstall=1" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 3; stop
    check "Uninstall button is wired up (tests never really uninstall)" 'grep -q "home: uninstall" "$T/log"'
fi

# ─── Menu bar ───────────────────────────────────────────────────────────────
if want menu; then setup menu
    NEATLY_UI_TEST="menu:Name Length>Long,menu:Date>Date First,menu:Title Case,menu:Copy Screenshots to Clipboard" \
        "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    s=$(cat "$T/data/style.json")
    check "length, date, case, clipboard saved" 'echo "$s" | grep -q detailed && echo "$s" | grep -q prefix && echo "$s" | grep -q "\"lowercase\" : false" && echo "$s" | grep -q "\"copyScreenshots\" : true"'
fi

# ─── The default style: natural names with spaces ───────────────────────────
if want default-style; then KEEP_DEFAULT_STYLE=1 setup default-style; start "dialog:save"
    arrive "$(make turkcell-invoice)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "by default names read naturally: Title Case with spaces, who first, dates spelled out" 'ls "$T/dl" "$T/home/finance" 2>/dev/null | grep -q "^Turkcell Invoice"'
    stop; fi

# ─── Finder: "Rename with neatly" (Services) and "Open With → neatly" ──────────
if want finder; then setup finder
    printf 'a' > "$T/stage/IMG_1.txt"; printf 'b' > "$T/stage/IMG_2.txt"; printf 'c' > "$T/stage/scan 3.txt"
    NEATLY_UI_TEST="service:$T/stage/IMG_1.txt|$T/stage/IMG_2.txt|$T/stage/scan 3.txt,open:$T/stage/IMG_1.txt" \
        "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5
    check "Rename with neatly: the service gets all 3 selected files" 'grep -q "finder: service with 3 item" "$T/log"'
    check "…and opens the review window for them" 'grep -q "dropped 3 item" "$T/log"'
    check "Open With → neatly opens the review window" 'grep -q "dropped 1 item" "$T/log"'
    # Not running when you pick it: macOS starts the app, which passes the files on (sent 3×, opened once).
    "$B" forward-open "$T/stage/IMG_2.txt" "$T/stage/scan 3.txt"; sleep 1
    check "a just-started app hands the files to the running copy" 'grep -q "finder: handed 2 item" "$T/log"'
    check "…once, not three times" '[ "$(grep -c "finder: handed" "$T/log")" = 1 ]'
    stop
    NEATLY_APP_DIR=$T/apps "$B" app-bundle >/dev/null 2>&1
    pl="$T/apps/neatly.app/Contents/Info.plist"
    check "the app offers itself in Open With (never as the default app)" '/usr/libexec/PlistBuddy -c "Print :CFBundleDocumentTypes:0:LSHandlerRank" "$pl" | grep -q Alternate'
    check "the app declares the Rename with neatly service" '/usr/libexec/PlistBuddy -c "Print :NSServices:0:NSMenuItem:default" "$pl" | grep -q "Rename with neatly"'
fi

if want finder-many; then setup finder-many
    mkdir -p "$T/many"; for i in $(seq 1 300); do printf 'x' > "$T/many/IMG_$i.txt"; done
    "$B" --watch "$T/dl" --menubar --offline > "$T/log" 2>&1 & PID=$!; sleep 4
    "$B" forward-open "$T"/many/*.txt; sleep 3
    check "300 files at once: handed over and the review window opens" 'grep -q "dropped 300 item" "$T/log"'
    check "…through a list file, not 300 arguments" 'pgrep -f "tidy --offline --list" >/dev/null'
    check "…and the menu-bar app is still running" 'kill -0 $PID 2>/dev/null'
    check "--offline carries over to the review window (no online lookups there either)" 'pgrep -f "tidy --offline" >/dev/null'
    pkill -f "$T/" 2>/dev/null; stop
fi

if want finder-folders; then setup finder-folders
    mkdir -p "$T/A" "$T/B"
    printf 'Weekly grocery list: eggs, oat milk, spinach, lemons, coffee beans' > "$T/A/IMG_1.txt"
    printf 'Meeting notes: quarterly budget review with the finance team' > "$T/B/IMG_2.txt"
    printf 'Camping checklist: tent, sleeping bag, headlamp, stove' > "$T/stage/IMG_3.txt"
    NEATLY_UI_TEST="edit0:one,edit1:two,edit2:three,rename,done" "$B" tidy "$T/A" "$T/B" "$T/stage/IMG_3.txt" > "$T/log" 2>&1
    check "two folders and a file picked together: every file inside is listed and renamed" '[ -f "$T/A/one.txt" ] && [ -f "$T/B/two.txt" ] && [ -f "$T/stage/three.txt" ]'
fi

if want settings-keep; then setup settings-keep
    "$B" style --date suffix --sep underscore --case title >/dev/null 2>&1
    NEATLY_UI_TEST="home:appearance=dark" "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    s=$(cat "$T/data/style.json")
    check "changing Appearance keeps your other choices (date last, underscores, Title Case)" 'echo "$s" | grep -q suffix && echo "$s" | grep -q "\"separator\" : \"_\"" && echo "$s" | grep -q "\"lowercase\" : false" && echo "$s" | grep -q dark'
fi

# ─── The neatly window (opened from Spotlight/Applications) ──────────────────
if want home; then setup home
    "$E" --make shot-recipe "$T/stage" >/dev/null 2>&1
    NEATLY_UI_TEST="home:length=detailed,home:style=title,home:date=on,home:countdown=10,home:away=leave,home:screenshots=off,home:appearance=light,home:drop=$T/stage/Screenshot 2026-10-09 at 11.26.48.png,home:snapshot=$T/home.png" \
        "$B" --watch "$T/dl" --screenshots --menubar > "$T/log" 2>&1 & PID=$!; sleep 5
    s=$(cat "$T/data/style.json")
    check "appearance (Light) is saved" 'grep -q "\"appearance\" : \"light\"" "$T/data/style.json"'
    check "window choices are saved (length, style, date, countdown)" 'echo "$s" | grep -q detailed && echo "$s" | grep -q prefix && echo "$s" | grep -q "\"countdown\" : 10" && echo "$s" | grep -q "\"lowercase\" : false"'
    check "“Change nothing” if you don't answer is saved" 'echo "$s" | grep -q "\"leaveIfAway\" : true"'
    check "dropping files on the window opens Tidy for them" 'grep -q "dropped 1 item" "$T/log"'
    pkill -f "neatly tidy $T" 2>/dev/null
    "$E" --make shot-weather "$T/stage" >/dev/null 2>&1; mv "$T/stage/Screenshot 2026-10-11 at 09.20.03.png" "$T/shots/"; sleep 6
    check "“New screenshots” off: screenshots are left alone" '[ -f "$T/shots/Screenshot 2026-10-11 at 09.20.03.png" ]'
    check "window drawn (light and dark)" '[ -s "$T/home.png" ] && [ -s "$T/home-dark.png" ]'
    n=$(grep -c "home: shown" "$T/log")
    osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("dev.neatly.show'"$NEATLY_NOTIFY"'", $(), $(), true)' >/dev/null
    sleep 2
    check "opening the app while it runs shows the window (no second copy)" '[ "$(grep -c "home: shown" "$T/log")" -gt "$n" ]'
    stop; fi

# ─── Run by name, the way Homebrew installs it (v0.2.0 crashed here: it looked for ./neatly) ───
if want by-name; then setup by-name
    mkdir -p "$T/Cellar/neatly/9.9/bin" "$T/bin" "$T/elsewhere" "$T/apps"
    cp "$B" "$T/Cellar/neatly/9.9/bin/neatly"; ln -s "$T/Cellar/neatly/9.9/bin/neatly" "$T/bin/neatly"
    out=$(cd "$T/elsewhere" && PATH="$T/bin:$PATH" NEATLY_APP_DIR="$T/apps" neatly app-bundle 2>&1)
    check "\`neatly\` from PATH, in another folder: builds the app (no crash)" '[ -x "$T/apps/neatly.app/Contents/MacOS/neatly" ]'
    (cd "$T/elsewhere" && PATH="$T/bin:$PATH" NEATLY_UI_TEST="dialog:save" neatly --watch "$T/dl" --ask --timeout 3 > "$T/log" 2>&1) & PID=$!; sleep 3
    arrive "$(make cs-syllabus)"
    waitfor 'grep -q "saved as" "$T/log"' 90
    check "…and its download popup works too" '[ -f "$T/home/courses-fall26/cs334/cs334-syllabus.pdf" ]'
    stop; pkill -f "$T/bin/neatly" 2>/dev/null
fi

# ─── Auto-update, against a fake release (never the real app or GitHub) ───
if want update; then setup update; mkdir -p "$T/apps" "$T/rel"
    cp "$B" "$T/rel/neatly"; codesign --force --sign - "$T/rel/neatly" 2>/dev/null
    tar -czf "$T/rel/neatly-macos-arm64.tar.gz" -C "$T/rel" neatly
    shasum -a 256 "$T/rel/neatly-macos-arm64.tar.gz" > "$T/rel/neatly-macos-arm64.tar.gz.sha256"
    v=$("$B" --version | awk '{print $2}')
    # Signed with a key made for this test (the real one never leaves the maintainer's Mac); a second key plays an impostor.
    pub=$(swift "$ROOT/scripts/sign-update.swift" new-key "$T/test.key"); swift "$ROOT/scripts/sign-update.swift" new-key "$T/other.key" >/dev/null
    swift "$ROOT/scripts/sign-update.swift" sign "$T/test.key" "$v" "$T/rel/neatly-macos-arm64.tar.gz" > "$T/rel/good.sig"
    swift "$ROOT/scripts/sign-update.swift" sign "$T/other.key" "$v" "$T/rel/neatly-macos-arm64.tar.gz" > "$T/rel/impostor.sig"
    feed() {   # feed <checksum file> [signature file]: the fake "latest release"
        python3 -c 'import json,sys
a=[{"name":"neatly-macos-arm64.tar.gz","browser_download_url":"file://"+sys.argv[2]},{"name":"neatly-macos-arm64.tar.gz.sha256","browser_download_url":"file://"+sys.argv[3]}]
if len(sys.argv)>4: a.append({"name":"neatly-macos-arm64.tar.gz.sig","browser_download_url":"file://"+sys.argv[4]})
print(json.dumps({"tag_name":"v"+sys.argv[1],"assets":a}))' "$v" "$T/rel/neatly-macos-arm64.tar.gz" "$@" > "$T/rel/latest.json"; }
    NEATLY_APP_DIR=$T/apps "$B" app-bundle >/dev/null; ino=$(stat -f %i "$T/apps/neatly.app")
    export NEATLY_APP_DIR=$T/apps NEATLY_UPDATE_URL=file://$T/rel/latest.json NEATLY_UPDATE_PUBKEY=$pub
    echo "0000000000000000000000000000000000000000000000000000000000000000  x" > "$T/rel/bad.sha256"; feed "$T/rel/bad.sha256" "$T/rel/good.sig"
    out=$(NEATLY_VERSION_OVERRIDE=0.0.1 "$B" update 2>&1)
    check "wrong fingerprint: update refused, app untouched" 'echo "$out" | grep -q "checksum" && [ "$(stat -f %i "$T/apps/neatly.app")" = "$ino" ]'
    feed "$T/rel/neatly-macos-arm64.tar.gz.sha256"
    out=$(NEATLY_VERSION_OVERRIDE=0.0.1 "$B" update 2>&1)
    check "no signature: update refused, app untouched" 'echo "$out" | grep -q "signature" && [ "$(stat -f %i "$T/apps/neatly.app")" = "$ino" ]'
    feed "$T/rel/neatly-macos-arm64.tar.gz.sha256" "$T/rel/impostor.sig"
    out=$(NEATLY_VERSION_OVERRIDE=0.0.1 "$B" update 2>&1)
    check "signed by someone else (whoever could publish a release): refused" 'echo "$out" | grep -q "signature" && [ "$(stat -f %i "$T/apps/neatly.app")" = "$ino" ]'
    feed "$T/rel/neatly-macos-arm64.tar.gz.sha256" "$T/rel/good.sig"
    out=$(NEATLY_VERSION_OVERRIDE=9.9.9 "$B" update 2>&1)
    check "already newest: nothing happens" 'echo "$out" | grep -q "up to date"'
    out=$(NEATLY_UPDATE_URL=http://127.0.0.1:9/none NEATLY_VERSION_OVERRIDE=0.0.1 "$B" update 2>&1)
    check "offline: no error, nothing happens" 'echo "$out" | grep -q "up to date"'
    out=$(NEATLY_VERSION_OVERRIDE=0.0.1 "$B" update 2>&1)
    check "newer version: downloaded, checked and installed" 'echo "$out" | grep -q "updated to neatly $v"'
    check "…in place (Launchpad keeps it), signed, runs" '[ "$(stat -f %i "$T/apps/neatly.app")" = "$ino" ] && codesign --verify --deep "$T/apps/neatly.app" 2>/dev/null && "$T/apps/neatly.app/Contents/MacOS/neatly" --version | grep -q "$v"'
    # The background service does it by itself: on from the start, unless you turned it off.
    NEATLY_DATA_DIR=$T/data "$B" style --length short >/dev/null
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d['autoUpdate']=False;json.dump(d,open(p,'w'))"
    NEATLY_VERSION_OVERRIDE=0.0.1 NEATLY_UPDATE_SOON=1 "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 6
    check "turned off: never updates" '! grep -q "updated to" "$T/log"'
    stop
    python3 -c "import json;p='$T/data/style.json';d=json.load(open(p));d.pop('autoUpdate',None);json.dump(d,open(p,'w'))"
    NEATLY_VERSION_OVERRIDE=0.0.1 NEATLY_UPDATE_SOON=1 "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!
    waitfor 'grep -q "updated to" "$T/log"' 40
    check "fresh install: the service updates by itself (on by default)" 'grep -q "updated to neatly $v" "$T/log"'
    stop
    check "the version before is kept, to go back to" '[ -x "$T/data/previous/neatly" ] && [ "$(cat "$T/data/previous/version")" = "0.0.1" ]'
    # The new version keeps crashing (3 starts without running 2 minutes): the 4th start goes back.
    printf '{"to":"7.7.7","from":"0.0.1","starts":3}' > "$T/data/update-pending.json"
    NEATLY_VERSION_OVERRIDE=7.7.7 "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!; sleep 5; stop
    check "a version that keeps stopping is rolled back by itself" 'grep -q "keeps stopping" "$T/log" && [ "$(plutil -extract CFBundleShortVersionString raw "$T/apps/neatly.app/Contents/Info.plist")" = "0.0.1" ]'
    check "…and not installed again" '[ "$(cat "$T/data/update-skip")" = "7.7.7" ]'
    printf '{"to":"7.7.8","from":"0.0.1","starts":0}' > "$T/data/update-pending.json"
    NEATLY_VERSION_OVERRIDE=7.7.8 NEATLY_UPDATE_SOON=1 "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!
    waitfor 'grep -q "running fine" "$T/log"' 20; stop
    check "a version that runs fine is kept" 'grep -q "running fine" "$T/log" && [ ! -e "$T/data/update-pending.json" ]'
    unset NEATLY_APP_DIR NEATLY_UPDATE_URL NEATLY_UPDATE_PUBKEY
fi

# ─── The one-line installer (only its refusals: a real install would change your login items) ───
if want installer; then setup installer; mkdir -p "$T/rel"
    cp "$B" "$T/rel/neatly"; tar -czf "$T/rel/neatly-macos-arm64.tar.gz" -C "$T/rel" neatly
    echo "0000000000000000000000000000000000000000000000000000000000000000  x" > "$T/rel/neatly-macos-arm64.tar.gz.sha256"
    out=$(HOME=$T/home NEATLY_URL=file://$T/rel/neatly-macos-arm64.tar.gz sh "$ROOT/scripts/install.sh" 2>&1)
    check "installer: a download that doesn't match its fingerprint is refused, nothing installed" 'echo "$out" | grep -q "damaged" && [ ! -e "$T/home/Library/LaunchAgents" ]'
    out=$(head -c 900 "$ROOT/scripts/install.sh" | HOME=$T/home sh 2>&1)
    check "installer: a script cut off halfway runs nothing" '! echo "$out" | grep -q "Downloading"'
fi

# ─── neatly.app (built into a temp folder; never touches the installed app or login item) ───
# Opened from Spotlight while neatly is still starting (it wasn't running): the window comes up the first time.
# ─── Closed for a while ─────────────────────────────────────────────────────
# Downloads that arrived while neatly was closed are offered at the next start, in one popup. No answer = no change.
alive() { echo "99999999 $(python3 -c 'import time;print(time.time())')" > "$T/data/alive"; }   # a copy that's gone
if want missed-batch; then setup missed-batch
    echo "old notes" > "$T/dl/0412_old.txt"; sleep 1.2; alive; sleep 1.2
    three
    start "batch:rename"
    waitfor 'grep -q "saved as" "$T/log"' 120; sleep 2
    check "one popup for the downloads that came while neatly was closed" 'grep -q "^3 downloads arrived while neatly was closed" "$T/log"'
    check "Rename Only names them" '[ -f "$T/dl/cs334-syllabus.pdf" ] && ! ls "$T/dl" | grep -q "^[0-9_]*\.pdf$"'
    check "a file from before the last run isn't offered" '[ -f "$T/dl/0412_old.txt" ]'
    check "the heartbeat now names this copy" '[ "$(cut -d" " -f1 "$T/data/alive")" = "$PID" ]'
    stop; fi

if want missed-wait; then setup missed-wait
    alive; sleep 1.2; three; names=$(ls "$T/dl")
    start "batch:wait" 2
    waitfor 'grep -q "no answer, left as is" "$T/log"' 120; sleep 2
    check "no answer: nothing renamed or moved (you may have used them already)" 'grep -q "^3 downloads arrived while" "$T/log" && [ "$(ls "$T/dl")" = "$names" ] && ! grep -q "saved as" "$T/log"'
    check "not marked as names you chose" '! xattr "$T/dl/8812_4471.pdf" | grep -q dev.neatly.keep'
    stop; fi

if want missed-one; then setup missed-one
    alive; sleep 1.2; arrive "$(make turkcell-invoice)"; one=$(ls "$T/dl")
    start "" 2
    waitfor 'grep -q "no answer, left as is" "$T/log"' 120
    check "one missed download: the usual popup" 'grep -q "arrived while neatly was closed" "$T/log" && ! grep -q "one popup for all" "$T/log"'
    check "…and no answer leaves it as it is" '[ "$(ls "$T/dl")" = "$one" ]'
    arrive "$(make cs-syllabus)"
    waitfor '[ -f "$T/dl/cs334-syllabus.pdf" ]' 90
    check "a new download after it: no answer saves the name, as always" '[ -f "$T/dl/cs334-syllabus.pdf" ]'
    stop; fi

if want missed-first; then setup missed-first
    three; names=$(ls "$T/dl")
    start "batch:rename"; sleep 8
    check "first start ever: files already there aren't offered" '! grep -q "arrived while neatly was closed" "$T/log" && [ "$(ls "$T/dl")" = "$names" ]'
    stop; fi

# ─── Open at login (App Store version): launchd starts neatly again after an update or a crash, not after Quit ──
agent_job() {   # $1: UI test steps
    cat > "$T/agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$AGENT</string>
  <key>ProgramArguments</key><array><string>$B</string><string>--watch</string><string>$T/dl</string><string>--ask</string><string>--menubar</string><string>--timeout</string><string>2</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>NEATLY_HEADLESS</key><string>1</string><key>NEATLY_NOTIFY</key><string>$NEATLY_NOTIFY</string>
    <key>NEATLY_DATA_DIR</key><string>$T/data</string><key>NEATLY_HOME</key><string>$T/home</string>
    <key>NEATLY_SCREENSHOT_DIR</key><string>$T/shots</string><key>NEATLY_AGENT_LABEL</key><string>$AGENT</string>
    <key>NEATLY_UI_TEST</key><string>$1</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>2</integer>
  <key>StandardOutPath</key><string>$T/log</string><key>StandardErrorPath</key><string>$T/log</string>
</dict></plist>
EOF
    launchctl bootstrap "gui/$(id -u)" "$T/agent.plist"
}
jobpid() { launchctl print "gui/$(id -u)/$AGENT" 2>/dev/null | awk '$1 == "pid" {print $3}'; }
jobinfo() { launchctl print "gui/$(id -u)/$AGENT" 2>/dev/null | awk -F' = ' -v k="$1" '$1 ~ "^[[:space:]]*"k"$" {print $2; exit}'; }
agent_off() { launchctl bootout "gui/$(id -u)/$AGENT" 2>/dev/null; sleep 1; }

if want agent-relaunch; then setup agent-relaunch; agent_job ""
    waitfor '[ -n "$(jobpid)" ] && grep -q "^watching" "$T/log"' 60
    p1=$(jobpid); kill -9 "$p1"   # what an App Store or TestFlight update does
    waitfor '[ -n "$(jobpid)" ] && [ "$(jobpid)" != "$p1" ]' 30
    check "killed (an update, a crash): launchd starts neatly again" '[ -n "$(jobpid)" ] && [ "$(jobpid)" != "$p1" ]'
    waitfor '[ "$(grep -c "^watching" "$T/log")" = 2 ]' 60
    p2=$(jobpid); kill -TERM "$p2"
    waitfor '[ -n "$(jobpid)" ] && [ "$(jobpid)" != "$p2" ]' 30
    check "stopped from outside (SIGTERM): started again" '[ -n "$(jobpid)" ] && [ "$(jobpid)" != "$p2" ]'
    check "started by launchd: no window opens by itself" '! grep -q "home: shown" "$T/log"'
    agent_off; fi

if want agent-quit; then setup agent-quit; agent_job "menu:Quit neatly"
    waitfor '[ "$(jobinfo runs)" = 1 ] && [ -z "$(jobpid)" ]' 60; sleep 6
    check "Quit from the menu: launchd leaves it closed" '[ -z "$(jobpid)" ] && [ "$(jobinfo runs)" = 1 ]'
    check "…because it exited normally" '[ "$(jobinfo "last exit code")" = 0 ]'
    agent_off; fi

# After a restart another program can have the old copy's number: launchd's copy must not wait for it.
if want agent-stale; then setup agent-stale
    sleep 300 & S=$!; echo "$S $(python3 -c 'import time;print(time.time())')" > "$T/data/alive"
    agent_job ""
    waitfor 'grep -q "^watching" "$T/log"' 30
    check "a heartbeat whose number now belongs to another program: starts right away" 'grep -q "^watching" "$T/log" && ! grep -q "taking over" "$T/log"'
    kill $S; agent_off; fi

if want agent-takeover; then setup agent-takeover
    "$B" --watch "$T/dl" --ask --menubar > "$T/log0" 2>&1 & P0=$!   # opened by hand
    waitfor 'grep -q "^watching" "$T/log0"' 60
    agent_job ""   # "Open at login" turned on: launchd starts its own copy
    waitfor '! kill -0 $P0 2>/dev/null' 60
    wait $P0; st=$?
    check "launchd's copy takes over from the one opened by hand" 'grep -q "took over from pid $P0" "$T/log" && [ -n "$(jobpid)" ]'
    check "…which quits normally" '[ "$st" = 0 ] && grep -q "another copy is taking over" "$T/log0"'
    ag=$(jobpid)
    "$B" --take-over --watch "$T/dl" --ask --menubar > "$T/log2" 2>&1 & PID=$!   # "Open at login" turned off
    waitfor '[ -z "$(jobpid)" ]' 60; sleep 5
    check "turning it off: a new copy takes over, and launchd doesn't restart its own" '[ -z "$(jobpid)" ] && grep -q "took over from pid $ag" "$T/log2" && kill -0 $PID'
    check "…which exited normally" '[ "$(jobinfo "last exit code")" = 0 ]'
    agent_off; stop; fi

if want open-early; then setup open-early
    "$B" show-window > /dev/null 2>&1 & OP=$!
    sleep 3
    "$B" --watch "$T/dl" --menubar > "$T/log" 2>&1 & PID=$!
    waitfor '! kill -0 $OP 2>/dev/null' 20
    check "opened while it was still starting: the window shows the first time" 'grep -q "home: shown" "$T/log"'
    check "…and the opener stops asking once the window is up" '! kill -0 $OP 2>/dev/null && [ "$(grep -c "home: shown" "$T/log")" -le 2 ]'
    kill $OP 2>/dev/null; stop; fi

if want app; then setup app; mkdir -p "$T/apps"
    NEATLY_APP_DIR=$T/apps "$B" app-bundle > /dev/null
    A=$T/apps/neatly.app
    check "app bundle built" '[ -x "$A/Contents/MacOS/neatly" ]'
    check "menu-bar app (no Dock icon), right id" '[ "$(plutil -extract LSUIElement raw "$A/Contents/Info.plist")" = "true" ] && [ "$(plutil -extract CFBundleIdentifier raw "$A/Contents/Info.plist")" = "dev.neatly.app" ]'
    check "has an icon" '[ -s "$A/Contents/Resources/AppIcon.icns" ]'
    check "signature valid" 'codesign --verify --deep "$A" 2>/dev/null'
    check "app binary runs" '"$A/Contents/MacOS/neatly" --version | grep -q "^neatly "'
    before=$(stat -f %i "$A"); NEATLY_APP_DIR=$T/apps "$B" app-bundle > /dev/null
    check "updating keeps the same app (Launchpad/Dock don't lose it)" '[ "$(stat -f %i "$A")" = "$before" ] && codesign --verify --deep "$A" 2>/dev/null && "$A/Contents/MacOS/neatly" --version | grep -q "^neatly "'
fi

echo
echo "$pass passed, $fail failed   (work folder: $W)"
for f in ${failed[@]+"${failed[@]}"}; do echo "  ✗ $f"; done
[ "$fail" = 0 ]
