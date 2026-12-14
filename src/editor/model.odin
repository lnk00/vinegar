package editor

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
	cursor:      [2]int,        // line, byte column
	top:         int,           // the first visible line
	// The lines, `listed` and their text. Freed each time the directory is read again.
	arena:       virtual.Arena,
}

buffer_destroy :: proc(b: ^Buffer) {
	virtual.arena_destroy(&b.arena)
	delete(b.dir)
	b^ = {}
}
