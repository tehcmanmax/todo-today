# todo-today

A command-line task manager that starts with an empty list every day. Tasks
from earlier days move to the history automatically. It is a single Bash
script that stores tasks in SQLite and has an interactive terminal view.

`tdd` is a shortcut for `todo-today`. Both names run the same program.

## Install

```sh
brew install tehcmanmax/tap/todo-today
```

This installs `todo-today` and the shortcut `tdd`.

## Requirements

- macOS with the preinstalled Bash 3.2 (newer versions also work)
- `sqlite3` 3.27 or newer (Homebrew installs it with the formula)
- `tput` and `stty`, which are standard Unix tools

To run it without installing:

```sh
./todo-today.sh add "Buy milk" "Call dentist" -p h
./todo-today.sh list
./todo-today.sh            # interactive view
```

## Commands

| Command | What it does |
|---|---|
| `tdd` or `tdd ui` | open the interactive view |
| `tdd add TEXT... [-p h\|m\|l]` | add one or more tasks for today |
| `tdd list [-p h\|m\|l]` | show today's open tasks |
| `tdd done ID` | mark one of today's tasks as done |
| `tdd rm ID` | delete one of today's tasks |
| `tdd history [YYYY-MM-DD]` | show earlier days, or one given day |
| `tdd search TEXT` | search all days |
| `tdd help` | show the usage text |

`-p` sets the priority: `h` for high, `m` for med and `l` for low. Without
it, `add` uses `m` and `list` shows all priorities. The full words `high`,
`med` and `low` also work.

Errors go to stderr. The exit code is 1 if something failed and 2 if the
command was used incorrectly.

## Interactive view

Run `tdd` without a command to open it.

| Key | Action |
|---|---|
| arrow keys or `j` / `k` | move the selection |
| `a` / `d` / `x` | add, finish or remove a task |
| `p` | filter by priority |
| `/` | search |
| Tab | switch between today and history |
| `q` | quit |

The view is drawn with `tput`, which belongs to ncurses and looks up the
right escape codes for each terminal. ncurses itself is a C library that
Bash cannot call, and other TUI tools would be an extra dependency. After
the window is resized, the next key press redraws the screen.

## Storage

The database is at `~/Library/Application Support/todo-today/tasks.db`. Set
`TODO_TODAY_DB` to use another path. `TODAY=YYYY-MM-DD` overrides the date, and
`NO_COLOR=1` turns off the colors.

A database from version 1.0.0 is converted automatically the first time a
newer version opens it.

## Tests

```sh
/bin/bash tests/test.sh
```

The tests use temporary databases, so they never touch your real tasks.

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
