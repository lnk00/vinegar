# Spec: vinegar, a file manager where a directory is a text buffer

Status: draft, 2026-12-09. Owner: me. Audience: me, and any agent that helps me build it.

## 1. Summary

I miss oil.nvim since I stopped using Neovim. In oil, a directory is a text buffer. I rename a file by editing its line, delete a file by deleting its line, and move a file by cutting its line in one directory and pasting it in another. `:w` shows the changes and applies them.

vinegar brings this model to a standalone terminal program. It has its own small modal editor, with a fixed subset of vim keys (section 6). It does not embed or call a general text editor for the listing. It opens files in my editor (`$EDITOR`, today vis).

The name is a reference to oil: oil and vinegar.

| Part | What it is | Package |
|---|---|---|
| Binary | `vinegar`: screens, the session of directory buffers, listing, opening files | `src/app` |
| Terminal layer | Raw mode, keys, drawing | `src/term` |
| Editor | Lines with entry ids, modes, keys, register, undo. No I/O. | `src/editor` |
| Planner | Edited buffers to file operations. No I/O. | `src/plan` |
| Executor | File operations on disk, trash | `src/apply` |

## 2. Goals and non-goals

### Goals

- G1. I can browse directories and open files in my editor.
- G2. I can change the file system by editing lines: rename, create a file, create a directory, delete, move and copy, also across directories.
- G3. Nothing changes on disk before I confirm a plan that lists every operation.
- G4. vinegar never loses data. It never overwrites, and deletes go to the trash.
- G5. The keys of section 6 work as in vim. Keys outside section 6 do nothing.
- G6. One binary with no C library except libc. A directory with 10,000 entries opens and scrolls without visible lag.

### Non-goals

- Full vim emulation. Counts, `.` repeat, macros, named registers, search, marks, `f`/`t` motions, `J`, `r`, `~`, visual character and block modes are not in version 1. Section 6.7 says how a key gets added.
- Preview of files or images, a tree view, split panes, tabs.
- Columns for size, date, permissions or owner. Edits of permissions or owner.
- Remote file systems (oil's ssh and s3 adapters).
- Restore from the trash inside vinegar. Any freedesktop trash tool can restore.
- Mouse support, a configuration file, sort options.
- Windows and macOS.

## 3. Architecture

```
                      app (binary: vinegar)
         session of buffers, listing, screens, $EDITOR
        /              |                 |               \
   term             editor              plan             apply
   raw mode,        lines, modes,       edits → ops,     ops → disk,
   keys, drawing    keys, undo          validation,      trash
                                        order
   I/O              no I/O              no I/O           I/O
```

- `editor` and `plan` do no I/O. Unit tests drive them without a terminal or a disk.
- `editor` imports `term` only for its `Key` type, and calls no procedure of `term`. A key that needs the disk or the session (`Enter`, `-`, `g.`, a command) comes back to `app` as a request, and `app` runs it.
- The model types of section 4 (`Entry_Id`, `Kind`, `Entry`, `Line`, `Buffer`) are in `editor`. `app` and `plan` import them. `app` is package `main`, so no other package can import it. Its tests are in `src/app` and run with `odin test src/app`.
- `plan` gets a probe procedure that says whether a path exists and what kind it is. Tests pass a fake disk.
- `term` is the only package that writes to the terminal.
- `apply` is the only package that changes the disk.
- The program runs on one thread. The main loop waits on stdin with `poll()`.

## 4. Model

### 4.1 Entries and lines

An entry is a file system object that vinegar listed. It gets an id the first time it is listed. Ids start at 1 and are never reused in a session. Id 0 means "a new line, no entry".

```odin
Entry_Id :: distinct u32 // 0 = a new line

Kind :: enum u8 {File, Dir, Symlink, Other}

Entry :: struct {
	id:            Entry_Id,
	path:          string, // absolute and cleaned. Symlinks are not resolved.
	kind:          Kind,
	target:        string, // Symlink only: the target as readlink gives it. Shown, never edited.
	target_is_dir: bool,   // Symlink only: the target is a directory
	locked:        bool,   // the name cannot be shown as text (section 4.3)
}

Line :: struct {
	id:   Entry_Id,
	text: string,
}
```

The session keeps one table of entries, by id and by path. When vinegar lists a path that is already in the table, the entry keeps its id.

The text of a line is the entry name. A trailing `/` marks a directory, or a symlink whose target is a directory. The id is not part of the text. It lives in the `Line` struct, so the cursor never meets it and no edit can damage it. This is the main difference from oil, which keeps the id in the text and hides it.

### 4.2 Buffers

The session has one buffer for each directory that I opened.

```odin
Buffer :: struct {
	dir:         string,     // absolute path of the directory
	lines:       [dynamic]Line,
	listed:      []Line,     // the lines as read from disk
	show_hidden: bool,
	cursor:      [2]int,     // line, byte column
	want:        int,        // the column that j and k keep, in characters (vim's curswant)
	top:         int,        // the first visible line
	arena:       virtual.Arena, // the lines, their text and the undo steps. Freed when the directory is read again.
	undo, redo:  [dynamic]Step,
}

Step :: struct {
	lines:  []Line, // a copy of all the lines
	cursor: [2]int, // where the change started (section 6.7)
}
```

A buffer is *changed* when its lines differ from `listed`.

Rules:

- B1. Order on read: directories first (a symlink to a directory counts as one, as its line ends with `/`), then by name ignoring ASCII case, then by bytes.
- B2. Names that start with `.` are hidden, unless `show_hidden` is set. A hidden entry is not in the buffer, so it cannot be deleted by accident.
- B3. `g.` is refused while the buffer is changed. The message is "write or undo first".
- B4. A buffer stays in the session when I leave it, so edits survive navigation. An unchanged buffer is read again from disk each time I enter it. A changed buffer is not.
- B5. `.` and `..` are never listed.
- B6. When a buffer is read again, the cursor stays on the same entry if it is still there, else on the same line number. `-` puts the cursor on the directory I came from. `-` in `/` does nothing.
- B7. vinegar starts in the directory of its first argument, else in the current directory. It takes the current directory from `$PWD` when `$PWD` names it, so the path keeps the symlinks I went through. Else it uses `getcwd`.

### 4.3 Locked entries

A name is locked when it is not valid UTF-8, or when it contains a control character (U+0000 to U+001F, U+007F, U+0080 to U+009F). Such a name cannot be edited as text safely.

- vinegar shows a locked name with each bad byte or character replaced by `?`, in dim text.
- A locked line can stay unchanged, or be removed. Removal trashes the entry by its id, so the real name is used.
- Any other change to a locked line is a plan error (rule V8).

## 5. From edits to operations

`:w` runs the planner on all buffers of the session, changed or not. The result is a list of operations, or a list of errors. It is never both.

```odin
Op :: union {
	Trash,  // {path}
	Mkdir,  // {path}
	Copy,   // {from, to}
	Move,   // {from, to}
	Create, // {path}
}
```

### 5.1 Destinations

The destination of a line is `buffer.dir + "/" + text`, without the trailing `/`.

A `/` inside the text makes a path. In the buffer of `~/x`, the new line `docs/readme.md` creates `~/x/docs` if it does not exist, then `~/x/docs/readme.md`. This also works for lines with an id: renaming `a.txt` to `old/a.txt` moves it into `old`. When several lines need the same new directory, or a line `docs/` also exists, the plan creates the directory once. This is not a V5 error.

Lines whose text is empty or only spaces are ignored.

### 5.2 Occurrence rule

For each entry id, the planner counts the lines that carry it, in all buffers.

| Lines with the id | One of them is at the entry's path | Result |
|---|---|---|
| 0 | | Trash |
| 1 | Yes | Nothing |
| 1 | No | Move |
| 2 or more | Yes | One copy for each other line |
| 2 or more | No | One copy for each line but the first, then a move to the first |

"The first" is the first line in the order of buffers by path, then by line number. Copies read the original path, so they run before the move (section 5.4).

A line with id 0 creates a directory if its text ends with `/`. Otherwise it creates an empty file.

So `dd` and `p` in another buffer move a file, `yy` and `p` copy it, and `cw` renames it.

### 5.3 Validation

The plan is refused if one of these rules fails. Each error names the buffer and the line.

| Rule | Text | Example of an error |
|---|---|---|
| V1 | Each path component is not empty, is not `.` or `..`, has no NUL byte, and has 255 bytes or fewer | `a//b`: empty name |
| V2 | A component has no leading or trailing space | `notes.txt ` |
| V3 | The text does not start with `/` | `/etc/x`: absolute paths are not allowed |
| V4 | An entry keeps its kind: the text ends with `/` only for a directory or a symlink to a directory | `src` was `src/`: a directory cannot become a file |
| V5 | Two operations never have the same destination | Two lines `a.txt` |
| V6 | Each destination is free, at the step of section 5.4 | `b.txt` already exists |
| V7 | When a directory is moved, copied or trashed, no other operation has a source or a destination inside it, and its own buffer is unchanged | `src/` renamed and `src/x.c` changed: write in two steps |
| V8 | A locked line is unchanged or removed | A locked name was edited |
| V9 | Each parent of a destination is a directory, or a directory that the plan creates | `notes.txt/x`: `notes.txt` is a file |

V7 makes the order simple, because no operation depends on a path that another operation changes. oil supports such plans. vinegar does not in version 1 (open question Q2).

### 5.4 Order

| Step | Operations | Each destination must be free |
|---|---|---|
| 1 | Trash | (no destination in the listing) |
| 2 | Mkdir, parents first | After step 1 |
| 3 | Copy | After step 1 |
| 4 | Move | After step 1, or freed by an earlier move of step 4 |
| 5 | Create | After step 4 |

Reasons:

- Trash runs first. By V7 and the occurrence rule, a trashed entry is never the source of another operation. Trash frees paths for the next steps.
- Mkdir runs before copies, moves and creates, because they can go into new directories.
- Copies run before moves, so they read the original paths.
- Creates run last, so they can use a path that a move freed.

Moves: a move whose destination is the source of another move waits for that move. A cycle (`a → b`, `b → a`) goes through a temporary name, `.vinegar-<pid>-<n>`, in the directory of the first source. Every move uses `RENAME_NOREPLACE` (section 7.2), so a wrong order fails and never overwrites.

### 5.5 Confirm screen

The confirm screen lists the operations in the order of section 5.4. `y` applies them. `n` or `Esc` goes back to the buffers, with all edits kept. Paths under my home show `~`.

### 5.6 Examples

**Example 1.** The buffer of `~/x` reads `src/` (id 1), `a.txt` (id 2), `b.txt` (id 3), `old.md` (id 4). I make these edits:

| Edit | Keys |
|---|---|
| Delete `old.md` | `dd` on its line |
| Rename `a.txt` to `notes.txt` | `ciw` on `a`, type `notes` |
| Copy `b.txt` to `b2.txt` | `yy` `p` on `b.txt` makes a second line `b.txt` with id 3. Then `cw` on its `b`, type `b2`. |
| Create `docs/readme.md` | `o`, type `docs/readme.md` |

The buffer is now:

```
src/            id 1
notes.txt       id 2
b.txt           id 3
b2.txt          id 3
docs/readme.md  id 0
```

`:w` shows:

```
TRASH   ~/x/old.md
MKDIR   ~/x/docs
COPY    ~/x/b.txt → ~/x/b2.txt
MOVE    ~/x/a.txt → ~/x/notes.txt
CREATE  ~/x/docs/readme.md
```

**Example 2, a swap.** `a.txt` (id 1) and `b.txt` (id 2) become `b.txt` (id 1) and `a.txt` (id 2). The process id is 4242.

```
MOVE    ~/x/a.txt → ~/x/.vinegar-4242-1
MOVE    ~/x/b.txt → ~/x/a.txt
MOVE    ~/x/.vinegar-4242-1 → ~/x/b.txt
```

**Example 3, a move between directories.** In `~/x`, `dd` on `notes.txt`. `Enter` on `src/`. `p`. `:w` shows:

```
MOVE    ~/x/notes.txt → ~/x/src/notes.txt
```

## 6. Keys

This is the full key set of version 1. Keys outside this section do nothing.

### 6.1 Modes

| Mode | Entered with | Left with |
|---|---|---|
| Normal | Start, `Esc` | |
| Insert | `i a I A o O`, `c` operators | `Esc` |
| Visual line | `V` | `Esc`, `d`, `y` |
| Command | `:` | `Enter`, `Esc` |

The confirm screen (section 5.5) and the report screen (section 7.6) are not modes. They take only their own keys.

### 6.2 Normal mode

| Keys | Action |
|---|---|
| `h` `l` | Left, right, within the line |
| `j` `k` | Down, up |
| `w` `b` `e` | Next word start, previous word start, word end |
| `0` `^` `$` | Line start, first non-blank character, line end |
| `gg` `G` | First line, last line |
| `i` `a` | Insert before the cursor, after the cursor |
| `I` `A` | Insert before the first character that is not blank, at line end |
| `o` `O` | New line below, above. It has id 0: a new entry. |
| `x` | Delete the character under the cursor |
| `D` `C` | Delete to line end. Change to line end. |
| `d{m}` `c{m}` `y{m}` | Delete, change, yank over motion `{m}` (section 6.3) |
| `dd` `cc` `yy` | Delete the line. Change the line text (the line keeps its id). Yank the line. |
| `p` `P` | Paste after, before |
| `V` | Visual line mode |
| `u` `Ctrl-r` | Undo, redo |
| `Enter` `L` | Open the entry: a directory opens its buffer, a file opens in the editor (section 7.7) |
| `-` `H` | Open the buffer of the parent directory. `H` and `L` are there for my nnn habit: left goes up, right goes in. |
| `g.` | Show or hide hidden entries (rule B3) |
| `:` | Command line |
| `q` | Quit, as `:q`: refused when a buffer is changed. For my nnn habit. |
| `Ctrl-l` | Redraw the screen |

Motions, decided 2026-12-15 in phase 2. They do what vim 9.2 does with its defaults:

- `h` and `l` stay in the line (vim's `whichwrap=b,s`). An `h` or `l` that cannot move does not change the column that `j` and `k` keep.
- `w`, `b` and `e` go across lines. An empty line is a word for `w` and `b`, not for `e`. After an operator, they stay in the line (section 6.3).
- `j` and `k` keep the column, in characters, as vim's `curswant`. After `$`, they go to the end of each line.
- `gg` and `G` go to the first character that is not blank, as vim with `startofline`, its default. Neovim keeps the column. I follow vim, as G5 says.

`tests/vim/motions.txt` holds what vim 9.2 does with each motion from each character of a test buffer, and with random walks. The tests compare each row. `just vim-tables` writes it again.

### 6.3 Motions for operators

| Motions | Kind |
|---|---|
| `h l w b e 0 ^ $` | Characterwise, within the line |
| `j k gg G` | Linewise |
| `iw` | The word under the cursor (text object) |

As in vim, `cw` on a word acts like `ce`.

A word is as in vim: a run of keyword characters (letters, digits, `_`, and any non-ASCII character), or a run of other non-blank characters. So `my-file.txt` has five words: `my`, `-`, `file`, `.`, `txt`. `ciw` on `txt` changes only the extension.

Blanks are space and tab. In a locked name, each byte that is not valid UTF-8 is a keyword character, and a control character is not. Vim gives some non-ASCII characters their own classes: CJK, emoji, Unicode punctuation, and U+00A0 as a blank. vinegar does not: the rule above stays one line, and Q1 found one non-ASCII name in my home.

### 6.4 Insert mode

| Keys | Action |
|---|---|
| Printable characters | Insert |
| `Backspace` | Delete the character before the cursor. At line start it does nothing: lines never join. |
| `Ctrl-w` | Delete the word before the cursor |
| `Ctrl-u` | Delete to line start |
| `Enter` | Split the line. The first part keeps the id. The second part gets id 0. |
| `Esc` | Back to normal mode. The cursor moves one left, as in vim. |

Other control keys and the arrow keys are ignored. Text pasted with bracketed paste (section 8.3) is inserted. A newline in pasted text splits the line, as `Enter` does.

Insert mode, decided 2026-12-16 in phase 2:

- The keys do what vim 9.2 does with `backspace=indent,start,nostop`. `Backspace`, `Ctrl-w` and `Ctrl-u` also delete text that was there before insert mode started, and never join lines. `Ctrl-w` and `Ctrl-u` do not stop at the place where insert mode started. Vim with its defaults (`backspace=indent,eol,start`) stops there once. I follow the table above: one key, one action, and no stop at a place that the screen does not show.
- `Ctrl-w` deletes the blanks before the cursor, then the characters of one class before them (section 6.3).
- `I` inserts before the first character that is not blank, as vim's `I`. In a line of blanks, it inserts at the end.
- `Enter`: when the first part is a text that the planner ignores (empty or only spaces, section 5.1), the second part keeps the id and the first part gets id 0. Without this, `Enter` at the start of a name moves the entry to an empty line, and the plan trashes the entry and creates a new empty file with its name.
- A paste inserts only what typing can insert. Control characters (C0, DEL, C1) and bytes that are not valid UTF-8 are dropped. A tab is dropped too: typed, it is `Ctrl-i`. A line break is `\n`, `\r\n` or `\r`.
- vim's buffer always has a line. An empty directory has none. There, `i a I A o O` add one line with id 0, and insert mode starts on it.

`tests/vim/insert.txt` holds what vim 9.2 does on `tests/vim/lines.txt` with each insert command from each character, and with 800 random walks of motions, insert sessions, `u` and `Ctrl-r`: 2,634 rows. The tests compare the lines, the cursor and the column that `j` and `k` keep. `just vim-tables` writes the file again. Ids, pastes and names with bad bytes are not in vim, so they have their own tests.

### 6.5 Visual line mode

`j k gg G` extend the selection. `d` deletes the lines. `y` yanks them. `Esc` leaves.

### 6.6 Commands

| Command | Action |
|---|---|
| `:w` | Plan, confirm, apply (section 5) |
| `:q` | Quit. Refused when a buffer is changed: "N buffers changed: :w or :q!" |
| `:q!` | Quit and drop all changes |
| `:wq` | `:w`, then quit after a successful apply |
| `:e!` | Drop the changes of the current buffer and read it again |

On the command line, `Backspace` on an empty line leaves command mode, as in vim. An unknown command shows "not a command: <text>".

Until the planner exists (roadmap phase 3), `:w` and `:wq` show "not implemented yet" and change nothing.

### 6.7 Register and undo

**Register.** One unnamed register. It holds either characterwise text, or whole lines with their ids. `d`, `c`, `x` and `y` fill it, as in vim. `p` and `P` of lines insert copies of the lines, ids included. Text pasted inside a line does not change the id of that line.

**Undo.** Each buffer has its own undo history. One step is one normal-mode command that changes the buffer, or one insert session (from the key that starts insert mode to `Esc`, including the text that a `c` operator deleted). A step stores a copy of all lines, because directories are small. An apply clears the undo history of all buffers: disk changes cannot be undone, and the trash is the safety net.

Undo, decided 2026-12-16 in phase 2:

- As in vim, an insert session that changed nothing makes no step. A session that changed a line and then changed it back makes one.
- After `u` and `Ctrl-r`, the cursor goes back to where the change started: the same line and column, clamped to the line. vim does this after an insert session (`tests/vim/insert.txt`). As in vim, `u` and `Ctrl-r` reset the column that `j` and `k` keep, also when there is nothing to undo or redo. Then the status row shows "already at oldest change" or "already at newest change".
- The steps are in the arena of the buffer. Each read of the directory frees the arena, so it clears the history: rule B4, `g.`, `:e!`, and the read after the editor (section 7.7). Only an unchanged buffer is read again, except with `:e!`. So a read drops only redo steps, or changes that `:e!` drops anyway.
- Measured on `/nix/store` (24,849 lines): a step takes 0.6 MB. `o` takes 0.35 ms, because of the copy for undo. `u` and `Ctrl-r` take 0.17 ms. A typed key takes less than 1 µs. 1,000 insert sessions hold 600 MB until the buffer is read again. In a directory of 100 entries, a step takes 2.4 KB. Version 1 has no undo limit. A limit like vim's `undolevels=1000` would free nothing, because the steps are in the arena.

**Adding a key.** Each time I miss a key, I write it in `MISSED.md` with the date and what I wanted to do. A key goes into version 1.x after three entries. The change starts with this section.

## 7. File operations on disk

### 7.1 Listing

- vinegar reads a directory with `getdents` from `core:sys/linux`, and takes the kind of each entry from its `d_type`, so it does not follow symlinks. An entry without a `d_type` gets one `fstatat` with `AT_SYMLINK_NOFOLLOW`. `core:os` `read_directory` makes about four system calls for each entry: on `/nix/store` (25,000 entries) it takes 116 to 354 ms, against 8 ms for `getdents`. A full listing of `/nix/store`, with the entry table and the order, takes 25 to 41 ms.
- For a symlink, it reads the target with `readlinkat` and `fstatat`s it, following the link, to set `target_is_dir`. A broken link counts as a file.
- The symlink target shows as dim text after the name, for example `config → ../dotfiles/config`. The target is not part of the line text and cannot be edited.

### 7.2 Safety primitives

| Operation | System call | On an existing destination |
|---|---|---|
| Create | `open(O_CREAT \| O_EXCL \| O_WRONLY, 0o666)`, then `close` | Fails with `EEXIST` |
| Mkdir | `mkdir(0o777)` | Fails with `EEXIST` |
| Move | `renameat2(..., RENAME_NOREPLACE)` | Fails with `EEXIST` |
| Copy | Create, mkdir and `symlink` for each item | Fails with `EEXIST` |

The process umask applies to the modes. If a file system does not support `RENAME_NOREPLACE` (`EINVAL`), the move fails. vinegar never falls back to a plain `rename`.

### 7.3 Copy

| Kind | Copy |
|---|---|
| File | The content, in chunks, then the permission bits |
| Dir | `mkdir`, then each child, then the permission bits |
| Symlink | A new symlink with the same target |
| Other (FIFO, socket, device) | The operation fails |

Owner and timestamps are not copied in version 1.

### 7.4 Move

`renameat2` with `RENAME_NOREPLACE`. If the source and the destination are on different file systems (`EXDEV`), vinegar copies (section 7.3), then removes the source tree. It removes the source only after the full copy succeeded.

### 7.5 Trash

vinegar follows the freedesktop.org Trash specification, version 1.0, with the home trash only: `$XDG_DATA_HOME/Trash`, by default `~/.local/share/Trash`. It creates `info/` and `files/` with mode `0700` if they do not exist.

1. Pick a name: the base name of the entry. If `files/<name>` or `info/<name>.trashinfo` exists, add `.2`, `.3`, and so on.
2. Create `info/<name>.trashinfo` with `O_EXCL`. The spec requires the info file first, with `O_EXCL`. If it exists, go back to step 1 with the next suffix.
3. Write the info file:

   ```
   [Trash Info]
   Path=/home/lnk0/x/old%20notes.md
   DeletionDate=2026-12-09T14:30:00
   ```

   `Path` is the absolute path, with bytes escaped as in URLs (RFC 2396, section 2). `DeletionDate` uses the format `YYYY-MM-DDThh:mm:ss` in local time.
4. Move the entry to `files/<name>` with `RENAME_NOREPLACE`. On `EXDEV`, copy and remove (section 7.4). The spec allows this copy into the home trash for files on other file systems, and calls it costly.
5. If step 4 fails, remove the info file of step 2.

vinegar does not write the `directorysizes` cache. The spec says SHOULD, not MUST, for it. Trash tools compute the sizes when the cache has no entry.

### 7.6 Preflight and failure

**Preflight.** Before step 1, vinegar checks the disk again: each source still exists with the kind it had at listing time, and each destination is free as section 5.4 requires. If a check fails, nothing runs. The message is "the disk changed since the listing: :e! to read again".

**Failure.** vinegar stops at the first operation that fails. The report screen shows the operations that ran, the one that failed with its error, and the ones that did not run. There is no rollback. Trashed entries can be restored with a trash tool.

**After an apply,** successful or not, the session drops all buffers and clears undo. It reads the current directory again. If that directory was moved, vinegar follows it to its new path. If it was trashed, vinegar goes to the nearest parent that exists.

### 7.7 Opening a file

`Enter` on a file line with an id opens the entry's path (the path at listing time) in `$VISUAL`, else `$EDITOR`, else `vi`. An empty variable counts as not set. vinegar runs `/bin/sh -c '<editor> "$1"' vinegar <path>`, so the path is an argument and never part of the command text. Before the editor starts, vinegar leaves the alternate screen and restores the terminal mode. After the editor exits, it enters them again and redraws.

While the editor runs, vinegar ignores `SIGINT` and `SIGQUIT`, as `system(3)` does, so a `Ctrl-c` meant for the editor does not end vinegar. The editor gets the default actions back before `exec`. vinegar reads the terminal settings only once, at start: an editor that leaves the terminal in another state does not change what vinegar restores at exit. After the editor, an unchanged buffer is read again, because the editor can change the directory. A status other than 0 shows "<editor> exited with status <n>".

On a line with id 0, `Enter` shows "write first".

## 8. Terminal

### 8.1 Layout

```
~/x/ [+]
src/
b.txt
b2.txt
config → ../dotfiles/config
notes.txt



NORMAL                                         1 buffer changed
```

- First row: the buffer's directory, with `~` for my home. `[+]` when the buffer is changed.
- Last row: the mode, then a message. While I type a command, it is the command line. On the right, the number of changed buffers, when it is not zero.
- The rows between show the lines. The view scrolls to keep the cursor visible, and never past the point where the last line is on the last row before the status. A symlink target is drawn dim after the name. It is not part of the line text.
- A line longer than the screen is cut. When the cursor is past the right edge, it is shown on the last column.

### 8.2 Colours

vinegar uses only the 16 ANSI colours and text attributes, so the terminal theme decides the real colours.

| Element | Style |
|---|---|
| Directory | Bold, colour 4 (blue) |
| Symlink name | Colour 6 (cyan) |
| Symlink target, locked name | Dim |
| First row | Bold |

The cursor is a block in normal mode and a bar in insert mode (`CSI 2 q`, `CSI 6 q`).

### 8.3 Terminal handling

- Raw mode with `tcgetattr` and `tcsetattr` from `core:sys/posix`. The alternate screen with `CSI ?1049h`.
- vinegar restores the terminal on a normal exit, on `SIGINT`, `SIGTERM`, `SIGHUP` and `SIGQUIT`, on the crash signals (`SIGSEGV`, `SIGILL`, `SIGTRAP`, `SIGABRT`, `SIGBUS`, `SIGFPE`), and in Odin's assertion failure handler. After the restore, the signal ends vinegar with its default action, so the exit status does not change. `tests/terminal.sh` tests these cases.
- `SIGWINCH` sets a flag. `poll()` returns with `EINTR`, the loop reads the size with `ioctl(TIOCGWINSZ)` and redraws.
- Input is UTF-8. A lone `Esc` is the Esc key if no other byte follows within 25 ms. Otherwise it starts an escape sequence. Details: `Esc Esc` is the Esc key, and the second `Esc` starts the next key. `Esc` and a key in the same read is an Alt key, which vinegar ignores. A paste waits for its end marker, with no timeout. `Backspace` is byte 0x7f, which alacritty sends. Byte 0x08 is `Ctrl-h`.
- Bracketed paste is on. Pasted text goes into the line in insert mode, and is ignored in the other modes. A paste in normal mode never runs as commands.
- Each frame is built in memory and written with one `write()`. Only visible rows are drawn.
- Each character takes one column (gate D2: no width table).

### 8.4 Sanitising rule

All text that comes from the file system (names, symlink targets, error messages that contain paths) is shown with invalid UTF-8 bytes and control characters replaced by `?`. A file name must never change the terminal state.

## 9. Safety rules

- S1. Nothing on disk changes before I confirm the plan.
- S2. vinegar never overwrites. It uses `O_EXCL`, `mkdir` and `RENAME_NOREPLACE`, with no fallback (section 7.2).
- S3. vinegar never unlinks user data. Deletes go to the trash. The exceptions are the source of a cross-file-system move or trash, after the full copy succeeded, and the info file of a failed trash.
- S4. No file name reaches the terminal without the sanitising rule (section 8.4).
- S5. Tests touch the file system only inside a temporary directory that they create and remove.
- S6. The editor gets the path as an argument, never inside the command text (section 7.7).

## 10. Technical constraints

| Constraint | Detail |
|---|---|
| Language | Odin |
| Odin version | The nixpkgs package, `dev-2026-11a` at lock time. `flake.lock` uses the same nixpkgs revision as `/etc/nixos`, so the compiler is already in the store. vinegar needs no TLS, so it does not need atui's `dev-2026-12` pin. |
| Odin packages | `core:sys/linux` (`renameat2`, `poll`, `rt_sigaction`, `ioctl`, `open`, `mkdir`, `getdents`, `fstatat`, `readlinkat`), `core:sys/posix` (`tcgetattr`, `tcsetattr`), `core:mem/virtual` (an arena for each buffer), `core:strings`, `core:unicode/utf8`, `core:time`, `core:testing` |
| C libraries | None, except libc, which Odin links by default (`core:sys/posix` uses it for termios) |
| Platform | Linux (NixOS), terminal alacritty |
| Packaging | A Nix derivation, added through Home Manager in `/etc/nixos/home/vinegar.nix` |

Gate D1, answered 2026-12-09 with Odin `dev-2026-11`: `core:sys/linux` has `renameat2` with `Rename_Flags` `.NOREPLACE` (`sys.odin`, line 3234), `poll`, `rt_sigaction`, `ioctl`, `TIOCGWINSZ` and `SIGWINCH`. It has no termios procedures. `core:sys/posix` has `tcgetattr` and `tcsetattr`. No raw system calls are needed.

Found in phase 1, same Odin version:

- On Linux, `CS8` is `0x30`, which is all the bits of `CSIZE`. Odin's `.CS8` flag is the single bit `0x20`, which is the value of `CS7`. Raw mode sets `posix.CSIZE` instead of `.CS8`.
- A failed bounds check calls `context.assertion_failure_proc`, like `assert`. The crash signal handlers are a second line of defence.

## 11. Risks

| Risk | Effect | Mitigation |
|---|---|---|
| A planner bug moves or trashes the wrong entry | Data loss | The planner is pure and has table tests (roadmap phase 3). The confirm screen lists every operation. Trash, `O_EXCL` and `RENAME_NOREPLACE` (rules S1 to S3). End-to-end tests run only in temporary directories. |
| The editor grows without limit | The project never ends | The fixed key set and the three-entry rule (section 6.7) |
| A crash leaves the terminal in raw mode | A broken terminal | Restore on exit, on signals and on assertion failure (section 8.3). `reset` as a manual fallback. |
| A file name contains escape sequences | The name changes the terminal, or hides itself | Rule S4, locked entries (section 4.3) |
| Another program changes a directory while I edit | The plan uses an old listing | Preflight (section 7.6) |
| Odin core packages change between dev releases | The build breaks after an update | `flake.lock` pins nixpkgs. I update on purpose and run `just check` and `just test`. |

## 12. Open questions

| # | Question | How to answer |
|---|---|---|
| Q1 | Is one column per character enough for my file names, or do I need a width table (CJK, emoji, combining marks)? | Answered 2026-12-14: yes. Of 386,449 names in my home, 1 is not ASCII, and it takes one column. None are wide, emoji, combining or zero-width. Gate D2: no width table. |
| Q2 | Is rule V7 (no changes inside a moved, copied or trashed directory) a problem in daily use? | Phase 6, gate D3 |
| Q3 | To replace nnn, do I need cd on quit (the shell goes to vinegar's last directory)? | Phase 6 |
| Q4 | Trash on other file systems: copy into the home trash (version 1), or `$topdir/.Trash-$uid` as the spec allows? | When a trash from a USB drive is too slow |
| Q5 | Which keys come after version 1? | `MISSED.md`, gate D3 |

## 13. References

- oil.nvim (the model): https://github.com/stevearc/oil.nvim
- viscosity, an oil-style file tree for vis (browse only on 2026-12-09): https://codeberg.org/iambird/viscosity
- vidir (moreutils): https://man.archlinux.org/man/vidir.1.en.txt
- edir: https://pypi.org/project/edir
- freedesktop.org Trash specification 1.0: https://specifications.freedesktop.org/trash/latest
- `renameat2` and `RENAME_NOREPLACE`: https://man7.org/linux/man-pages/man2/rename.2.html
- xterm control sequences (alternate screen, cursor shape, bracketed paste): https://invisible-island.net/xterm/ctlseqs/ctlseqs.html
- Vim words and motions: https://vimhelp.org/motion.txt.html
