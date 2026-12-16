package main

import "core:fmt"
import "core:strings"
import "vinegar:editor"
import "vinegar:term"

// The state of the program between two keys.
App :: struct {
	session:     Session,
	// One buffer for each directory that I opened, by its path (rule B4).
	buffers:     map[string]^editor.Buffer,
	current:     ^editor.Buffer,
	ed:          editor.State, // the mode, the pending keys, the command line
	message:     string, // shown after the mode. It points into message_buf.
	message_buf: [512]u8,
}

// What the main loop does after a key, besides the next frame.
Quit :: struct {}
Edit :: struct {
	path: string, // open this path in the editor (spec 7.7)
}
Action :: union {
	Quit,
	Edit,
}

app_destroy :: proc(a: ^App) {
	for _, b in a.buffers {
		editor.buffer_destroy(b)
		free(b)
	}
	delete(a.buffers)
	editor.state_destroy(&a.ed)
	session_destroy(&a.session)
	a^ = {}
}

/*
open_dir makes dir the current buffer. An unchanged buffer is read again each time I enter it,
a changed one is not (rule B4). With `focus`, the cursor goes to the line of that path, for
example the directory I came from with `-`.
*/
open_dir :: proc(a: ^App, dir: string, focus := "") {
	b := a.buffers[dir]
	if b == nil {
		b = new(editor.Buffer)
		b.dir = strings.clone(dir)
		a.buffers[b.dir] = b
	}
	a.current = b
	if !editor.changed(b) {
		if err := list(&a.session, b); err != .NONE {
			say(a, "cannot read %s: %s", dir, errno_message(err))
		}
	}
	if focus != "" {
		for line, i in b.lines {
			if e := entry(&a.session, line.id); e != nil && e.path == focus {
				editor.set_cursor(b, i, 0)
				break
			}
		}
	}
}

/*
handle_key runs one key. The editor runs the keys of spec 6 on the current buffer. The app runs
what needs the disk or the session: open an entry, go to the parent, g., the commands.
*/
handle_key :: proc(a: ^App, key: term.Key) -> Action {
	if a.ed.mode == .Normal {
		a.message = ""
	}
	request := editor.handle_key(&a.ed, a.current, key)
	if a.ed.message != "" {
		say(a, "%s", a.ed.message)
		a.ed.message = ""
	}
	switch r in request {
	case editor.Open:
		return open_entry(a)
	case editor.Parent:
		go_parent(a)
	case editor.Toggle_Hidden:
		toggle_hidden(a)
	case editor.Run:
		return run_command(a, r.command)
	}
	return nil
}

@(private = "file")
run_command :: proc(a: ^App, command: string) -> Action {
	switch command {
	case "":
		return nil
	case "q":
		if n := changed_count(a); n > 0 {
			say(a, "%d %s changed: :w or :q!", n, "buffer" if n == 1 else "buffers")
			return nil
		}
		return Quit{}
	case "q!":
		return Quit{}
	case "e!":
		// Drop the changes of this buffer and read it again. The undo history goes too.
		b := a.current
		if err := list(&a.session, b); err != .NONE {
			say(a, "cannot read %s: %s", b.dir, errno_message(err))
		}
		return nil
	case "w", "wq":
		// The planner comes in roadmap phase 3.
		say(a, "not implemented yet")
		return nil
	}
	say(a, "not a command: %s", command)
	return nil
}

@(private = "file")
open_entry :: proc(a: ^App) -> Action {
	b := a.current
	if len(b.lines) == 0 {
		return nil
	}
	line := b.lines[b.cursor[0]]
	if line.id == 0 {
		say(a, "write first")
		return nil
	}
	e := entry(&a.session, line.id)
	switch {
	case e.kind == .Dir || (e.kind == .Symlink && e.target_is_dir):
		open_dir(a, e.path)
	case e.kind == .File || e.kind == .Symlink:
		// A broken symlink counts as a file (spec 7.1).
		return Edit{path = e.path}
	case:
		say(a, "not a file or a directory")
	}
	return nil
}

@(private = "file")
go_parent :: proc(a: ^App) {
	dir := a.current.dir
	if dir == "/" {
		return
	}
	slash := strings.last_index_byte(dir, '/')
	parent := dir[:slash] if slash > 0 else "/"
	// `dir` stays valid: a buffer keeps its path for the whole session.
	open_dir(a, parent, focus = dir)
}

// g. (rule B3): refused while the buffer is changed, because the hidden lines are not in it.
@(private = "file")
toggle_hidden :: proc(a: ^App) {
	b := a.current
	if editor.changed(b) {
		say(a, "write or undo first")
		return
	}
	b.show_hidden = !b.show_hidden
	if err := list(&a.session, b); err != .NONE {
		say(a, "cannot read %s: %s", b.dir, errno_message(err))
	}
}

changed_count :: proc(a: ^App) -> int {
	n := 0
	for _, b in a.buffers {
		if editor.changed(b) {
			n += 1
		}
	}
	return n
}

say :: proc(a: ^App, format: string, args: ..any) {
	a.message = fmt.bprintf(a.message_buf[:], format, ..args)
}

/*
app_frame describes the screen for `height` rows of lines (spec 8.1). It allocates with
`allocator`, for one frame.
*/
app_frame :: proc(a: ^App, height: int, allocator := context.temp_allocator) -> term.Frame {
	b := a.current
	rows, top := view(&a.session, b, height, allocator)
	b.top = top
	f := term.Frame {
		title       = title(&a.session, b, allocator),
		rows        = rows,
		cursor_line = b.cursor[0] - top,
		cursor_byte = b.cursor[1],
	}
	if n := changed_count(a); n > 0 {
		f.status_right = fmt.aprintf("%d %s changed", n, "buffer" if n == 1 else "buffers", allocator = allocator)
	}
	switch a.ed.mode {
	case .Normal:
		f.status = strings.concatenate({"NORMAL  ", a.message}, allocator) if a.message != "" else "NORMAL"
	case .Insert:
		f.status = "INSERT"
		f.cursor_shape = .Bar
	case .Command:
		f.status = strings.concatenate({":", strings.to_string(a.ed.command)}, allocator)
		f.cursor_line = -1
		f.cursor_byte = len(f.status)
		f.cursor_shape = .Bar
	}
	return f
}
