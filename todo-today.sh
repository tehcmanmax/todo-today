#!/bin/bash
# todo-today: a daily task manager in Bash with SQLite.
# Must keep working with Bash 3.2, the version that ships with macOS.
# Installed as todo-today. tdd is a shortcut for the same program.

set -u

PROG=${0##*/}
DB=${TODO_TODAY_DB:-$HOME/Library/Application Support/todo-today/tasks.db}
SCHEMA_VERSION=2
TAB=$'\t'
BY_PRIORITY="CASE priority WHEN 'high' THEN 1 WHEN 'med' THEN 2 ELSE 3 END"

TASK_COLUMNS="
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    day         TEXT    NOT NULL,
    status      TEXT    NOT NULL DEFAULT 'open'
                        CHECK (status IN ('open', 'done')),
    priority    TEXT    NOT NULL DEFAULT 'med'
                        CHECK (priority IN ('high', 'med', 'low')),
    description TEXT    NOT NULL
                        CHECK (instr(description, char(10)) = 0)"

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
tdd is a shortcut for todo-today.

Usage:
  $PROG                         open the interactive view
  $PROG add TEXT... [--priority high|med|low]
  $PROG list [--priority high|med|low]
  $PROG done ID
  $PROG rm ID
  $PROG history [YYYY-MM-DD]
  $PROG search TEXT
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
    local found steps
    command -v sqlite3 >/dev/null || die "sqlite3 is not installed"
    mkdir -p "$(dirname "$DB")" || die "cannot create the folder for $DB"
    found=$(run_sql "PRAGMA user_version;") || die "cannot open database $DB"
    case $found in
        "$SCHEMA_VERSION") return ;;
        0)  steps="CREATE TABLE IF NOT EXISTS tasks ($TASK_COLUMNS);" ;;
        # Version 1.0.0 had extra columns for syncing between devices.
        # Removed tasks were kept as markers, so they are left out here.
        1)  steps="
                ALTER TABLE tasks RENAME TO old_tasks;
                CREATE TABLE tasks ($TASK_COLUMNS);
                INSERT INTO tasks (id, day, status, priority, description)
                    SELECT id, day, status, priority, description
                    FROM old_tasks WHERE status <> 'deleted';
                DELETE FROM sqlite_sequence WHERE name = 'tasks';
                UPDATE sqlite_sequence SET name = 'tasks'
                    WHERE name = 'old_tasks';
                DROP TABLE old_tasks;
                DROP TABLE meta;" ;;
        *)  die "$DB was created by a newer version of todo-today" ;;
    esac
    run_sql "BEGIN IMMEDIATE;
             $steps
             PRAGMA user_version = $SCHEMA_VERSION;
             COMMIT;" || die "cannot set up database $DB"
}

# select_tasks CONDITION ORDER: prints matching tasks, one per line.
select_tasks() {
    run_sql "SELECT id, day, status, priority, description FROM tasks
             WHERE $1 ORDER BY $2;"
}

# Explains why done or rm did not change a row.
explain_refusal() {
    local row day status
    row=$(run_sql "SELECT day, status FROM tasks WHERE id = $1;") ||
        die "cannot read the database"
    [ -n "$row" ] || die "there is no task with ID $1"
    IFS=$TAB read -r day status <<< "$row"
    [ "$day" = "$DAY" ] ||
        die "task $1 belongs to $day, only today's tasks can be changed"
    die "task $1 is already $status"
}

# --------------------------------------------------------------- commands

cmd_add() {
    local priority=med options=1 text values='' sep=''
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

    for text in "${texts[@]}"; do
        # Trim spaces and tabs at both ends.
        text=${text#"${text%%[! $TAB]*}"}
        text=${text%"${text##*[! $TAB]}"}
        [ -n "$text" ] || usage_error "a description cannot be empty"
        case ${text//$TAB/} in
            *[[:cntrl:]]*)
                usage_error "a description must be one line without control characters" ;;
        esac
        values="$values$sep('$DAY', '$priority', $(sql_quote "$text"))"
        sep=', '
    done
    run_sql "INSERT INTO tasks (day, priority, description)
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
    changed=$(run_sql "UPDATE tasks SET status = 'done'
                       WHERE id = $1 AND day = '$DAY' AND status = 'open';
                       SELECT changes();") || die "cannot update task $1"
    [ "$changed" = 1 ] || explain_refusal "$1"
    echo "Task $1 is done."
}

cmd_rm() {
    local changed
    [ $# -eq 1 ] || usage_error "rm needs exactly one ID"
    check_id "$1"
    changed=$(run_sql "DELETE FROM tasks WHERE id = $1 AND day = '$DAY';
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

# --------------------------------------------------------- interactive view
#
# The feedback on the proposal suggested curses/ncurses or another TUI library
# for an attractive, usable interface. ncurses is a C library, and Bash cannot
# call C functions. ncurses also installs the tput command, which looks up the
# right escape codes for the current terminal in its terminfo database. This
# view uses tput, so it gets the terminal handling of ncurses without a new
# dependency. Tools like dialog or gum would have to be installed separately,
# and the proposal allows only sqlite3 and standard Unix tools.
#
# A curses program gets these from the library. Here the code does them:
# - ui_start and ui_stop switch to a separate screen and back, so the shell
#   looks the same after quitting, even after Ctrl-C.
# - ui_draw builds the whole screen in one string and prints it at once, so it
#   does not flicker. It reads the window size every time.
# - cmd_ui reads single keys, including arrow keys, without waiting for Enter.
# - ui_run calls the normal commands, so the view follows the same rules and
#   an error is shown as a message instead of closing the view.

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
        keys="a add  d done  x remove  p priority  / search  Tab history  q quit"
    else
        title=" todo-today | history before $DAY | $COUNT task(s)"
        keys="p priority  / search  Tab today  q quit"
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
        add|list|done|rm|history|search|ui) ;;
        *) usage_error "unknown command '$command'" ;;
    esac

    set_day
    set_colors
    init_db
    "cmd_$command" "$@"
}

main "$@"
