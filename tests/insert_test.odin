// Insert mode (spec 6.4), undo and redo (spec 6.7). The tests drive editor.handle_key with keys
// in vim's notation, so that Esc and the next key never read as one Alt key.
package tests

import "core:fmt"
import "core:math/rand"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "vinegar:editor"
import "vinegar:term"

// The table of tests/vim/insert.vim, on the lines of tests/vim/lines.txt. It is what vim 9.2 does.
@(private = "file")
VIM_LINES :: #load("vim/lines.txt", string)
@(private = "file")
VIM_INSERT :: #load("vim/insert.txt", string)

// A buffer with these lines, ids 1 to n, as if read from disk.
@(private = "file")
buffer_of :: proc(texts: []string) -> editor.Buffer {
	b: editor.Buffer
	b.lines = make([dynamic]editor.Line, 0, len(texts))
	for text, i in texts {
		append(&b.lines, editor.Line{id = editor.Entry_Id(i + 1), text = text})
	}
	b.listed = slice.clone(b.lines[:])
	return b
}

// buffer_free frees the lines of buffer_of, and the arena where the editor put the new text and
// the undo steps.
@(private = "file")
buffer_free :: proc(b: ^editor.Buffer) {
	delete(b.lines)
	delete(b.listed)
	virtual.arena_destroy(&b.arena)
}

/*
keys_of turns vim's key notation into keys: <Esc> <CR> <BS> <C-x> <Space> <Up> <Tab> <Paste:text>,
and other characters as they are. A space separates two commands of the vim table: it is not a
key. The keys live in the temp allocator.
*/
@(private = "file")
keys_of :: proc(notation: string) -> []term.Key {
	keys := make([dynamic]term.Key, context.temp_allocator)
	for i := 0; i < len(notation); {
		if notation[i] == ' ' {
			i += 1
			continue
		}
		if notation[i] == '<' {
			end := strings.index_byte(notation[i:], '>')
			assert(end > 0, "a < without >")
			name := notation[i + 1:][:end - 1]
			switch {
			case name == "Esc":
				append(&keys, term.Key{kind = .Esc})
			case name == "CR":
				append(&keys, term.Key{kind = .Enter})
			case name == "BS":
				append(&keys, term.Key{kind = .Backspace})
			case name == "Space":
				append(&keys, term.Key{kind = .Rune, r = ' '})
			case name == "Tab":
				append(&keys, term.Key{kind = .Ctrl, r = 'i'})
			case name == "Up":
				append(&keys, term.Key{kind = .Unknown})
			case strings.has_prefix(name, "C-") && len(name) == 3:
				append(&keys, term.Key{kind = .Ctrl, r = rune(name[2])})
			case strings.has_prefix(name, "Paste:"):
				append(&keys, term.Key{kind = .Paste, text = name[len("Paste:"):]})
			case:
				panic(fmt.tprintf("unknown key <%s>", name))
			}
			i += end + 1
			continue
		}
		r, size := utf8.decode_rune_in_string(notation[i:])
		append(&keys, term.Key{kind = .Rune, r = r})
		i += size
	}
	return keys[:]
}

// type_keys runs the keys of `notation` and returns the last request that is not nil.
@(private = "file")
type_keys :: proc(s: ^editor.State, b: ^editor.Buffer, notation: string) -> (request: editor.Request) {
	for key in keys_of(notation) {
		if r := editor.handle_key(s, b, key); r != nil {
			request = r
		}
	}
	return
}

@(private = "file")
texts_of :: proc(b: ^editor.Buffer) -> []string {
	out := make([]string, len(b.lines), context.temp_allocator)
	for line, i in b.lines {
		out[i] = line.text
	}
	return out
}

// Each row of the vim table: the same start and keys give the same lines, cursor and column for
// j and k as in vim.
@(test)
insert_matches_vim :: proc(t: ^testing.T) {
	orig := strings.split(strings.trim_suffix(VIM_LINES, "\n"), "\n")
	defer delete(orig)
	s: editor.State
	defer editor.state_destroy(&s)

	table := VIM_INSERT
	rows, failures := 0, 0
	for row in strings.split_lines_iterator(&table) {
		if row == "" || strings.has_prefix(row, "#") {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) >= 4, "bad row %q", row) {
			return
		}
		start := numbers(t, fields[0], 2, row)
		end := numbers(t, fields[2], 3, row)
		kept := numbers(t, fields[3], 2, row)
		if start == nil || end == nil || kept == nil {
			return
		}
		want := make([dynamic]string, context.temp_allocator)
		append(&want, ..orig[:kept[0]])
		append(&want, ..fields[4:])
		append(&want, ..orig[len(orig) - kept[1]:])
		want_col := editor.END_OF_LINE if end[2] == -1 else end[2]
		rows += 1

		b := buffer_of(orig)
		editor.set_cursor(&b, start[0], start[1])
		testing.expectf(t, b.cursor == {start[0], start[1]}, "row %q: the start is not a character", row)
		s.mode = .Normal
		type_keys(&s, &b, fields[1])
		got := texts_of(&b)
		if !slice.equal(got, want[:]) || b.cursor != {end[0], end[1]} || b.want != want_col || s.mode != .Normal {
			failures += 1
			if failures <= 20 {
				testing.expectf(t, false, "%q from %v:\n  lines  %q\n  vim    %q\n  cursor %v want %d mode %v, vim %v want %d", fields[1], start[:], got, want[:], b.cursor, b.want, s.mode, end[:2], want_col)
			}
		}
		buffer_free(&b)
		free_all(context.temp_allocator)
	}
	testing.expectf(t, failures == 0, "%d of %d rows differ from vim", failures, rows)
	// A table that did not load proves nothing.
	testing.expectf(t, rows > 2500, "only %d rows", rows)
}

// numbers parses n numbers separated by spaces. It returns nil on a bad field.
@(private = "file")
numbers :: proc(t: ^testing.T, field: string, n: int, row: string) -> []int {
	parts := strings.fields(field, context.temp_allocator)
	if !testing.expectf(t, len(parts) == n, "bad field %q in row %q", field, row) {
		return nil
	}
	out := make([]int, n, context.temp_allocator)
	for p, i in parts {
		ok: bool
		out[i], ok = strconv.parse_int(p, 10)
		if !testing.expectf(t, ok, "bad number %q in row %q", p, row) {
			return nil
		}
	}
	return out
}

// A line as text and id, for the tables of this file.
@(private = "file")
L :: struct {
	text: string,
	id:   editor.Entry_Id,
}

@(private = "file")
expect_lines :: proc(t: ^testing.T, b: ^editor.Buffer, want: []L, what: string, loc := #caller_location) -> bool {
	ok := len(b.lines) == len(want)
	for i in 0 ..< min(len(b.lines), len(want)) {
		ok &&= b.lines[i].text == want[i].text && b.lines[i].id == want[i].id
	}
	return testing.expectf(t, ok, "%s:\n  got  %v\n  want %v", what, b.lines[:], want, loc = loc)
}

// The ids of spec 6.4: typed text keeps the id of the line, o and O make id 0, and Enter gives the
// part before the cursor the id, unless the planner ignores that part. A paste with line breaks
// does what Enter does. Undo and redo bring the ids back.
@(test)
insert_ids :: proc(t: ^testing.T) {
	Case :: struct {
		lines: []string,
		start: [2]int,
		keys:  string,
		want:  []L,
	}
	cases := [?]Case {
		{{"abc"}, {0, 0}, "iX<Esc>", {{"Xabc", 1}}},
		{{"abc"}, {0, 2}, "A<BS><BS><BS><Esc>", {{"", 1}}},
		{{"a", "b"}, {0, 0}, "onew<Esc>", {{"a", 1}, {"new", 0}, {"b", 2}}},
		{{"a", "b"}, {1, 0}, "Onew<Esc>", {{"a", 1}, {"new", 0}, {"b", 2}}},
		// Enter in a name: the first part keeps the id, the second part is a new entry.
		{{"notes.txt"}, {0, 5}, "i<CR><Esc>", {{"notes", 1}, {".txt", 0}}},
		{{"notes.txt"}, {0, 8}, "a<CR><Esc>", {{"notes.txt", 1}, {"", 0}}},
		// Enter at the start of a name, or after spaces only: the id goes down with the name.
		{{"abc"}, {0, 0}, "i<CR><Esc>", {{"", 0}, {"abc", 1}}},
		{{"  abc"}, {0, 2}, "i<CR><Esc>", {{"  ", 0}, {"abc", 1}}},
		{{"abc"}, {0, 0}, "i<CR><CR><Esc>", {{"", 0}, {"", 0}, {"abc", 1}}},
		{{"abc"}, {0, 0}, "ix<CR><CR><Esc>", {{"x", 1}, {"", 0}, {"abc", 0}}},
		// An empty line that keeps its id: Enter there moves the id down too.
		{{"", "b"}, {0, 0}, "i<CR><Esc>", {{"", 0}, {"", 1}, {"b", 2}}},
		// A paste with line breaks splits the line as Enter does.
		{{"ab"}, {0, 0}, "a<Paste:x\ny><Esc>", {{"ax", 1}, {"yb", 0}}},
		{{"ab"}, {0, 0}, "i<Paste:\n\n><Esc>", {{"", 0}, {"", 0}, {"ab", 1}}},
		{{"ab"}, {0, 0}, "i<Paste:  \nx\n><Esc>", {{"  ", 0}, {"x", 1}, {"ab", 0}}},
		{{"ab"}, {0, 1}, "i<Paste:1\n2\n3><Esc>", {{"a1", 1}, {"2", 0}, {"3b", 0}}},
		// Undo and redo bring the lines back with their ids.
		{{"abc", "d"}, {0, 0}, "i<CR><Esc>u", {{"abc", 1}, {"d", 2}}},
		{{"abc", "d"}, {0, 0}, "i<CR><Esc>u<C-r>", {{"", 0}, {"abc", 1}, {"d", 2}}},
		{{"abc", "d"}, {1, 0}, "Ox<Esc>ou<Esc>uu<C-r>", {{"abc", 1}, {"x", 0}, {"d", 2}}},
	}
	s: editor.State
	defer editor.state_destroy(&s)
	for c in cases {
		b := buffer_of(c.lines)
		editor.set_cursor(&b, c.start[0], c.start[1])
		type_keys(&s, &b, c.keys)
		expect_lines(t, &b, c.want, fmt.tprintf("%q on %q", c.keys, c.lines))
		testing.expectf(t, s.mode == .Normal, "%q: mode %v", c.keys, s.mode)
		buffer_free(&b)
		free_all(context.temp_allocator)
	}
}

// An empty directory has no line. Each key that starts insert mode adds one, with id 0. Undo
// takes it away.
@(test)
insert_empty_buffer :: proc(t: ^testing.T) {
	s: editor.State
	defer editor.state_destroy(&s)
	for key in ([]string{"i", "a", "I", "A", "o", "O"}) {
		b := buffer_of({})
		type_keys(&s, &b, key)
		testing.expectf(t, s.mode == .Insert, "%s: mode %v", key, s.mode)
		type_keys(&s, &b, "new.txt<Esc>")
		expect_lines(t, &b, {{"new.txt", 0}}, key)
		testing.expectf(t, b.cursor == {0, 6}, "%s: cursor %v", key, b.cursor)
		testing.expect(t, editor.changed(&b), "a new line is a change")
		type_keys(&s, &b, "u")
		expect_lines(t, &b, {}, fmt.tprintf("%s then u", key))
		testing.expectf(t, b.cursor == {0, 0}, "%s then u: cursor %v", key, b.cursor)
		testing.expect(t, !editor.changed(&b), "after u, the buffer is not changed")
		buffer_free(&b)
		free_all(context.temp_allocator)
	}
}

// A paste inserts only what typing can insert: control characters and bytes that are not valid
// UTF-8 are dropped. "\n", "\r\n" and "\r" are line breaks.
@(test)
insert_paste :: proc(t: ^testing.T) {
	Case :: struct {
		paste: string,
		want:  []string,
	}
	cases := [?]Case {
		{"x", {"[x]"}},
		{"é日", {"[é日]"}},
		{"a\x1b]0;pwned\x07b", {"[a]0;pwnedb]"}},
		{"a\x1b[2Jb", {"[a[2Jb]"}},
		{"a\xffb\xe2\x82c", {"[abc]"}},
		{"a\u0085b\u009bc", {"[abc]"}}, // C1: NEL, CSI
		{"a\tb\x7fc\x00d", {"[abcd]"}},
		{"a\r\nb", {"[a", "b]"}},
		{"a\rb", {"[a", "b]"}},
		{"a\nb", {"[a", "b]"}},
		{"a\n\rb", {"[a", "", "b]"}},
		{"\r\n", {"[", "]"}},
		{"\x1b\x07", {"[]"}},
		{"", {"[]"}},
	}
	s: editor.State
	defer editor.state_destroy(&s)
	for c in cases {
		b := buffer_of({"[]"})
		type_keys(&s, &b, "a")
		editor.handle_key(&s, &b, {kind = .Paste, text = c.paste})
		type_keys(&s, &b, "<Esc>")
		got := texts_of(&b)
		testing.expectf(t, slice.equal(got, c.want), "paste %q: %q, want %q", c.paste, got, c.want)
		// A paste that inserts nothing is no change, so it makes no undo step.
		if len(c.want) == 1 && c.want[0] == "[]" {
			testing.expectf(t, len(b.undo) == 0, "paste %q: %d undo steps", c.paste, len(b.undo))
		} else {
			testing.expectf(t, len(b.undo) == 1, "paste %q: %d undo steps", c.paste, len(b.undo))
		}
		buffer_free(&b)
		free_all(context.temp_allocator)
	}
}

// The keys of insert mode on names that vim cannot show: bytes that are not valid UTF-8 and
// control characters. They are not in the vim table. A bad byte is one character and a keyword
// character, a control character is not a keyword character (spec 6.3).
@(test)
insert_names_vim_cannot_show :: proc(t: ^testing.T) {
	Case :: struct {
		line:  string,
		start: int,
		keys:  string,
		want:  string,
		col:   int,
	}
	cases := [?]Case {
		{"bad\xffname", 3, "a<BS><Esc>", "badname", 2},
		{"bad\xffname", 3, "ax<Esc>", "bad\xffxname", 4},
		{"bad\xffname", 0, "A<C-w><Esc>", "", 0},
		{"a\xe2\x82", 0, "A<BS><Esc>", "a\xe2", 1},
		{"a\xe2\x82", 0, "A<BS><BS><Esc>", "a", 0},
		{"\x1b[2J", 0, "A<C-w><Esc>", "\x1b[", 1},
		{"\x1b[2J", 0, "A<C-w><C-w><Esc>", "", 0},
		{"日本", 0, "ax<Esc>", "日x本", 3},
		{"日本", 0, "Ax<BS><Esc>", "日本", 3},
		{"日本", 0, "A<BS><Esc>", "日", 0},
		{"日本.txt", 0, "A<C-w><C-w><Esc>", "日本", 3},
		{"a\tb", 0, "A<C-w><Esc>", "a\t", 1},
		{"a b  ", 0, "A<C-w><Esc>", "a ", 1},
	}
	s: editor.State
	defer editor.state_destroy(&s)
	for c in cases {
		b := buffer_of({c.line})
		editor.set_cursor(&b, 0, c.start)
		type_keys(&s, &b, c.keys)
		testing.expectf(t, b.lines[0].text == c.want, "%q on %q: %q, want %q", c.keys, c.line, b.lines[0].text, c.want)
		testing.expectf(t, b.cursor == {0, c.col}, "%q on %q: cursor %v, want column %d", c.keys, c.line, b.cursor, c.col)
		buffer_free(&b)
		free_all(context.temp_allocator)
	}
}

// In insert mode, keys outside spec 6.4 do nothing: arrows, Tab, Ctrl keys, Alt keys. The keys
// that the app runs in normal mode are text: no request comes back.
@(test)
insert_other_keys :: proc(t: ^testing.T) {
	b := buffer_of({"ab"})
	defer buffer_free(&b)
	s: editor.State
	defer editor.state_destroy(&s)

	type_keys(&s, &b, "i")
	ignored := []term.Key {
		{kind = .Unknown},
		{kind = .Ctrl, r = 'i'},
		{kind = .Ctrl, r = 'c'},
		{kind = .Ctrl, r = 'l'},
		{kind = .Ctrl, r = 'r'},
		{kind = .Ctrl, r = 'j'},
		{kind = .Ctrl, r = '@'},
		{kind = .None},
	}
	for key in ignored {
		testing.expect_value(t, editor.handle_key(&s, &b, key), nil)
	}
	testing.expect_value(t, b.lines[0].text, "ab")
	testing.expect_value(t, s.mode, editor.Mode.Insert)
	testing.expect(t, !b.in_step, "an ignored key is no change")

	testing.expect_value(t, type_keys(&s, &b, "-HLq:gg."), nil)
	testing.expect_value(t, b.lines[0].text, "-HLq:gg.ab")
	testing.expect_value(t, type_keys(&s, &b, "<CR><Esc>"), nil)
	expect_lines(t, &b, {{"-HLq:gg.", 1}, {"ab", 0}}, "Enter in insert mode")
	free_all(context.temp_allocator)
}

// One step is one insert session. A session that changed nothing makes none. A session that
// changed a line and changed it back makes one, as in vim. u and Ctrl-r say when there is nothing
// to undo or redo. A new change drops the redo steps.
@(test)
undo_steps :: proc(t: ^testing.T) {
	b := buffer_of({"abc", "def"})
	defer buffer_free(&b)
	s: editor.State
	defer editor.state_destroy(&s)

	type_keys(&s, &b, "i<Esc>a<BS><BS><Esc>")
	testing.expect_value(t, len(b.undo), 1)
	testing.expect_value(t, b.lines[0].text, "bc")
	type_keys(&s, &b, "u")
	testing.expect_value(t, b.lines[0].text, "abc")
	testing.expect(t, !editor.changed(&b), "all undone: the buffer is not changed")
	testing.expect_value(t, s.message, "")
	type_keys(&s, &b, "u")
	testing.expect_value(t, s.message, "already at oldest change")
	s.message = ""

	type_keys(&s, &b, "<C-r>")
	testing.expect_value(t, b.lines[0].text, "bc")
	type_keys(&s, &b, "<C-r>")
	testing.expect_value(t, s.message, "already at newest change")
	s.message = ""

	// Changed and changed back: one step, and the lines are the same.
	type_keys(&s, &b, "jAx<BS><Esc>")
	testing.expect_value(t, len(b.undo), 2)
	testing.expect_value(t, b.lines[1].text, "def")

	// A new change after u drops the redo steps.
	type_keys(&s, &b, "uuggiY<Esc>")
	testing.expect_value(t, len(b.redo), 0)
	type_keys(&s, &b, "<C-r>")
	testing.expect_value(t, s.message, "already at newest change")
	testing.expect_value(t, b.lines[0].text, "Yabc")
	free_all(context.temp_allocator)
}

/*
Random buffers and random keys: motions, insert sessions with typed text, Backspace, Ctrl-w,
Ctrl-u, Enter and pastes, and u and Ctrl-r. After each key:

- the cursor is in the buffer, on the first byte of a character. In normal mode it is not on the
  end of a line that is not empty. In insert mode it can be.
- each id of the start is on exactly one line, and every other line has id 0: insert mode never
  removes or copies an entry, and undo and redo keep it so.

At the end, u back to the oldest change gives the lines of the start, and as many Ctrl-r as u give
the lines of the end.
*/
@(test)
undo_redo_random :: proc(t: ^testing.T) {
	state := rand.create(20261216)
	context.random_generator = rand.default_random_generator(&state)
	pieces := []string{"a", "Z", "_", "9", " ", " ", "-", ".", "é", "日", "\xff", "\x1b", "\xe2\x82"}
	normal := []string{"h", "l", "w", "b", "e", "0", "^", "$", "j", "k", "gg", "G", "u", "u", "<C-r>", "i", "a", "I", "A", "o", "O"}
	insert := []string{"x", "é", "<Space>", "<BS>", "<C-w>", "<C-u>", "<CR>", "<Esc>", "<Esc>", "<Paste:p\nq>", "<Paste:\r\n>", "<Up>", "<Tab>"}
	s: editor.State
	defer editor.state_destroy(&s)

	for round in 0 ..< 1000 {
		texts := make([]string, rand.int_max(6), context.temp_allocator)
		for &text in texts {
			sb := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< rand.int_max(8) {
				strings.write_string(&sb, rand.choice(pieces))
			}
			text = strings.to_string(sb)
		}
		b := buffer_of(texts)
		if len(texts) > 0 {
			line := rand.int_max(len(texts))
			editor.set_cursor(&b, line, rand.int_max(len(texts[line]) + 1))
		}
		s.mode = .Normal
		ok := true
		for _ in 0 ..< 30 {
			key := rand.choice(insert if s.mode == .Insert else normal)
			type_keys(&s, &b, key)
			if !insert_invariants(t, &b, &s, len(texts), fmt.tprintf("round %d, after %q", round, key)) {
				ok = false
				break
			}
		}
		if ok {
			type_keys(&s, &b, "<Esc>")
			end := slice.clone(b.lines[:], context.temp_allocator)
			steps := 0
			for editor.undo(&b) {
				steps += 1
			}
			testing.expectf(t, slice.equal(b.lines[:], b.listed), "round %d: u back to the oldest change: %v, want %v", round, b.lines[:], b.listed)
			for _ in 0 ..< steps {
				editor.redo(&b)
			}
			testing.expectf(t, slice.equal(b.lines[:], end), "round %d: %d Ctrl-r: %v, want %v", round, steps, b.lines[:], end)
		}
		buffer_free(&b)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
insert_invariants :: proc(t: ^testing.T, b: ^editor.Buffer, s: ^editor.State, ids: int, what: string) -> bool {
	if len(b.lines) == 0 {
		return testing.expectf(t, b.cursor == {0, 0}, "%s: no lines, cursor %v", what, b.cursor)
	}
	line, col := b.cursor[0], b.cursor[1]
	if !testing.expectf(t, line >= 0 && line < len(b.lines), "%s: line %d of %d", what, line, len(b.lines)) {
		return false
	}
	text := b.lines[line].text
	starts := false
	for at := 0; at <= len(text); {
		if at == col {
			starts = at < len(text) || len(text) == 0 || s.mode == .Insert
			break
		}
		if at == len(text) {
			break
		}
		_, size := utf8.decode_rune_in_string(text[at:])
		at += size
	}
	if !testing.expectf(t, starts, "%s: column %d in %q, mode %v", what, col, text, s.mode) {
		return false
	}

	seen := make([]int, ids + 1, context.temp_allocator)
	for l in b.lines {
		if !testing.expectf(t, int(l.id) <= ids, "%s: id %d is new", what, l.id) {
			return false
		}
		seen[l.id] += 1
	}
	for n, id in seen[1:] {
		if !testing.expectf(t, n == 1, "%s: id %d is on %d lines", what, id + 1, n) {
			return false
		}
	}
	return true
}
