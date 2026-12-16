package editor

import "core:slice"

/*
Undo and redo by snapshots (spec 6.7). Each buffer has its own history. One step is one
normal-mode command that changes the buffer, or one insert session, from the key that starts
insert mode to Esc. A step stores a copy of all the lines: directories are small. The copy shares
the text of the lines, because an edit never changes a text in place.

Each edit calls begin_change first. The first edit of a command or an insert session saves the
lines and the cursor. end_change turns them into an undo step when the command or the session
ends. As in vim, a session that changed nothing makes no step, and a session that changed a line
and then changed it back makes one.
*/

@(private)
begin_change :: proc(b: ^Buffer) {
	if b.in_step {
		return
	}
	b.step = {
		lines  = slice.clone(b.lines[:], buffer_allocator(b)),
		cursor = b.cursor,
	}
	b.in_step = true
}

/*
end_change ends the command or the insert session that runs now. Its change becomes the newest
undo step, and the redo steps are dropped, as in vim.
*/
@(private)
end_change :: proc(b: ^Buffer) {
	if !b.in_step {
		return
	}
	push(b, &b.undo, b.step)
	clear(&b.redo)
	b.step, b.in_step = {}, false
}

/*
undo goes back one step. It returns false when there is no step to undo.

As vim after u of an insert session, the cursor goes back to where the change started: the same
line and column, clamped to the line. tests/vim/insert.txt checks this against vim 9.2.
*/
undo :: proc(b: ^Buffer) -> bool {
	return undo_redo(b, &b.undo, &b.redo)
}

// redo goes forward one step. It returns false when there is no step to redo. The cursor goes
// where the change started, as after undo.
redo :: proc(b: ^Buffer) -> bool {
	return undo_redo(b, &b.redo, &b.undo)
}

@(private = "file")
undo_redo :: proc(b: ^Buffer, from, to: ^[dynamic]Step) -> bool {
	if len(from) == 0 {
		// As vim: j and k keep the column of the cursor after u and Ctrl-r, even when there is
		// nothing to undo or redo. The column of $ is gone.
		set_cursor(b, b.cursor[0], b.cursor[1])
		return false
	}
	step := pop(from)
	push(b, to, Step{lines = slice.clone(b.lines[:], buffer_allocator(b)), cursor = step.cursor})
	clear(&b.lines)
	append(&b.lines, ..step.lines)
	set_cursor(b, step.cursor[0], step.cursor[1])
	return true
}

// push appends a step to the undo or the redo list. The list lives in the arena of b, with the
// steps.
@(private = "file")
push :: proc(b: ^Buffer, steps: ^[dynamic]Step, step: Step) {
	if steps.allocator.procedure == nil {
		steps.allocator = buffer_allocator(b)
	}
	append(steps, step)
}
