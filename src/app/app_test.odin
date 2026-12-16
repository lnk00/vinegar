// The keys of roadmap phases 1 and 2 (spec 6.2, 6.6), rules B3 and B4, and the frame of the
// app. The tests drive handle_key with key strings, decoded by term.decode as the input loop does.
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import "core:testing"
import "vinegar:editor"
import "vinegar:term"

// press runs each key of `keys` and returns the last action that is not nil.
@(private = "file")
press :: proc(a: ^App, keys: string) -> (action: Action) {
	buf := transmute([]u8)keys
	for len(buf) > 0 {
		key, size := term.decode(buf, true)
		buf = buf[size:]
		if result := handle_key(a, key); result != nil {
			action = result
		}
	}
	return
}

@(private = "file")
cursor_text :: proc(a: ^App) -> string {
	b := a.current
	return b.lines[b.cursor[0]].text if b.cursor[0] < len(b.lines) else ""
}

@(private = "file")
goto_text :: proc(t: ^testing.T, a: ^App, text: string, loc := #caller_location) -> bool {
	for line, i in a.current.lines {
		if line.text == text {
			a.current.cursor = {i, 0}
			return true
		}
	}
	return testing.expectf(t, false, "no line %q", text, loc = loc)
}

@(private = "file")
app_on_tree :: proc(t: ^testing.T) -> (a: ^App, dir: string, ok: bool) {
	dir, ok = make_tree(t)
	if !ok {
		return
	}
	a = new(App)
	open_dir(a, dir)
	return a, dir, true
}

@(private = "file")
app_done :: proc(a: ^App, dir: string) {
	app_destroy(a)
	free(a)
	os.remove_all(dir)
	delete(dir)
	free_all(context.temp_allocator)
}

@(test)
keys_move :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)
	last := len(a.current.lines) - 1

	testing.expect_value(t, a.current.cursor[0], 0)
	press(a, "jjj")
	testing.expect_value(t, a.current.cursor[0], 3)
	press(a, "k")
	testing.expect_value(t, a.current.cursor[0], 2)
	press(a, "G")
	testing.expect_value(t, a.current.cursor[0], last)
	press(a, "j")
	testing.expect_value(t, a.current.cursor[0], last) // no line after the last one
	press(a, "gg")
	testing.expect_value(t, a.current.cursor[0], 0)
	press(a, "k")
	testing.expect_value(t, a.current.cursor[0], 0)

	// g and another key: nothing, and the g is gone.
	press(a, "jgxg")
	testing.expect_value(t, a.current.cursor[0], 1)
	testing.expect_value(t, a.ed.pending, 'g')
	press(a, "g")
	testing.expect_value(t, a.current.cursor[0], 0)

	// Keys outside the key set do nothing (G5): an arrow, Alt-j, x, a paste.
	press(a, "j\x1b[B\x1bjx\x1b[200~jjj\x1b[201~")
	testing.expect_value(t, a.current.cursor[0], 1)
}

// The column of the cursor reaches the frame. A new listing puts the cursor on column 0, and j
// and k keep column 0 after it: the column that $ set is gone. g. reads the directory again
// with no line to focus, so only the listing can reset the column.
@(test)
keys_column :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	if !goto_text(t, a, "a.txt") {
		return
	}
	press(a, "$")
	testing.expect_value(t, a.current.cursor[1], 4)
	f := app_frame(a, 20)
	testing.expect_value(t, f.cursor_byte, 4)
	press(a, "b")
	testing.expect_value(t, app_frame(a, 20).cursor_byte, 2)

	press(a, "$g.")
	testing.expect_value(t, cursor_text(a), "a.txt")
	testing.expect_value(t, a.current.cursor[1], 0)
	press(a, "j")
	testing.expect_value(t, cursor_text(a), "B.txt")
	testing.expect_value(t, a.current.cursor[1], 0)
	press(a, "g.")

	press(a, "$")
	if !goto_text(t, a, "b-dir/") {
		return
	}
	press(a, "\r-")
	testing.expect_value(t, cursor_text(a), "b-dir/")
	testing.expect_value(t, a.current.cursor[1], 0)
	press(a, "j")
	testing.expect_value(t, a.current.cursor[1], 0)
}

@(test)
keys_enter_and_parent :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	// Enter on a directory opens its buffer. - goes back, with the cursor on it.
	if !goto_text(t, a, "b-dir/") {
		return
	}
	testing.expect_value(t, press(a, "\r"), nil)
	testing.expect_value(t, a.current.dir, join_path(dir, "b-dir", context.temp_allocator))
	press(a, "-")
	testing.expect_value(t, a.current.dir, dir)
	testing.expect_value(t, cursor_text(a), "b-dir/")

	// A symlink to a directory opens at its own path: the link is not resolved.
	if !goto_text(t, a, "link-to-dir/") {
		return
	}
	press(a, "\r")
	testing.expect_value(t, a.current.dir, join_path(dir, "link-to-dir", context.temp_allocator))
	press(a, "-")
	testing.expect_value(t, cursor_text(a), "link-to-dir/")

	// Files open in the editor: a file, a symlink to a file, a broken symlink.
	for name in ([]string{"a.txt", "link-to-file", "broken"}) {
		if !goto_text(t, a, name) {
			return
		}
		action := press(a, "\r")
		edit, is_edit := action.(Edit)
		testing.expectf(t, is_edit && edit.path == join_path(dir, name, context.temp_allocator), "%s: %v", name, action)
	}

	// Not a file or a directory.
	if !goto_text(t, a, "pipe") {
		return
	}
	testing.expect_value(t, press(a, "\r"), nil)
	testing.expect_value(t, a.message, "not a file or a directory")

	// A new line (id 0) cannot be opened.
	append(&a.current.lines, editor.Line{id = 0, text = "new.txt"})
	a.current.cursor = {len(a.current.lines) - 1, 0}
	testing.expect_value(t, press(a, "\r"), nil)
	testing.expect_value(t, a.message, "write first")
	pop(&a.current.lines)

	// - at the root stays at the root.
	open_dir(a, "/")
	press(a, "-")
	testing.expect_value(t, a.current.dir, "/")
}

@(test)
keys_hidden :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	if !goto_text(t, a, "c.txt") {
		return
	}
	count := len(a.current.lines)
	press(a, "g.")
	testing.expect(t, a.current.show_hidden, "g. shows hidden names")
	testing.expect_value(t, len(a.current.lines), count + 2)
	testing.expect_value(t, cursor_text(a), "c.txt") // the cursor stays on its entry
	press(a, "g.")
	testing.expect_value(t, len(a.current.lines), count)

	// B3: refused while the buffer is changed.
	a.current.lines[0].text = "renamed"
	press(a, "g.")
	testing.expect(t, !a.current.show_hidden, "g. is refused on a changed buffer")
	testing.expect_value(t, a.message, "write or undo first")
}

@(test)
buffers_rule_b4 :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	// An unchanged buffer is read again each time I enter it.
	if !goto_text(t, a, "b-dir/") {
		return
	}
	press(a, "\r")
	testing.expect_value(t, len(a.current.lines), 0)
	press(a, "-")
	touch(t, join_path(dir, "b-dir/new.txt", context.temp_allocator))
	press(a, "\r")
	expect_texts(t, texts(a.current), {"new.txt"})

	// A changed buffer is not, and it keeps its changes.
	a.current.lines[0].text = "renamed.txt"
	press(a, "-")
	touch(t, join_path(dir, "b-dir/other.txt", context.temp_allocator))
	press(a, "\r")
	expect_texts(t, texts(a.current), {"renamed.txt"})
	testing.expect_value(t, changed_count(a), 1)
}

@(test)
keys_commands :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	_, is_quit := press(a, "q").(Quit)
	testing.expect(t, is_quit, "q quits")
	_, is_quit = press(a, ":q\r").(Quit)
	testing.expect(t, is_quit, ":q quits")
	_, is_quit = press(a, ":q!\r").(Quit)
	testing.expect(t, is_quit, ":q! quits")

	testing.expect_value(t, press(a, ":x\r"), nil)
	testing.expect_value(t, a.message, "not a command: x")
	testing.expect_value(t, a.ed.mode, editor.Mode.Normal)

	// Esc leaves the command line, Backspace edits it and leaves it when it is empty.
	testing.expect_value(t, press(a, ":q\x1b"), nil)
	testing.expect_value(t, a.ed.mode, editor.Mode.Normal)
	press(a, ":qx\x7f")
	testing.expect_value(t, strings.to_string(a.ed.command), "q")
	press(a, "\x7f\x7f")
	testing.expect_value(t, a.ed.mode, editor.Mode.Normal)
	press(a, ":é\x7f")
	testing.expect_value(t, strings.to_string(a.ed.command), "")
	press(a, "\x1b")

	// Keys typed on the command line do not move the cursor.
	press(a, ":jjj\x1b")
	testing.expect_value(t, a.current.cursor[0], 0)

	// :q is refused while a buffer is changed. :q! is not.
	a.current.lines[0].text = "renamed"
	testing.expect_value(t, press(a, ":q\r"), nil)
	testing.expect_value(t, a.message, "1 buffer changed: :w or :q!")
	testing.expect_value(t, press(a, "q"), nil)
	testing.expect_value(t, a.message, "1 buffer changed: :w or :q!")
	_, is_quit = press(a, ":q!\r").(Quit)
	testing.expect(t, is_quit, ":q! quits with changes")
}

@(test)
app_frame_status :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	f := app_frame(a, 10)
	testing.expect_value(t, f.status, "NORMAL")
	testing.expect_value(t, f.cursor_shape, term.Cursor_Shape.Block)
	testing.expect_value(t, f.status_right, "")

	press(a, ":q!")
	f = app_frame(a, 10)
	testing.expect_value(t, f.status, ":q!")
	testing.expect_value(t, f.cursor_line, -1)
	testing.expect_value(t, f.cursor_byte, 3)
	testing.expect_value(t, f.cursor_shape, term.Cursor_Shape.Bar)
	press(a, "\x1b")

	press(a, ":nope\r")
	f = app_frame(a, 10)
	testing.expect_value(t, f.status, "NORMAL  not a command: nope")
	// The message stays until the next key.
	press(a, "j")
	f = app_frame(a, 10)
	testing.expect_value(t, f.status, "NORMAL")

	a.current.lines[0].text = "renamed"
	f = app_frame(a, 10)
	testing.expect_value(t, f.status_right, "1 buffer changed")
	testing.expect(t, strings.has_suffix(f.title, " [+]"), "the title has [+]")
}

@(test)
absolute_paths :: proc(t: ^testing.T) {
	Case :: struct {
		path, cwd, want: string,
	}
	cases := [?]Case {
		{".", "/a/b", "/a/b"},
		{"x", "/a", "/a/x"},
		{"../c", "/a/b", "/a/c"},
		{"/z/./y/", "/a", "/z/y"},
		{"..", "/", "/"},
		{"~", "/a", "/a/~"}, // the shell expands ~, not vinegar
	}
	for c in cases {
		got := absolute(c.path, c.cwd)
		testing.expectf(t, got == c.want, "absolute(%q, %q) = %q, want %q", c.path, c.cwd, got, c.want)
		delete(got)
	}
	free_all(context.temp_allocator)
}

// - from a directory whose parent has no buffer yet: the cursor goes on the directory I left.
@(test)
keys_parent_focus :: proc(t: ^testing.T) {
	dir, ok := make_tree(t)
	if !ok {
		return
	}
	a := new(App)
	defer app_done(a, dir)

	open_dir(a, join_path(dir, "link-to-dir", context.temp_allocator))
	press(a, "-")
	testing.expect_value(t, a.current.dir, dir)
	testing.expect_value(t, cursor_text(a), "link-to-dir/")

	// Also when the parent buffer exists and its cursor is on another line.
	a.current.cursor = {0, 0}
	open_dir(a, join_path(dir, "b-dir", context.temp_allocator))
	press(a, "-")
	testing.expect_value(t, cursor_text(a), "b-dir/")
}

// H and L do what - and Enter do (spec 6.2).
@(test)
keys_h_and_l :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	if !goto_text(t, a, "b-dir/") {
		return
	}
	testing.expect_value(t, press(a, "L"), nil)
	testing.expect_value(t, a.current.dir, join_path(dir, "b-dir", context.temp_allocator))
	press(a, "H")
	testing.expect_value(t, a.current.dir, dir)
	testing.expect_value(t, cursor_text(a), "b-dir/")

	if !goto_text(t, a, "a.txt") {
		return
	}
	edit, is_edit := press(a, "L").(Edit)
	testing.expect(t, is_edit && edit.path == join_path(dir, "a.txt", context.temp_allocator), "L on a file opens the editor")

	// On the command line they are text.
	press(a, ":HL")
	testing.expect_value(t, strings.to_string(a.ed.command), "HL")
	testing.expect_value(t, a.current.dir, dir)
	press(a, "\x1b")
}

// Insert mode in the frame (spec 8.1, 8.2): the mode on the status row, a bar cursor that can be
// on the end of the line, [+] in the title while the buffer is changed. u takes [+] away.
@(test)
keys_insert_frame :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	if !goto_text(t, a, "a.txt") {
		return
	}
	line := a.current.cursor[0]
	press(a, "A")
	f := app_frame(a, 30)
	testing.expect_value(t, f.status, "INSERT")
	testing.expect_value(t, f.cursor_shape, term.Cursor_Shape.Bar)
	testing.expect_value(t, f.cursor_byte, len("a.txt"))
	testing.expect(t, !strings.has_suffix(f.title, " [+]"), "no change yet")

	press(a, "x")
	f = app_frame(a, 30)
	testing.expect_value(t, f.rows[line - f.top].text, "a.txtx")
	testing.expect_value(t, f.cursor_byte, len("a.txtx"))
	testing.expect(t, strings.has_suffix(f.title, " [+]"), "the title has [+]")
	testing.expect_value(t, f.status_right, "1 buffer changed")

	press(a, "\x1b")
	f = app_frame(a, 30)
	testing.expect_value(t, f.status, "NORMAL")
	testing.expect_value(t, f.cursor_shape, term.Cursor_Shape.Block)
	testing.expect_value(t, f.cursor_byte, len("a.txt"))

	press(a, "u")
	f = app_frame(a, 30)
	testing.expect_value(t, f.rows[line - f.top].text, "a.txt")
	testing.expect(t, !strings.has_suffix(f.title, " [+]"), "u takes [+] away")
	testing.expect_value(t, f.status_right, "")
	press(a, "u")
	testing.expect_value(t, app_frame(a, 30).status, "NORMAL  already at oldest change")
	press(a, "\x12")
	testing.expect_value(t, a.current.lines[line].text, "a.txtx")
	press(a, "\x12")
	testing.expect_value(t, a.message, "already at newest change")
	// The message goes with the next key.
	press(a, "i")
	testing.expect_value(t, app_frame(a, 30).status, "INSERT")
	press(a, "\x1b")
}

// :w and :wq wait for the planner (roadmap phase 3). :e! drops the changes of the current buffer
// and its undo history, and reads the directory again.
@(test)
commands_write_and_reload :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	if !goto_text(t, a, "c.txt") {
		return
	}
	listed := slice.clone(a.current.lines[:], context.temp_allocator)
	press(a, "onew.txt")
	press(a, "\x1b")
	press(a, "kIold-")
	press(a, "\x1b")
	testing.expect_value(t, cursor_text(a), "old-c.txt")

	testing.expect_value(t, press(a, ":w\r"), nil)
	testing.expect_value(t, a.message, "not implemented yet")
	testing.expect_value(t, press(a, ":wq\r"), nil)
	testing.expect_value(t, a.message, "not implemented yet")
	testing.expect_value(t, changed_count(a), 1)

	// A new file on disk shows after :e!, and the cursor stays on its entry.
	touch(t, join_path(dir, "c2.txt", context.temp_allocator))
	press(a, ":e!\r")
	testing.expect_value(t, changed_count(a), 0)
	testing.expect_value(t, cursor_text(a), "c.txt")
	testing.expect_value(t, len(a.current.lines), len(listed) + 1)
	press(a, "u")
	testing.expect_value(t, a.message, "already at oldest change")
}

// A changed buffer keeps its undo history when I leave it (rule B4). An unchanged buffer is read
// again when I enter it, and that drops its history: here the redo step of a change that u took
// back.
@(test)
undo_and_rule_b4 :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)

	if !goto_text(t, a, "b-dir/") {
		return
	}
	press(a, "Onew")
	press(a, "\x1b")
	press(a, "j\r-")
	testing.expect_value(t, cursor_text(a), "b-dir/")
	testing.expect_value(t, a.current.lines[a.current.cursor[0] - 1].text, "new")
	testing.expect_value(t, changed_count(a), 1)
	press(a, "u")
	testing.expect_value(t, changed_count(a), 0)
	testing.expect_value(t, cursor_text(a), "b-dir/")

	press(a, "\r-")
	testing.expect_value(t, cursor_text(a), "b-dir/")
	press(a, "\x12")
	testing.expect_value(t, a.message, "already at newest change")
	testing.expect_value(t, changed_count(a), 0)
}

// The exit test of roadmap phase 2, in short: random keys on a real tree, then :q!. Nothing on
// disk changed, because nothing in the editor writes to it.
@(test)
editing_leaves_disk_alone :: proc(t: ^testing.T) {
	a, dir, ok := app_on_tree(t)
	if !ok {
		return
	}
	defer app_done(a, dir)
	before := tree_listing(dir)

	state := rand.create(20261216)
	context.random_generator = rand.default_random_generator(&state)
	keys := []string{"h", "l", "w", "b", "e", "0", "$", "j", "k", "gg", "G", "u", "\x12", "i", "a", "A", "o", "O", "x", "Y", "/", "\r", "\r", "-", "\x7f", "\x17", "\x15", "\x1b", "\x1b", "\x1b[200~p\nq\x1b[201~", "g.", ":e!\r", ":e!\r"}
	reads := 0
	for _ in 0 ..< 3000 {
		key := rand.choice(keys)
		// - stays inside the tree (rule S5).
		if key == "-" && a.current.dir == dir {
			continue
		}
		// :e! reads the current directory again, and g. when the buffer is not changed.
		if a.ed.mode == .Normal && (key == ":e!\r" || (key == "g." && !editor.changed(a.current))) {
			reads += 1
		}
		press(a, key)
	}
	testing.expectf(t, reads >= 20 && len(a.buffers) > 1, "the keys read %d directories, %d buffers", reads, len(a.buffers))
	testing.expect(t, changed_count(a) > 0, "the keys changed a buffer")
	press(a, "\x1b")
	_, is_quit := press(a, ":q!\r").(Quit)
	testing.expect(t, is_quit, ":q! quits")
	after := tree_listing(dir)
	testing.expectf(t, after == before, "the disk changed:\n%q\nwant\n%q", after, before)
}

// tree_listing is `ls -laR` in short: each path under dir with its kind, size and modification
// time, sorted.
@(private = "file")
tree_listing :: proc(dir: string) -> string {
	paths := make([dynamic]string, context.temp_allocator)
	walk :: proc(paths: ^[dynamic]string, dir: string) {
		entries, err := read_dir(dir, context.temp_allocator)
		if err != .NONE {
			append(paths, fmt.tprintf("%s: error %v", dir, err))
			return
		}
		for d in entries {
			path := join_path(dir, d.name, context.temp_allocator)
			st: linux.Stat
			linux.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st)
			append(paths, fmt.tprintf("%s %v %d %d.%d", path, d.kind, st.size, st.mtime.time_sec, st.mtime.time_nsec))
			if d.kind == .Dir {
				walk(paths, path)
			}
		}
	}
	walk(&paths, dir)
	slice.sort(paths[:])
	return strings.join(paths[:], "\n", context.temp_allocator)
}
