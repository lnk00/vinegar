package editor

import "base:runtime"
import "core:mem/virtual"

// The model of spec 4.1 and 4.2. app, editor and plan share these types.

Entry_Id :: distinct u32 // 0 = a new line

Kind :: enum u8 {
	File,
	Dir,
	Symlink,
	Other,
}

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

Buffer :: struct {
	dir:         string,        // absolute path of the directory
	lines:       [dynamic]Line,
	listed:      []Line,        // the lines as read from disk
	show_hidden: bool,
	cursor:      [2]int,        // line, byte column. The column is on the first byte of a character.
	// The column that j and k keep, in characters, as vim's curswant. END_OF_LINE after $.
	want:        int,
	top:         int,           // the first visible line
	// The lines, `listed`, their text and the undo history. Freed each time the directory is
	// read again (buffer_clear). Text is never changed in place: an edit makes a new string, so
	// a step can share the text of its lines.
	arena:       virtual.Arena,
	undo, redo:  [dynamic]Step, // spec 6.7. The last step is the newest.
	// The step of the command or insert session that runs now. The first edit sets it.
	step:        Step,
	in_step:     bool,
}

// One undo step (spec 6.7): a copy of the lines, and the cursor where the change started.
Step :: struct {
	lines:  []Line,
	cursor: [2]int,
}

// The `want` of $: j and k go to the end of each line.
END_OF_LINE :: max(int)

/*
buffer_clear drops the lines, the listing and the undo history of b, and frees their memory.
The app calls it before it reads the directory again.
*/
buffer_clear :: proc(b: ^Buffer) {
	virtual.arena_free_all(&b.arena)
	b.lines, b.listed = nil, nil
	b.undo, b.redo = nil, nil
	b.step, b.in_step = {}, false
}

// buffer_allocator allocates in the arena of b: the memory lives until the next buffer_clear.
buffer_allocator :: proc(b: ^Buffer) -> runtime.Allocator {
	return virtual.arena_allocator(&b.arena)
}

buffer_destroy :: proc(b: ^Buffer) {
	virtual.arena_destroy(&b.arena)
	delete(b.dir)
	b^ = {}
}

// A buffer is changed when its lines differ from the lines read from disk (spec 4.2).
changed :: proc(b: ^Buffer) -> bool {
	if len(b.lines) != len(b.listed) {
		return true
	}
	for line, i in b.lines {
		if line != b.listed[i] {
			return true
		}
	}
	return false
}

// ignored is true for the text of a line that the planner ignores: empty or only spaces (spec 5.1).
ignored :: proc(text: string) -> bool {
	for i in 0 ..< len(text) {
		if text[i] != ' ' {
			return false
		}
	}
	return true
}

/*
set_cursor puts the cursor on `line` at byte `col`, and j and k keep its column. Both are
clamped to the buffer: col goes to the start of its character, and stays on the last character
of a line that is not empty.
*/
set_cursor :: proc(b: ^Buffer, line, col: int) {
	if len(b.lines) == 0 {
		b.cursor, b.want = {0, 0}, 0
		return
	}
	l := clamp(line, 0, len(b.lines) - 1)
	text := b.lines[l].text
	c := char_start(text, clamp(col, 0, max(len(text) - 1, 0)))
	b.cursor = {l, c}
	b.want = char_col(text, c)
}
