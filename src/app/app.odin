package main

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "vinegar:editor"
import "vinegar:term"

Mode :: enum u8 {
	Normal,
	Command,
}

// The state of the program between two keys.
App :: struct {
	session:     Session,
	// One buffer for each directory that I opened, by its path (rule B4).
	buffers:     map[string]^editor.Buffer,
	current:     ^editor.Buffer,
	mode:        Mode,
	pending:     rune, // 'g' after a first g, else 0
	command:     strings.Builder, // the command line, without ':'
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
	strings.builder_destroy(&a.command)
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
	if !buffer_changed(b) {
		if err := list(&a.session, b); err != .NONE {
			say(a, "cannot read %s: %s", dir, errno_message(err))
		}
	}
	if focus != "" {
		for line, i in b.lines {
			if e := entry(&a.session, line.id); e != nil && e.path == focus {
				b.cursor = {i, 0}
				break
			}
		}
	}
}

/*
handle_key runs one key of the read-only key set of roadmap phase 1: `j k gg G`, `Enter` and `L`,
`-` and `H`, `g.`, `q`, `:`, `Ctrl-l`, and the commands `:q` and `:q!`. Other keys do nothing (spec 6, G5).
*/
handle_key :: proc(a: ^App, key: term.Key) -> Action {
	switch a.mode {
	case .Command:
		return command_key(a, key)
	case .Normal:
		a.message = ""
		return normal_key(a, key)
	}
	return nil
}

@(private = "file")
normal_key :: proc(a: ^App, key: term.Key) -> Action {
	b := a.current
	last := max(len(b.lines) - 1, 0)

	if a.pending == 'g' {
		a.pending = 0
		if key.kind == .Rune && key.r == 'g' {
			b.cursor = {0, 0}
		} else if key.kind == .Rune && key.r == '.' {
			toggle_hidden(a)
		}
		return nil
	}

	#partial switch key.kind {
	case .Enter:
		return open_entry(a)
	case .Ctrl:
		// Ctrl-l: each key draws a full frame, so the redraw needs nothing more.
	case .Rune:
		switch key.r {
		case 'j':
			b.cursor = {min(b.cursor[0] + 1, last), 0}
		case 'k':
			b.cursor = {max(b.cursor[0] - 1, 0), 0}
		case 'G':
			b.cursor = {last, 0}
		case 'g':
			a.pending = 'g'
		case '-', 'H':
			go_parent(a)
		case 'L':
			return open_entry(a)
		case 'q':
			// As :q, so a stray q never drops changes.
			return run_command(a, "q")
		case ':':
			a.mode = .Command
			strings.builder_reset(&a.command)
		}
	}
	return nil
}

@(private = "file")
command_key :: proc(a: ^App, key: term.Key) -> Action {
	#partial switch key.kind {
	case .Esc:
		a.mode = .Normal
	case .Enter:
		a.mode = .Normal
		return run_command(a, strings.to_string(a.command))
	case .Backspace:
		// As in vim, Backspace on an empty command line leaves it.
		if strings.builder_len(a.command) == 0 {
			a.mode = .Normal
		} else {
			text := strings.to_string(a.command)
			_, size := utf8.decode_last_rune_in_string(text)
			resize(&a.command.buf, len(text) - size)
		}
	case .Rune:
		strings.write_rune(&a.command, key.r)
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
	if buffer_changed(b) {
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
		if buffer_changed(b) {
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
	switch a.mode {
	case .Normal:
		f.status = strings.concatenate({"NORMAL  ", a.message}, allocator) if a.message != "" else "NORMAL"
	case .Command:
		f.status = strings.concatenate({":", strings.to_string(a.command)}, allocator)
		f.cursor_line = -1
		f.cursor_byte = len(f.status)
		f.cursor_shape = .Bar
	}
	return f
}
