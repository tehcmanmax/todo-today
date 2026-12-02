# todo-today

A command-line task manager that starts with an empty list every day. Tasks
from earlier days move to the history automatically. It is a single Bash
script that stores tasks in SQLite. It has an interactive terminal view and can
sync tasks between devices with rsync.

## Requirements

- macOS with the preinstalled Bash 3.2 (newer versions also work)
- `sqlite3` 3.27 or newer
- `rsync`, only for syncing, and `ssh` if you sync with a server
- `tput` and `stty`, which are standard Unix tools

## Install
```brew install tehcmanmax/tap/todo-today```

## Run

```sh
./todo-today.sh add "Buy milk" "Call dentist" --priority high
./todo-today.sh list
./todo-today.sh            # interactive view
```

The Homebrew formula installs the script as `todo-today` with the short name
`tdd`.

## Commands

| Command | What it does |
|---|---|
| `tdd` or `tdd ui` | open the interactive view |
| `tdd add TEXT... [--priority high\|med\|low]` | add one or more tasks for today |
| `tdd list [--priority X]` | show today's open tasks |
| `tdd done ID` | mark one of today's tasks as done |
| `tdd rm ID` | remove one of today's tasks |
| `tdd history [YYYY-MM-DD]` | show earlier days, or one given day |
| `tdd search TEXT` | search all days |
| `tdd sync [DEST]` | exchange tasks with other devices |
| `tdd help` | show the usage text |

Errors go to stderr. The exit code is 1 if something failed and 2 if the
command was used incorrectly.

## Interactive view

| Key | Action |
|---|---|
| arrow keys or `j` / `k` | move the selection |
| `a` / `d` / `x` | add, finish or remove a task |
| `p` | filter by priority |
| `/` | search |
| `s` | sync |
| Tab | switch between today and history |
| `q` | quit |

`tput` uses the terminal database from ncurses, so the interface works without
hard-coded terminal codes or extra dependencies. After the window is resized,
the next key press redraws the screen.

## Sync

Use a shared folder or a server you can reach with SSH:

```sh
tdd sync "/Volumes/Share/todo-today"
tdd sync user@server:todo-today
tdd sync                   # uses the last destination again
```

Run it on each device. A change reaches another device after the first device
has synced, followed by the other one. Set up SSH keys to sync with a server
from the interactive view, because it cannot ask for a password. rsync creates
the last folder of the destination if it is missing, but not its parents.

How it works:

1. Every device has a random name. Every task has a random `uid`, a `version`
   and the name of the `device` that last edited it. Each edit adds one to the
   version. The short ID in `list` is local and can differ between devices.
2. A device uploads a snapshot of its tasks as `<device>.db`. It never writes
   another device's file, so two devices can't overwrite each other's data.
   The live database itself is never copied.
3. It downloads the other snapshots and merges each one in a transaction. For
   every task, the higher version wins. If the versions are equal, the higher
   device name wins. The order of the syncs doesn't matter, so all devices end
   up with the same tasks.
4. A removed task stays in the database as a marker without its description.
   Otherwise another device would bring the task back.

Versions count edits and don't depend on clocks. This means that two edits made
offline win over one later edit on another device. The losing edit is dropped.
Don't copy a database to set up a new device, because both would have the same
device name. Run `tdd sync DEST` there instead. Snapshots are not encrypted, so
use a destination you trust.

## Storage

The database is at `~/Library/Application Support/todo-today/tasks.db`. Set
`TODO_TODAY_DB` to use another path. `TODAY=YYYY-MM-DD` overrides the date, and
`NO_COLOR=1` turns off the colors.

## Tests

```sh
/bin/bash tests/test.sh
```

The tests use temporary databases. Sync is tested with three simulated devices
and a shared folder.

## Known limits

- Dates are checked with a regex, so `2026-02-31` is accepted but has no tasks.
- Search ignores upper and lower case only for the letters A to Z.
- Wide characters such as emoji can be cut off at the edge of the screen.

## Files

| File | Content |
|---|---|
| `todo-today.sh` | the program |
| `tests/test.sh` | the tests |
| `completions/_todo-today` | zsh completion |
