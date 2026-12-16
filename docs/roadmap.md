# Roadmap: vinegar

Status: draft, 2026-12-09. Companion to `spec.md`. Section numbers like "spec 5.4" point to that file.

## 1. Overview

The project goes from an empty repository to a file manager that replaces nnn in my daily use. Each phase removes one risk or adds one capability. Each phase ends with an exit test that I can run.

The plan has three milestones:

| Milestone | What I can do | After phase |
|---|---|---|
| M1 | Browse directories and open files in vis | 1 |
| M2 | Edit a directory as text and apply the changes on disk | 4 |
| M3 | Use vinegar as my daily file manager, instead of nnn | 6 |

The phases, in order:

| Phase | Name | Size | Main risk removed |
|---|---|---|---|
| 0 | Setup | S | Odin lacks a system call that vinegar needs |
| 1 | Terminal and viewer (M1) | M | The terminal layer is unreliable |
| 2 | Editor | M | The key set does not behave like vim |
| 3 | Planner, dry run | M | Edits turn into the wrong operations |
| 4 | Executor (M2) | M | Operations on disk lose data |
| 5 | Several directories | S | Moves between directories do not work |
| 6 | Daily use (M3) | S, then one week | vinegar is not good enough to replace nnn |

Sizes are rough guesses for evenings and weekends: S is one or two evenings, M is about one weekend. I will adjust them after phase 2.

## 2. Decision gates

| Gate | After phase | Question | If yes | If no |
|---|---|---|---|---|
| D1 | 0 | Does `core:sys/linux` have `renameat2` with `RENAME_NOREPLACE`, `poll`, signals and the window size? | Use Odin's core packages | Raw system calls with `linux.syscall` |
| D2 | 1 | Do my file names need a width table (Q1)? | Add a width table to `term` | One column per character |
| D3 | 6 | After one week: which keys from `MISSED.md` (Q5)? Is rule V7 a problem (Q2)? Do I need cd on quit (Q3)? | Plan version 1.1 | Version 1 is done |

Gate D2, decided 2026-12-14: no width table. See Q1 in the spec.

## 3. Phases

### Phase 0. Setup (S)

**Goal.** Build Odin code on NixOS, and check that Odin's core packages have the system calls of spec 7 and 8.

**Tasks:**

- A flake with a dev shell: Odin, ols and just. Lock nixpkgs to the system revision, so the compiler is already in the store.
- The source layout of spec 1, with one stub per package:

  ```
  src/
    app/      the vinegar binary
    term/     terminal layer
    editor/   lines, modes, keys, undo (no I/O)
    plan/     edits to operations (no I/O)
    apply/    operations on disk, trash
  tests/
  ```

- `odin test` for the `tests/` folder.
- Read `core:sys/linux` and `core:sys/posix` for the calls of spec 10. Answer gate D1.

**Exit test.** `just check`, `just build` and `just test` pass. Gate D1 is answered.

**Result, 2026-12-09.** Done. D1: yes. `renameat2` with `.NOREPLACE`, `poll`, `rt_sigaction`, `ioctl` and `TIOCGWINSZ` are in `core:sys/linux`. Termios is in `core:sys/posix`. See spec 10.

### Phase 1. Terminal and viewer (M), milestone M1

**Goal.** A reliable terminal layer, and a read-only directory viewer (spec 4.1, 4.2, 7.1, 7.7, 8).

**Tasks:**

- Raw mode, the alternate screen, and the restore on exit, on `SIGINT`, `SIGTERM`, `SIGHUP` and on assertion failure.
- `SIGWINCH` and the redraw.
- Input decoding: UTF-8, escape sequences, the 25 ms `Esc` timeout, bracketed paste.
- One frame per `write()`. Only visible rows.
- The sanitising rule, with tests that use hostile names: escape sequences, OSC, C1 characters, invalid UTF-8.
- The entry table with ids. Listing with `lstat`, symlink targets, locked entries. Order rule B1, hidden rule B2.
- The layout of spec 8.1, the colours of spec 8.2, the cursor shapes.
- Read-only keys: `j k gg G`, `Enter`, `-`, `g.`, `:q`.
- Open a file in `$EDITOR` and come back (spec 7.7).
- Answer Q1 with a search of my home for names with wide or combining characters. Decide gate D2.

**Exit test.** I browse my home and `/nix/store` (tens of thousands of entries) without visible lag. I open a file in vis and come back to the same place. After `kill -TERM` and after a forced assertion failure, the terminal is in its normal state. A directory with hostile names shows `?` and does not change the terminal.

**Progress, 2026-12-13.** Raw mode, the alternate screen and the restore are done. `just test` runs `tests/terminal.sh`. In a pseudo-terminal, it checks that `q`, `SIGINT`, `SIGTERM`, `SIGHUP`, `SIGQUIT`, a failed assertion and a failed bounds check each leave the terminal settings as they were before, and leave the alternate screen.

The sanitising rule is done: `term.write_sanitised`, `term.sanitise` and `term.is_clean` (a locked name is a name that is not clean). `tests/sanitise_test.odin` has a table of hostile names (escape sequences, OSC, C0, DEL, C1, invalid UTF-8), every string of one or two bytes, and 100,000 random strings.

The input loop is done: `term.decode` (pure: bytes to one key) and `term.read_event` (`poll`, the 25 ms `Esc` timeout, bracketed paste, `SIGWINCH`). `tests/input_test.odin` has a table of keys and sequences, a typed stream, and every input of one to three bytes. `tests/terminal.sh` also sends an arrow, a two-byte character, `Ctrl-r`, a paste, a lone `Esc` and a resize through the real loop. Until the viewer exists, the screen shows the size and the last key.

The frame is done: `term.Frame`, `term.render` (pure: a frame to bytes) and `term.draw` (one `write()`). It has the layout of spec 8.1, the styles of spec 8.2, the cursor shapes, the scroll and the cut at the screen width. Only the visible rows are drawn. `tests/frame_test.odin` plays the output in a small screen emulator that fails on any sequence that render must not send, and checks that every cell is written or cleared. Until the listing exists, the screen shows sample lines.

The listing is done: `read_dir` (`getdents` and `d_type`), the entry table with ids, symlink targets, locked entries, and rules B1, B2 and B5. `src/app/listing_test.odin` builds a real tree in a temporary directory: every kind of entry, hidden names and hostile names. vinegar now shows a directory, read-only: the first argument or the current directory. A listing of `/nix/store` (25,638 lines) takes 25 to 41 ms. `tests/terminal.sh` runs vinegar on a directory with hostile names and checks that each shows with `?` and that none reaches the terminal as it is.

The keys and the editor are done. `handle_key` runs the read-only key set (`j k gg G`, `Enter` and `L`, `-` and `H`, `g.`, `q`, `:`, `Ctrl-l`, `:q`, `:q!`) and returns an action (`Quit`, `Edit`) for the main loop. Buffers stay in the session (rule B4). `term.hand_over` gives the terminal to the editor and takes it back. `src/app/app_test.odin` drives the keys on a real tree. `tests/terminal.sh` opens a symlink to a directory, goes back with `-`, opens a file in a fake editor, and checks the path it got, the terminal mode while it runs, a `SIGINT` sent to vinegar meanwhile, and the return to the alternate screen.

**Exit test, 2026-12-14.** Automated: the restore after `SIGTERM` and a failed assertion, a directory with hostile names, the editor round trip. Manual, in alacritty, passed: browse my home and `/nix/store` without lag, open a file in vis and come back to the same place. Phase 1 is done.

### Phase 2. Editor (M)

**Goal.** The full key set of spec 6 works on the lines of a buffer. Nothing is written to disk.

**Tasks:**

- `Line` and `Buffer` of spec 4. Normal, insert, visual line and command modes.
- Motions, operators and the `iw` text object (spec 6.2, 6.3). Word rules as in vim, `cw` as `ce`.
- Insert mode keys (spec 6.4), with the line split on `Enter`.
- The register with characterwise text and linewise lines with ids (spec 6.7).
- Undo and redo by snapshots.
- `:q` refusal, `:q!`, `:e!`. `:w` shows "not implemented yet".
- Table tests: a start buffer, a key sequence, and the expected lines, ids, cursor and register. At least one test for each key of spec 6. When I am not sure of a vim behaviour, I check it in vim and write it as a test.

**Exit test.** The key tests pass. I edit a real directory for ten minutes, then `:q!`. The output of `ls -laR` before and after is the same.

**Progress, 2026-12-15.** The phase has three steps: the motions, then insert mode with undo and redo, then the operators, the register and visual line mode.

The motions are done. The editor owns the modes and the keys: `editor.handle_key` runs one key on a buffer. The keys that need the disk or the session come back to `app` as a request (`Open`, `Parent`, `Toggle_Hidden`, `Run`). `editor.move` runs `h l w b e 0 ^ $ j k gg G`. The word motions are ports of vim's `fwd_word`, `bck_word` and `end_word`. `j` and `k` keep the column in characters (`Buffer.want`), as vim's `curswant`. `tests/vim/motions.txt` holds what vim 9.2 does with each motion from each character of `tests/vim/lines.txt`, and with 600 random walks of 2 to 10 keys: 2,172 rows. `just vim-tables` writes it again. In one `:normal`, vim drops the keys after a motion that fails, so the script runs each key in its own `:normal`. `tests/editor_test.odin` compares each row, and adds names that vim cannot show (bad bytes, control characters), 2,000 random buffers with a check of the cursor after each key, and the requests. `tests/terminal.sh` follows the cursor through six motions on the screen.

**Progress, 2026-12-16.** Insert mode, undo and redo are done. `i a I A o O` start insert mode (`begin_insert`), and `insert_key` runs the keys of spec 6.4. `insert_parts` inserts typed text, `Enter` and pastes, and gives the id to the right part of a split line. `paste_parts` drops control characters and bad bytes. `undo` and `redo` put back a copy of the lines (`begin_change`, `end_change`). The status row shows `INSERT`, and the cursor is a bar. `:e!` reads the buffer again and clears its history. `:w` and `:wq` show "not implemented yet". `tests/vim/insert.txt` holds what vim 9.2 does with each insert command from each character of `tests/vim/lines.txt`, and with 800 random walks of motions, insert sessions, `u` and `Ctrl-r`: 2,634 rows. `tests/insert_test.odin` compares each row. It also tests the ids, the empty buffer, pastes, names that vim cannot show, and 1,000 random sessions: each id stays on exactly one line, and `u` and `Ctrl-r` come back to the start and to the end. `src/app/app_test.odin` tests the frame in insert mode, `:e!`, undo with rule B4, and 3,000 random keys on a real tree: the disk is the same at the end. `tests/terminal.sh` types and pastes in insert mode, then runs `u`, then checks the `:q` refusal. On `/nix/store` (24,849 lines), one undo step takes 0.6 MB, and `o` takes 0.35 ms. The operators, the register and visual line mode come next.

### Phase 3. Planner, dry run (M)

**Goal.** `:w` turns the edits into the right operations, or into clear errors (spec 5). Nothing is written to disk yet.

**Tasks:**

- The pure procedure: entry table, buffers and a probe in, operations or errors out.
- Destinations with `/` inside (spec 5.1). The occurrence rule (spec 5.2).
- Validation rules V1 to V9 (spec 5.3).
- The order of spec 5.4, with move chains and cycles through a temporary name.
- The confirm screen and the error screen. `y` on the confirm screen shows "dry run: nothing changed".
- Table tests with a fake disk. At least these cases: rename, create a file, create a directory, create `a/b/c.txt`, trash, copy, two copies, copy without the original, move between buffers, swap, a cycle of three, a chain `a → b → c`, two lines with the same destination, a destination that exists, a kind change, each V7 case, a changed locked line, a removed locked line, empty and blank lines.
- The three examples of spec 5.6 as tests, with the exact output.

**Exit test.** The planner tests pass. The confirm screen shows example 1 of spec 5.6 exactly when I make those edits by hand.

### Phase 4. Executor (M), milestone M2

**Goal.** The operations run on disk with the safety rules of spec 9.

**Tasks:**

- Create, mkdir, move and copy with the primitives of spec 7.2. No fallback to a plain `rename`.
- Copy for files, directories and symlinks (spec 7.3). The `EXDEV` path for moves (spec 7.4).
- The trash of spec 7.5.
- Preflight, stop on the first failure, the report screen, and the reload after an apply (spec 7.6).
- End-to-end tests in a temporary directory: each phase 3 case runs on a real tree, and the result is compared with the expected tree.
- A test of `EXDEV`: a move from a `tmpfs` directory to my home, if the test environment allows it. Otherwise a manual check, written in this file.

**Exit test.** The end-to-end tests pass. I trash a file with vinegar and restore it with `trash-restore` from trash-cli (`nix shell nixpkgs#trash-cli`). The restored file is at its old path.

### Phase 5. Several directories (S)

**Goal.** Edits in several buffers apply together (spec 4.2 rule B4, spec 5).

**Tasks:**

- Buffers stay in the session. Unchanged buffers are read again when I enter them.
- `:w` plans over all buffers. The status row counts the changed buffers.
- `:q` counts the changed buffers in its refusal.
- After an apply, the current directory follows a move, or goes to the nearest parent after a trash (spec 7.6).

**Exit test.** I move a file between two directories with `dd`, `-`, `p`, `:w`. I copy a file with `yy` and `p` into a sibling directory. One plan changes three directories.

### Phase 6. Daily use (S, then one week), milestone M3

**Goal.** vinegar replaces nnn.

**Tasks:**

- A Nix derivation in this repository.
- A Home Manager module, `/etc/nixos/home/vinegar.nix`, that installs the binary. New files need `git add` before the rebuild.
- A README section with the keys.
- Use vinegar for one week instead of nnn. Write each missed key in `MISSED.md` (spec 6.7) and each other problem in this file.
- Answer Q2 and Q3. Decide gate D3.

**Exit test.** For one week, I do not start nnn. `MISSED.md` and the notes of the week are reviewed, and gate D3 is decided.

## 4. Definition of done for version 1

Version 1 is done when all goals of spec section 2 are met:

- G1. I browse directories and open files in vis from vinegar.
- G2. I rename, create, delete, move and copy by editing lines, also across directories.
- G3. Every change goes through the confirm screen.
- G4. No test and no week of daily use lost data. Every delete went to the trash.
- G5. Each key of spec 6 has a test that passes.
- G6. vinegar is one binary with libc only, and `/nix/store` scrolls without lag.

## 5. Later, not planned

These items are outside version 1. Gate D3 picks from this list and from `MISSED.md`.

| Item | Note |
|---|---|
| `/` search, `n`, `N` | The most likely first addition |
| Counts (`3j`, `2dd`) and `.` repeat | |
| cd on quit | Q3. vinegar writes its last directory to a file, a shell function reads it. |
| Changes inside a moved directory in one plan | Q2. Removes rule V7. Needs path rewriting in the planner. |
| Columns: size, date, permissions | oil has them as optional columns |
| `RENAME_EXCHANGE` for swaps | One system call instead of three moves |
| Trash in `$topdir/.Trash-$uid` | Q4 |
| The `directorysizes` trash cache | A SHOULD in the trash spec |
| Restore from the trash inside vinegar | |
| Sort options | |
