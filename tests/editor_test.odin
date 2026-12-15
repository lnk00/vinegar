// The motions of normal mode (spec 6.2) and the requests of the editor. The tests drive
// editor.handle_key with key strings, decoded by term.decode as the input loop does.
package tests

import "core:math/rand"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "vinegar:editor"
import "vinegar:term"

// The buffer and the table of tests/vim/motions.vim. The table is what vim 9.2 does.
@(private = "file")
VIM_LINES :: #load("vim/lines.txt", string)
@(private = "file")
VIM_MOTIONS :: #load("vim/motions.txt", string)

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

@(private = "file")
buffer_free :: proc(b: ^editor.Buffer) {
	delete(b.lines)
	delete(b.listed)
}

// press runs each key of `keys` and returns the last request that is not nil.
@(private = "file")
press :: proc(s: ^editor.State, b: ^editor.Buffer, keys: string) -> (request: editor.Request) {
	buf := transmute([]u8)keys
	for len(buf) > 0 {
		key, size := term.decode(buf, true)
		buf = buf[size:]
		if r := editor.handle_key(s, b, key); r != nil {
			request = r
		}
	}
	return
}

// Each row of the vim table: the same start, the same keys, the same end as vim.
@(test)
motions_match_vim :: proc(t: ^testing.T) {
	texts := strings.split(strings.trim_suffix(VIM_LINES, "\n"), "\n")
	defer delete(texts)
	b := buffer_of(texts)
	defer buffer_free(&b)
	s: editor.State
	defer editor.state_destroy(&s)

	table := VIM_MOTIONS
	rows, failures := 0, 0
	for row in strings.split_lines_iterator(&table) {
		if row == "" || strings.has_prefix(row, "#") {
			continue
		}
		fields := strings.fields(row)
		defer delete(fields)
		if !testing.expectf(t, len(fields) == 5, "bad row %q", row) {
			return
		}
		n: [4]int
		for i, f in ([4]int{0, 1, 3, 4}) {
			ok: bool
			n[f], ok = strconv.parse_int(fields[i], 10)
			if !testing.expectf(t, ok, "bad number in row %q", row) {
				return
			}
		}
		rows += 1
		editor.set_cursor(&b, n[0], n[1])
		testing.expectf(t, b.cursor == {n[0], n[1]}, "row %q: the start is not a character", row)
		press(&s, &b, fields[2])
		if b.cursor != {n[2], n[3]} {
			failures += 1
			if failures <= 20 {
				testing.expectf(t, false, "%q from %v: cursor %v, vim %v", fields[2], [2]int{n[0], n[1]}, b.cursor, [2]int{n[2], n[3]})
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d rows differ from vim", failures, rows)
	// A table that did not load proves nothing.
	testing.expectf(t, rows > 2000, "only %d rows", rows)
}

// The cases of spec 6.3, and names that vim cannot show as they are: they are not in the vim
// table. Each byte that is not valid UTF-8 is a keyword character, a control character is not.
@(test)
motions_table :: proc(t: ^testing.T) {
	Case :: struct {
		lines: []string,
		start: [2]int,
		keys:  string,
		want:  [2]int,
	}
	cases := [?]Case {
		// my-file.txt has five words: my, -, file, ., txt.
		{{"my-file.txt"}, {0, 0}, "w", {0, 2}},
		{{"my-file.txt"}, {0, 0}, "ww", {0, 3}},
		{{"my-file.txt"}, {0, 0}, "www", {0, 7}},
		{{"my-file.txt"}, {0, 0}, "wwww", {0, 8}},
		{{"my-file.txt"}, {0, 0}, "e", {0, 1}},
		{{"my-file.txt"}, {0, 10}, "b", {0, 8}},
		// A bad byte is one character and a keyword character.
		{{"bad\xffname"}, {0, 0}, "w", {0, 7}},
		{{"bad\xffname"}, {0, 0}, "e", {0, 7}},
		{{"bad\xffname"}, {0, 2}, "l", {0, 3}},
		{{"bad\xffname"}, {0, 3}, "l", {0, 4}},
		{{"bad\xffname"}, {0, 4}, "h", {0, 3}},
		{{"bad\xffname"}, {0, 0}, "$", {0, 7}},
		// A truncated character is two bad bytes.
		{{"a\xe2\x82"}, {0, 0}, "$", {0, 2}},
		{{"a\xe2\x82"}, {0, 2}, "h", {0, 1}},
		// ESC and [ are not keyword characters: two words.
		{{"\x1b[2J"}, {0, 0}, "w", {0, 2}},
		{{"\x1b[2J"}, {0, 0}, "e", {0, 1}},
		// Characters of two and three bytes.
		{{"日本.txt"}, {0, 0}, "l", {0, 3}},
		{{"日本.txt"}, {0, 0}, "w", {0, 6}},
		{{"日本.txt"}, {0, 0}, "$", {0, 9}},
		// j keeps the column in characters, not in bytes.
		{{"日本.txt", "abcdef"}, {0, 6}, "j", {1, 2}},
		{{"abcdef", "日本.txt"}, {0, 2}, "j", {1, 6}},
		{{"abcdef", "日本.txt"}, {0, 5}, "j", {1, 9}},
		// j keeps the column over a shorter line. A failed h or l keeps the column of $, as
		// vim's oneright() does.
		{{"abcdef", "ab", "abcdef"}, {0, 4}, "jj", {2, 4}},
		{{"abc", "abcdef"}, {0, 0}, "$lj", {1, 5}},
		{{"a", "abcdef"}, {0, 0}, "$hj", {1, 5}},
	}
	s: editor.State
	defer editor.state_destroy(&s)
	for c in cases {
		b := buffer_of(c.lines)
		editor.set_cursor(&b, c.start[0], c.start[1])
		press(&s, &b, c.keys)
		testing.expectf(t, b.cursor == c.want, "%q on %q from %v: cursor %v, want %v", c.keys, c.lines, c.start, b.cursor, c.want)
		buffer_free(&b)
	}
}

// After any key, the cursor is in the buffer, on the first byte of a character, and not on the
// end of a line that is not empty. Random lines with bad bytes, control characters and
// characters of several bytes, and random keys.
@(test)
motions_keep_cursor_valid :: proc(t: ^testing.T) {
	state := rand.create(20261215)
	context.random_generator = rand.default_random_generator(&state)
	pieces := []string{"a", "Z", "_", "9", " ", " ", "-", ".", "é", "日", "\xff", "\x1b", "\xe2\x82"}
	keys := []string{"h", "l", "w", "b", "e", "0", "^", "$", "j", "k", "gg", "G", "x", "\x1b[A"}
	s: editor.State
	defer editor.state_destroy(&s)

	for _ in 0 ..< 2000 {
		texts := make([]string, rand.int_max(6))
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
		for _ in 0 ..< 20 {
			key := rand.choice(keys)
			press(&s, &b, key)
			if !cursor_valid(t, &b, key) {
				break
			}
		}
		buffer_free(&b)
		delete(texts)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
cursor_valid :: proc(t: ^testing.T, b: ^editor.Buffer, key: string) -> bool {
	if len(b.lines) == 0 {
		return testing.expectf(t, b.cursor == {0, 0}, "empty buffer, after %q: cursor %v", key, b.cursor)
	}
	line, col := b.cursor[0], b.cursor[1]
	if !testing.expectf(t, line >= 0 && line < len(b.lines), "after %q: line %d of %d", key, line, len(b.lines)) {
		return false
	}
	text := b.lines[line].text
	if len(text) == 0 {
		return testing.expectf(t, col == 0, "after %q: column %d in an empty line", key, col)
	}
	// The first bytes of the characters, as the frame draws them: one for each decode step.
	for at := 0; at < len(text); {
		if at == col {
			return true
		}
		_, size := utf8.decode_rune_in_string(text[at:])
		at += size
	}
	return testing.expectf(t, false, "after %q: column %d in %q is not the first byte of a character", key, col, text)
}

// 0, then l on each character, then $, then h back: each character once, in order.
@(test)
motions_h_and_l_visit_each_character :: proc(t: ^testing.T) {
	texts := []string{"ab é日\xff\x1b.", "x", ""}
	s: editor.State
	defer editor.state_destroy(&s)
	for text in texts {
		starts: [dynamic]int
		defer delete(starts)
		for at := 0; at < len(text); {
			append(&starts, at)
			_, size := utf8.decode_rune_in_string(text[at:])
			at += size
		}
		if len(starts) == 0 {
			append(&starts, 0)
		}
		b := buffer_of({text})
		press(&s, &b, "$0")
		for want in starts {
			testing.expectf(t, b.cursor[1] == want, "l on %q: column %d, want %d", text, b.cursor[1], want)
			press(&s, &b, "l")
		}
		testing.expectf(t, b.cursor[1] == slice.last(starts[:]), "l at the end of %q moved", text)
		press(&s, &b, "$")
		#reverse for want in starts {
			testing.expectf(t, b.cursor[1] == want, "h on %q: column %d, want %d", text, b.cursor[1], want)
			press(&s, &b, "h")
		}
		testing.expectf(t, b.cursor[1] == 0, "h at the start of %q moved", text)
		buffer_free(&b)
	}
}

// An empty buffer: no key moves the cursor or fails.
@(test)
motions_empty_buffer :: proc(t: ^testing.T) {
	b := buffer_of({})
	defer buffer_free(&b)
	s: editor.State
	defer editor.state_destroy(&s)
	press(&s, &b, "hlwbe0^$jkggG")
	testing.expect_value(t, b.cursor, [2]int{0, 0})
}

// The keys that the app runs come back as requests (spec 6.2). Other keys do nothing (G5).
@(test)
editor_requests :: proc(t: ^testing.T) {
	b := buffer_of({"a", "b"})
	defer buffer_free(&b)
	s: editor.State
	defer editor.state_destroy(&s)

	_, ok := press(&s, &b, "\r").(editor.Open)
	testing.expect(t, ok, "Enter opens")
	_, ok = press(&s, &b, "L").(editor.Open)
	testing.expect(t, ok, "L opens")
	_, ok = press(&s, &b, "-").(editor.Parent)
	testing.expect(t, ok, "- goes to the parent")
	_, ok = press(&s, &b, "H").(editor.Parent)
	testing.expect(t, ok, "H goes to the parent")
	_, ok = press(&s, &b, "g.").(editor.Toggle_Hidden)
	testing.expect(t, ok, "g. shows hidden names")

	run, is_run := press(&s, &b, "q").(editor.Run)
	testing.expect(t, is_run && run.command == "q", "q runs :q")
	run, is_run = press(&s, &b, ":wq\r").(editor.Run)
	testing.expect(t, is_run && run.command == "wq", ":wq runs wq")
	testing.expect_value(t, s.mode, editor.Mode.Normal)

	// g then another key: nothing, and the g is gone. Then the next key counts again.
	testing.expect_value(t, press(&s, &b, "gx"), nil)
	testing.expect_value(t, s.pending, 0)
	press(&s, &b, "jgj")
	testing.expect_value(t, b.cursor, [2]int{1, 0})
	press(&s, &b, "gg")
	testing.expect_value(t, b.cursor, [2]int{0, 0})

	// Keys outside the key set: an arrow, Alt-j, Ctrl-l, Esc, a paste of motions.
	testing.expect_value(t, press(&s, &b, "\x1b[B\x1bj\x0c\x1b\x1b[200~jjj\x1b[201~"), nil)
	testing.expect_value(t, b.cursor, [2]int{0, 0})
}
