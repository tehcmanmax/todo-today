#!/bin/bash
# todo-today: a daily task manager in Bash with SQLite.
# Must keep working with Bash 3.2, the version that ships with macOS.

set -u

PROG=${0##*/}
DB=${TODO_TODAY_DB:-$HOME/Library/Application Support/todo-today/tasks.db}
SCHEMA_VERSION=1
TAB=$'\t'

# Columns that are exchanged between devices. The local id is not one of them.
SYNC_COLS="uid, day, status, priority, description, version, device"
BY_PRIORITY="CASE priority WHEN 'high' THEN 1 WHEN 'med' THEN 2 ELSE 3 END"

# Every edit raises the row's version and records which device made it.
STAMP="version = version + 1,
       device = (SELECT value FROM meta WHERE key = 'device')"

# ---------------------------------------------------------------- helpers

die() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    exit 1
}

usage_error() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    printf 'Run "%s help" for usage.\n' "$PROG" >&2
    exit 2
}

usage() {
    cat <<EOF
todo-today: a task list that starts empty every day

Usage:
  $PROG                         open the interactive view
  $PROG add TEXT... [--priority high|med|low]
  $PROG list [--priority high|med|low]
  $PROG done ID
  $PROG rm ID
  $PROG history [YYYY-MM-DD]
  $PROG search TEXT
  $PROG sync [DEST]             DEST is a folder or an rsync host:path
  $PROG ui                      open the interactive view
  $PROG help

Use -- before a description that starts with a dash.

Environment:
  TODO_TODAY_DB   path of the database file
  TODAY           use this date (YYYY-MM-DD) instead of the real one
  NO_COLOR        turn off colors
EOF
}

is_date() {
    local re='^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$'
    [[ $1 =~ $re ]]
}

check_priority() {
    case $1 in
        high|med|low) ;;
        *) usage_error "invalid priority '$1' (use high, med or low)" ;;
    esac
}

check_id() {
    local re='^[1-9][0-9]{0,17}$'
    [[ $1 =~ $re ]] || usage_error "invalid ID '$1' (use a positive number)"
}

set_day() {
    DAY=${TODAY:-$(date +%F)}
    is_date "$DAY" || die "invalid date '$DAY' in TODAY (use YYYY-MM-DD)"
}

set_colors() {
    RED='' YELLOW='' GREEN='' DIM='' RESET=''
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
        RED=$(tput setaf 1 2>/dev/null)
        YELLOW=$(tput setaf 3 2>/dev/null)
        GREEN=$(tput setaf 2 2>/dev/null)
        DIM=$(tput dim 2>/dev/null)
        RESET=$(tput sgr0 2>/dev/null)
    fi
}

# Sets COLOR instead of printing it, which avoids a subshell for every row.
set_priority_color() {
    case $1 in
        high) COLOR=$RED ;;
        med)  COLOR=$YELLOW ;;
        *)    COLOR=$GREEN ;;
    esac
}

# --------------------------------------------------------------- database

run_sql() {
    sqlite3 -init /dev/null -batch -bail -cmd '.timeout 2000' \
        -separator "$TAB" "$DB" "$1"
}

# Turns any text into an SQL string literal.
sql_quote() {
    local q="'"
    printf "'%s'" "${1//$q/$q$q}"
}

init_db() {
    local found
    command -v sqlite3 >/dev/null || die "sqlite3 is not installed"
    mkdir -p "$(dirname "$DB")" || die "cannot create the folder for $DB"
    found=$(run_sql "PRAGMA user_version;") || die "cannot open database $DB"
    [ "$found" = "$SCHEMA_VERSION" ] && return
    [ "$found" = 0 ] || die "$DB was created by a newer version of todo-today"

    run_sql "
        BEGIN IMMEDIATE;
        CREATE TABLE IF NOT EXISTS tasks (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            uid         TEXT    NOT NULL UNIQUE
                                DEFAULT (lower(hex(randomblob(16)))),
            day         TEXT    NOT NULL,
            status      TEXT    NOT NULL DEFAULT 'open'
                                CHECK (status IN ('open', 'done', 'deleted')),
            priority    TEXT    NOT NULL DEFAULT 'med'
                                CHECK (priority IN ('high', 'med', 'low')),
            description TEXT    NOT NULL
                                CHECK (instr(description, char(10)) = 0),
            version     INTEGER NOT NULL DEFAULT 1,
            device      TEXT    NOT NULL
        );
        CREATE TABLE IF NOT EXISTS meta (
            key   TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        INSERT OR IGNORE INTO meta
            VALUES ('device', lower(hex(randomblob(8))));
        PRAGMA user_version = $SCHEMA_VERSION;
        COMMIT;" || die "cannot set up database $DB"
}

# select_tasks CONDITION ORDER: prints matching tasks, one per line.
select_tasks() {
    run_sql "SELECT id, day, status, priority, description FROM tasks
             WHERE status <> 'deleted' AND ($1) ORDER BY $2;"
}

# Explains why done or rm did not change a row.
explain_refusal() {
    local row day status
    row=$(run_sql "SELECT day, status FROM tasks
                   WHERE id = $1 AND status <> 'deleted';") ||
        die "cannot read the database"
    [ -n "$row" ] || die "there is no task with ID $1"
    IFS=$TAB read -r day status <<< "$row"
    [ "$day" = "$DAY" ] ||
        die "task $1 belongs to $day, only today's tasks can be changed"
    die "task $1 is already $status"
}

# --------------------------------------------------------------- commands

cmd_add() {
    local priority=med options=1 text device values='' sep=''
    local texts
    texts=()
    while [ $# -gt 0 ]; do
        if [ $options -eq 1 ]; then
            case $1 in
                --) options=0; shift; continue ;;
                --priority)
                    [ $# -ge 2 ] || usage_error "--priority needs a value"
                    priority=$2; shift 2; continue ;;
                --priority=*) priority=${1#*=}; shift; continue ;;
                -*) usage_error "unknown option '$1'" ;;
            esac
        fi
        texts[${#texts[@]}]=$1
        shift
    done
    check_priority "$priority"
    [ ${#texts[@]} -gt 0 ] || usage_error "add needs at least one description"

    device="(SELECT value FROM meta WHERE key = 'device')"
    for text in "${texts[@]}"; do
        # Trim spaces and tabs at both ends.
        text=${text#"${text%%[! $TAB]*}"}
        text=${text%"${text##*[! $TAB]}"}
        [ -n "$text" ] || usage_error "a description cannot be empty"
        case ${text//$TAB/} in
            *[[:cntrl:]]*)
                usage_error "a description must be one line without control characters" ;;
        esac
        values="$values$sep('$DAY', '$priority', $(sql_quote "$text"), $device)"
        sep=', '
    done
    run_sql "INSERT INTO tasks (day, priority, description, device)
             VALUES $values;" || die "cannot add the task"
    printf 'Added %d task(s) for %s.\n' "${#texts[@]}" "$DAY"
}

cmd_list() {
    local where="day = '$DAY' AND status = 'open'"
    local rows id day status priority text
    while [ $# -gt 0 ]; do
        case $1 in
            --priority)
                [ $# -ge 2 ] || usage_error "--priority needs a value"
                priority=$2; shift 2 ;;
            --priority=*) priority=${1#*=}; shift ;;
            *) usage_error "unexpected argument '$1'" ;;
        esac
        check_priority "$priority"
        where="day = '$DAY' AND status = 'open' AND priority = '$priority'"
    done
    rows=$(select_tasks "$where" "$BY_PRIORITY, id") ||
        die "cannot read the database"
    if [ -z "$rows" ]; then
        echo "No open tasks for $DAY."
        return
    fi
    while IFS=$TAB read -r id day status priority text; do
        set_priority_color "$priority"
        printf '%4s  %s%-4s%s  %s\n' \
            "$id" "$COLOR" "$priority" "$RESET" "$text"
    done <<< "$rows"
}

cmd_done() {
    local changed
    [ $# -eq 1 ] || usage_error "done needs exactly one ID"
    check_id "$1"
    changed=$(run_sql "UPDATE tasks SET status = 'done', $STAMP
                       WHERE id = $1 AND day = '$DAY' AND status = 'open';
                       SELECT changes();") || die "cannot update task $1"
    [ "$changed" = 1 ] || explain_refusal "$1"
    echo "Task $1 is done."
}

# The row stays as an empty marker. If it were really deleted, the next sync
# would copy the task back from another device.
cmd_rm() {
    local changed
    [ $# -eq 1 ] || usage_error "rm needs exactly one ID"
    check_id "$1"
    changed=$(run_sql "UPDATE tasks
                       SET status = 'deleted', description = '', $STAMP
                       WHERE id = $1 AND day = '$DAY' AND status <> 'deleted';
                       SELECT changes();") || die "cannot remove task $1"
    [ "$changed" = 1 ] || explain_refusal "$1"
    echo "Task $1 removed."
}

# Prints rows of any day. Used by history and search.
print_dated() {
    local id day status priority text mark
    while IFS=$TAB read -r id day status priority text; do
        mark='[ ]'
        [ "$status" = 'done' ] && mark='[x]'
        set_priority_color "$priority"
        printf '%s  %s  %s%-4s%s  %s\n' \
            "$day" "$mark" "$COLOR" "$priority" "$RESET" "$text"
    done <<< "$1"
}

cmd_history() {
    local where="day < '$DAY'" rows
    [ $# -le 1 ] || usage_error "history takes at most one date"
    if [ $# -eq 1 ]; then
        is_date "$1" || usage_error "invalid date '$1' (use YYYY-MM-DD)"
        where="day = '$1'"
    fi
    rows=$(select_tasks "$where" "day DESC, id") ||
        die "cannot read the database"
    if [ -z "$rows" ]; then
        echo "No tasks in history."
        return
    fi
    print_dated "$rows"
}

search_condition() {
    printf 'instr(lower(description), lower(%s)) > 0' "$(sql_quote "$1")"
}

cmd_search() {
    local rows
    [ $# -eq 1 ] && [ -n "$1" ] || usage_error "search needs one search text"
    rows=$(select_tasks "$(search_condition "$1")" "day DESC, id") ||
        die "cannot read the database"
    if [ -z "$rows" ]; then
        echo "No matching tasks."
        return
    fi
    print_dated "$rows"
}

# ------------------------------------------------------------------- sync

# Merges one snapshot and prints how many rows changed. The higher version of
# a row wins. If two devices made the same number of edits, the higher device
# name wins, so every device picks the same row.
merge_snapshot() {
    run_sql "
        ATTACH $(sql_quote "$1") AS peer;
        BEGIN IMMEDIATE;
        INSERT INTO main.tasks ($SYNC_COLS)
            SELECT $SYNC_COLS FROM peer.tasks WHERE true ORDER BY rowid
            ON CONFLICT (uid) DO UPDATE SET
                day = excluded.day,
                status = excluded.status,
                priority = excluded.priority,
                description = excluded.description,
                version = excluded.version,
                device = excluded.device
            WHERE excluded.version > tasks.version
               OR (excluded.version = tasks.version
                   AND excluded.device > tasks.device);
        SELECT changes();
        COMMIT;"
}

# The body is in ( ) so it runs in a subshell. Its EXIT trap then removes the
# temporary folder when the function ends, including when die is called.
cmd_sync() (
    [ $# -le 1 ] || usage_error "sync takes at most one destination"
    command -v rsync >/dev/null || die "rsync is not installed"
    dest=${1:-}
    if [ -z "$dest" ]; then
        dest=$(run_sql "SELECT value FROM meta WHERE key = 'sync_dest';") ||
            die "cannot read the database"
        [ -n "$dest" ] ||
            usage_error "no destination saved yet, run: $PROG sync DEST"
    fi
    case $dest in
        -*) usage_error "invalid destination '$dest'" ;;
        /*|*:*) ;;
        *) dest=$PWD/$dest ;;
    esac
    dest=${dest%/}

    device=$(run_sql "SELECT value FROM meta WHERE key = 'device';") ||
        die "cannot read the database"
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/todo-today.XXXXXX") ||
        die "cannot create a temporary folder"
    trap 'rm -rf "$tmp"' EXIT
    mkdir "$tmp/in" || die "cannot create a temporary folder"

    run_sql "ATTACH $(sql_quote "$tmp/$device.db") AS snap;
             BEGIN;
             CREATE TABLE snap.tasks AS SELECT $SYNC_COLS FROM main.tasks;
             PRAGMA snap.user_version = $SCHEMA_VERSION;
             COMMIT;" || die "cannot create a snapshot"

    # -I copies the file even if its size and time look unchanged. A database
    # often keeps its size, so rsync could otherwise skip a new snapshot.
    rsync -tI -- "$tmp/$device.db" "$dest/" || die "cannot send to $dest"
    rsync -rt --exclude="$device.db" --include='*.db' --exclude='*' \
        -- "$dest/" "$tmp/in/" || die "cannot receive from $dest"

    total=0
    for file in "$tmp/in/"*.db; do
        [ -e "$file" ] || continue
        name=${file##*/}
        found=$(sqlite3 -init /dev/null -batch "$file" "PRAGMA user_version;") ||
            die "cannot read snapshot $name"
        [ "$found" = "$SCHEMA_VERSION" ] ||
            die "snapshot $name has an unsupported format"
        changed=$(merge_snapshot "$file") || die "cannot merge snapshot $name"
        total=$((total + changed))
    done

    run_sql "INSERT OR REPLACE INTO meta
             VALUES ('sync_dest', $(sql_quote "$dest"));" ||
        die "cannot save the sync destination"
    echo "Received $total change(s) from $dest."
)

# --------------------------------------------------------- interactive view

ui_start() {
    UI_STTY=$(stty -g) || die "cannot read the terminal settings"
    trap ui_stop EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM HUP
    REVERSE=$(tput rev) BOLD=$(tput bold) PLAIN=$(tput sgr0)
    HOME_POS=$(tput cup 0 0) CLEAR_LINE=$(tput el) CLEAR_DOWN=$(tput ed)
    HIDE_CURSOR=$(tput civis) SHOW_CURSOR=$(tput cnorm)
    WRAP_OFF=$(tput rmam) WRAP_ON=$(tput smam)
    stty -echo
    tput smcup
    printf '%s%s' "$HIDE_CURSOR" "$WRAP_OFF"
}

ui_stop() {
    trap - EXIT
    printf '%s%s%s' "$PLAIN" "$WRAP_ON" "$SHOW_CURSOR"
    tput rmcup
    stty "$UI_STTY"
}

ui_load() {
    local where order rows id day status priority text
    set_day
    if [ "$VIEW" = today ]; then
        where="day = '$DAY'"
        order="status = 'done', $BY_PRIORITY, id"
    else
        where="day < '$DAY'"
        order="day DESC, id"
    fi
    [ "$FILTER" = all ] || where="$where AND priority = '$FILTER'"
    [ -z "$SEARCH" ] || where="$where AND $(search_condition "$SEARCH")"

    T_ID=() T_DAY=() T_STATUS=() T_PRIORITY=() T_TEXT=()
    COUNT=0 OPEN=0
    if ! rows=$(select_tasks "$where" "$order" 2>&1); then
        MESSAGE="Cannot read the database: $rows"
        return
    fi
    [ -n "$rows" ] || return
    while IFS=$TAB read -r id day status priority text; do
        T_ID[COUNT]=$id
        T_DAY[COUNT]=$day
        T_STATUS[COUNT]=$status
        T_PRIORITY[COUNT]=$priority
        T_TEXT[COUNT]=${text//$TAB/ }
        COUNT=$((COUNT + 1))
        [ "$status" = open ] && OPEN=$((OPEN + 1))
    done <<< "$rows"
}

# Builds the whole screen in one string and prints it once to avoid flicker.
ui_draw() {
    local rows cols body i line mark prefix frame title keys eol
    rows=$(tput lines) cols=$(tput cols)
    eol="$PLAIN$CLEAR_LINE"$'\n'
    body=$((rows - 5))
    [ $body -ge 1 ] || body=1

    # Keep the selection on an existing row and inside the visible part.
    [ $SELECTED -lt $COUNT ] || SELECTED=$((COUNT - 1))
    [ $SELECTED -ge 0 ] || SELECTED=0
    [ $SELECTED -ge $TOP ] || TOP=$SELECTED
    [ $SELECTED -lt $((TOP + body)) ] || TOP=$((SELECTED - body + 1))

    if [ "$VIEW" = today ]; then
        title=" todo-today | $DAY | $OPEN open, $((COUNT - OPEN)) done"
        keys="a add  d done  x remove  p priority  / search  s sync  Tab history  q quit"
    else
        title=" todo-today | history before $DAY | $COUNT task(s)"
        keys="p priority  / search  s sync  Tab today  q quit"
    fi
    title="$title | priority: $FILTER"
    [ -z "$SEARCH" ] || title="$title | search: $SEARCH"
    printf -v line '%-*s' "$cols" "$title"
    frame="$HOME_POS$REVERSE$BOLD${line:0:cols}$eol$eol"

    for ((i = TOP; i < TOP + body; i++)); do
        if [ $i -ge $COUNT ]; then
            if [ $COUNT -eq 0 ] && [ $i -eq 0 ]; then
                frame="$frame  ${DIM}Nothing here.$eol"
            else
                frame="$frame$eol"
            fi
            continue
        fi
        mark='[ ]'
        [ "${T_STATUS[i]}" = 'done' ] && mark='[x]'
        prefix=''
        [ "$VIEW" = history ] && prefix="${T_DAY[i]}  "
        printf -v line '  %s%s  %-4s  %s' \
            "$prefix" "$mark" "${T_PRIORITY[i]}" "${T_TEXT[i]}"
        line=${line:0:cols}
        set_priority_color "${T_PRIORITY[i]}"
        if [ $i -eq $SELECTED ]; then
            frame="$frame$REVERSE> ${line:2}$eol"
        elif [ "${T_STATUS[i]}" = 'done' ]; then
            frame="$frame$DIM$line$eol"
        else
            frame="$frame$COLOR$line$eol"
        fi
    done

    frame="$frame$eol$BOLD ${MESSAGE:0:cols-1}$eol$DIM ${keys:0:cols-1}"
    printf '%s%s%s%s' "$frame" "$PLAIN" "$CLEAR_LINE" "$CLEAR_DOWN"
}

# ui_ask PROMPT: reads a line at the bottom of the screen into REPLY.
ui_ask() {
    tput cup $(($(tput lines) - 1)) 0
    printf '%s%s%s' "$CLEAR_LINE" "$WRAP_ON" "$SHOW_CURSOR"
    stty "$UI_STTY"
    IFS= read -r -e -p "$1" REPLY || REPLY=''
    stty -echo
    printf '%s%s' "$HIDE_CURSOR" "$WRAP_OFF"
}

# ui_key PROMPT: shows PROMPT as the message and reads one key into KEY.
ui_key() {
    MESSAGE=$1
    ui_draw
    IFS= read -rsn1 KEY || KEY=''
    MESSAGE=''
}

# Runs a normal command and shows its last line of output as the message.
# It runs in a subshell, so an error in it cannot close the interface.
# The date is read again because midnight may have passed since ui_load.
ui_run() {
    MESSAGE=$({ set_day; "$@"; } 2>&1)
    MESSAGE=${MESSAGE##*$'\n'}
}

ui_add() {
    local text priority
    ui_ask "New task (empty to cancel): "
    text=$REPLY
    [ -n "$text" ] || return
    ui_key "Priority: h = high, l = low, any other key = med"
    case $KEY in
        h) priority=high ;;
        l) priority=low ;;
        *) priority=med ;;
    esac
    ui_run cmd_add --priority "$priority" -- "$text"
}

ui_remove() {
    ui_key "Remove \"${T_TEXT[SELECTED]}\"? Press y to confirm."
    if [ "$KEY" = y ]; then
        ui_run cmd_rm "${T_ID[SELECTED]}"
    fi
}

ui_sync() {
    local dest
    dest=$(run_sql "SELECT value FROM meta WHERE key = 'sync_dest';" 2>/dev/null)
    if [ -z "$dest" ]; then
        ui_ask "Sync with (folder or host:path): "
        dest=$REPLY
        [ -n "$dest" ] || return
    fi
    MESSAGE="Syncing..."
    ui_draw
    # A password prompt would break the screen, so ssh may not ask for one.
    RSYNC_RSH=${RSYNC_RSH:-ssh -o BatchMode=yes} ui_run cmd_sync "$dest"
}

cmd_ui() {
    local rest KEY
    [ $# -eq 0 ] || usage_error "ui takes no arguments"
    [ -t 0 ] && [ -t 1 ] || die "the interactive view needs a terminal"
    VIEW=today FILTER=all SEARCH='' MESSAGE='' SELECTED=0 TOP=0
    ui_start
    while true; do
        ui_load
        ui_draw
        IFS= read -rsn1 KEY || break
        MESSAGE=''
        # Arrow keys arrive as three characters: Escape, [ or O, and a letter.
        if [ "$KEY" = $'\e' ]; then
            rest=''
            IFS= read -rsn2 -t 1 rest
            case $rest in
                '[A'|OA) KEY=k ;;
                '[B'|OB) KEY=j ;;
                *) continue ;;
            esac
        fi
        case $KEY in
            j) SELECTED=$((SELECTED + 1)) ;;
            k) SELECTED=$((SELECTED - 1)) ;;
            "$TAB")
                if [ "$VIEW" = today ]; then VIEW=history; else VIEW=today; fi
                SELECTED=0 TOP=0 ;;
            p)
                case $FILTER in
                    all)  FILTER=high ;;
                    high) FILTER=med ;;
                    med)  FILTER=low ;;
                    *)    FILTER=all ;;
                esac
                SELECTED=0 TOP=0 ;;
            /)
                ui_ask "Search (empty to show all): "
                SEARCH=$REPLY SELECTED=0 TOP=0 ;;
            s) ui_sync ;;
            q) break ;;
            a|d|x)
                if [ "$VIEW" = history ]; then
                    MESSAGE="Past tasks cannot be changed."
                elif [ "$KEY" = a ]; then
                    ui_add
                elif [ $COUNT -eq 0 ]; then
                    MESSAGE="There is no task to change."
                elif [ "$KEY" = d ]; then
                    ui_run cmd_done "${T_ID[SELECTED]}"
                else
                    ui_remove
                fi ;;
        esac
    done
    ui_stop
}

# ------------------------------------------------------------------- main

main() {
    local command
    if [ $# -gt 0 ]; then
        command=$1
        shift
    elif [ -t 0 ] && [ -t 1 ]; then
        command=ui
    else
        command=help
    fi

    case $command in
        help|-h|--help) usage; return ;;
        add|list|done|rm|history|search|sync|ui) ;;
        *) usage_error "unknown command '$command'" ;;
    esac

    set_day
    set_colors
    init_db
    "cmd_$command" "$@"
}

main "$@"
