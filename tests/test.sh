#!/bin/bash
# Tests for todo-today. Run with: /bin/bash tests/test.sh
# Everything happens in a temporary folder, so real tasks are never touched.

set -u

SCRIPT=$(cd "$(dirname "$0")/.." && pwd)/todo-today.sh
TMP=$(mktemp -d "${TMPDIR:-/tmp}/todo-today-test.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

PASSED=0
FAILED=0
OUT=''
CODE=0
TAB=$'\t'
export TODAY=2026-03-10

# run ARGS...: runs the script, stores output in OUT and exit code in CODE.
run() {
    OUT=$(/bin/bash "$SCRIPT" "$@" 2>&1 </dev/null)
    CODE=$?
}

# on DEVICE ARGS...: like run, but with that device's own database.
on() {
    local TODO_TODAY_DB=$TMP/$1.db
    export TODO_TODAY_DB
    shift
    run "$@"
}

new_db() {
    export TODO_TODAY_DB="$TMP/$1/tasks.db"
}

pass() { PASSED=$((PASSED + 1)); }

fail() {
    FAILED=$((FAILED + 1))
    printf 'FAIL: %s\n  exit code: %s\n  output: %s\n' "$1" "$CODE" "$OUT"
}

expect_code() {
    if [ "$CODE" -eq "$1" ]; then pass; else fail "$2 (expected code $1)"; fi
}

expect_text() {
    case $OUT in
        *"$1"*) pass ;;
        *) fail "$2 (expected text: $1)" ;;
    esac
}

expect_no_text() {
    case $OUT in
        *"$1"*) fail "$2 (unexpected text: $1)" ;;
        *) pass ;;
    esac
}

expect_equal() {
    if [ "$1" = "$2" ]; then pass; else fail "$3 ('$1' is not '$2')"; fi
}

# ---- add and list
new_db "folder with spaces"
run list;                          expect_code 0 "list works on a new database"
expect_text "No open tasks" "empty list says so"
run add "Buy milk" "Call dentist"; expect_code 0 "add two tasks"
run add "Pay rent" --priority high; expect_code 0 "add with priority"
run add --priority=low "Read";     expect_code 0 "add with --priority="
run list
expect_text "Buy milk" "list shows the first task"
expect_text "Call dentist" "list shows the second task"
expect_equal "$(printf '%s\n' "$OUT" | head -1 | awk '{print $1}')" 3 \
    "high priority comes first"
run list --priority high
expect_text "Pay rent" "filter keeps high"
expect_no_text "Buy milk" "filter hides med"

# ---- validation
run add;                           expect_code 2 "add without text"
run add "";                        expect_code 2 "add empty text"
run add "  $TAB ";                 expect_code 2 "add only whitespace"
run add $'one\ntwo';               expect_code 2 "add with a newline"
run add $'red \e[31m';             expect_code 2 "add with an escape character"
run add "good" "";                 expect_code 2 "one bad description"
run list;                          expect_no_text "good" "add is all or nothing"
run add x --priority urgent;       expect_code 2 "invalid priority"
run add x --priority;              expect_code 2 "missing priority"
run add --unknown x;               expect_code 2 "unknown option"
run list --priority urgent;        expect_code 2 "invalid list filter"
for id in abc 0 -1 "1 OR 1=1" "" 99999999999999999999; do
    run "done" "$id";              expect_code 2 "done rejects ID '$id'"
    run rm "$id";                  expect_code 2 "rm rejects ID '$id'"
done
run "done" 999;                    expect_code 1 "done with a missing ID"
run history 2026-13-01;            expect_code 2 "invalid history date"
run nonsense;                      expect_code 2 "unknown command"
run ui;                            expect_code 1 "ui needs a terminal"
run help;                          expect_code 0 "help"
TODAY=tomorrow run list;           expect_code 1 "invalid TODAY"

# ---- text that could break SQL or the output
new_db special
for text in "it's" 'say "hi"' "a; DROP TABLE tasks;" "a -- b" \
            "'); DELETE FROM tasks; --" 'back\slash' '$HOME `id` $(id) & %s' \
            "left${TAB}right" "Zürich ✓"; do
    run add "$text";               expect_code 0 "add: $text"
    run list;                      expect_text "$text" "list shows: $text"
done
run add -- "--dashes";             expect_code 0 "add after --"
run list;                          expect_text "--dashes" "text with dashes"
expect_equal "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" 10 \
    "all ten tasks survived"
run search "IT'S";                 expect_text "it's" "search ignores case"
run search "%";                    expect_no_text "it's" "search has no wildcards"
run search "missing";              expect_text "No matching" "search finds nothing"

# ---- done, rm, days and history
new_db days
run add "Finished" "Left open" "Mistake"
run "done" 1;                      expect_code 0 "done"
run "done" 1;                      expect_code 1 "done twice"
expect_text "already done" "done twice explains itself"
run rm 3;                          expect_code 0 "rm"
run rm 3;                          expect_code 1 "rm twice"
run list
expect_no_text "Finished" "done task leaves the list"
expect_no_text "Mistake" "removed task leaves the list"
run history;                       expect_text "No tasks" "today is not in history"
run history 2026-03-10;            expect_text "[x]" "history of one day"

export TODAY=2026-03-11
run list;                          expect_text "No open tasks" "new day is empty"
run history
expect_text "Finished" "history shows the done task"
expect_text "Left open" "history shows the open task"
expect_no_text "Mistake" "history hides the removed task"
run history 2026-03-09;            expect_text "No tasks" "history of another day"
run "done" 2;                      expect_code 1 "done refuses a past task"
expect_text "belongs to 2026-03-10" "the refusal names the day"
run rm 2;                          expect_code 1 "rm refuses a past task"
run history;                       expect_text "Left open" "past task is unchanged"
export TODAY=2026-03-10

# ---- database errors must not look like an empty list
export TODO_TODAY_DB="$TMP/broken.db"
echo "this is not a database, just a longer line of text" > "$TODO_TODAY_DB"
run list
expect_code 1 "broken database"
expect_no_text "No open tasks" "broken database is not an empty list"
new_db newer
run list
sqlite3 "$TODO_TODAY_DB" "PRAGMA user_version = 99;"
run list;                          expect_code 1 "newer database format"

# ---- sync between devices a, b and c through a shared folder
SHARED="$TMP/shared folder"
on a sync;                         expect_code 2 "sync without a destination"
on a sync -x;                      expect_code 2 "destination with a dash"
on a add "From A"
on b add "From B"
on a sync "$SHARED";               expect_code 0 "first sync creates the folder"
on b sync "$SHARED/";              expect_text "1 change" "b receives a task"
on a sync;                         expect_text "1 change" "a reuses the destination"
on a sync;                         expect_text "0 change" "nothing new"
on a list;                         expect_text "From B" "a has b's task"
on b list;                         expect_text "From A" "b has a's task"

# id_of DEVICE TEXT: the local ID, which can differ between devices.
id_of() {
    sqlite3 "$TMP/$1.db" "SELECT id FROM tasks WHERE description = '$2';"
}

# state DEVICE: everything that must be equal after a sync.
state() {
    sqlite3 "$TMP/$1.db" "SELECT uid, day, status, priority, description,
                          version, device FROM tasks ORDER BY uid;"
}

# An edit straight after a sync has the same file size and often the same
# second, which rsync would skip without -I.
on a "done" "$(id_of a 'From A')"
on a sync
on b sync;                         expect_text "1 change" "quick edit is sent"
on b list;                         expect_no_text "From A" "done reaches b"

# A removed task must not come back from the other device.
on b rm "$(id_of b 'From B')"
on a sync
on b sync
on a sync
on a list;                         expect_no_text "From B" "removal reaches a"
on b sync
on b list;                         expect_no_text "From B" "task does not return"

# Both devices edit the same task while offline, with equal versions.
on a add "Tie"
on a sync
on b sync
on a "done" "$(id_of a Tie)"
on b rm "$(id_of b Tie)"
on a sync; on b sync; on a sync
expect_equal "$(state a)" "$(state b)" "equal versions end in the same state"

# One device makes more edits than the other, so its version wins.
on a add "More edits"
on a sync
on b sync
on a "done" "$(id_of a 'More edits')"
on b "done" "$(id_of b 'More edits')"
on b rm "$(id_of b 'More edits')"
on a sync; on b sync; on a sync
on a search "More edits";          expect_text "No matching" "higher version wins"
expect_equal "$(state a)" "$(state b)" "a and b are equal"

# A third device joins later and gets everything.
on c sync "$SHARED"
expect_equal "$(state a)" "$(state c)" "c catches up"

# A bad snapshot gives an error and leaves the tasks alone.
BEFORE=$(state a)
echo "this is not a database, just a longer line of text" > "$SHARED/bad.db"
on a sync;                         expect_code 1 "broken snapshot"
expect_equal "$(state a)" "$BEFORE" "tasks unchanged after a broken snapshot"
rm "$SHARED/bad.db"

sqlite3 "$SHARED/bad.db" "
    CREATE TABLE tasks (uid, day, status, priority, description, version, device);
    INSERT INTO tasks VALUES ('u1', '2026-03-10', 'open', 'med', 'fine', 1, 'z');
    INSERT INTO tasks VALUES ('u2', '2026-03-10', 'open', 'wrong', 'bad', 1, 'z');
    PRAGMA user_version = 1;"
on a sync;                         expect_code 1 "snapshot with an invalid row"
expect_equal "$(state a)" "$BEFORE" "a failed merge is rolled back"
rm "$SHARED/bad.db"

# ---- result
printf '%d passed, %d failed\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
