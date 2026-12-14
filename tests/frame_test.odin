// The frame (spec 8.1, 8.2): layout, styles, cut, scroll, cursor. A small screen emulator plays
// the output of term.render. It knows only the sequences that render may send, and fails on
// anything else, so the tests also check that no text reaches the screen as a control.
package tests

import "core:math/rand"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "vinegar:term"

@(private = "file")
Cell :: struct {
	r:         rune,
	bold, dim: bool,
	fg:        int, // -1: the default colour
}

@(private = "file")
Screen :: struct {
	rows, cols:     int,
	cells:          []Cell,
	row, col:       int,
	pen:            Cell,
	cursor_visible: bool,
	shape:          int,
	err:            string, // the first problem, or ""
}

// A cell that render did not write or clear keeps this rune.
@(private = "file")
STALE :: '#'

@(private = "file")
screen_make :: proc(rows, cols: int) -> Screen {
	s := Screen {
		rows  = rows,
		cols  = cols,
		cells = make([]Cell, rows * cols),
		pen   = {r = ' ', fg = -1},
	}
	for &c in s.cells {
		c = {r = STALE, fg = -1}
	}
	return s
}

@(private = "file")
screen_render :: proc(f: ^term.Frame, rows, cols: int) -> (s: Screen, out: string) {
	b := strings.builder_make(context.temp_allocator)
	term.render(&b, f, rows, cols)
	s = screen_make(rows, cols)
	out = strings.to_string(b)
	play(&s, out)
	return
}

@(private = "file")
play :: proc(s: ^Screen, out: string) {
	fail :: proc(s: ^Screen, msg: string) {
		if s.err == "" {
			s.err = msg
		}
	}
	i := 0
	for i < len(out) && s.err == "" {
		c := out[i]
		switch {
		case c == 0x1b:
			if i + 1 >= len(out) || out[i + 1] != '[' {
				fail(s, "Esc without [")
				return
			}
			j := i + 2
			private := j < len(out) && out[j] == '?'
			if private {
				j += 1
			}
			start := j
			for j < len(out) && ((out[j] >= '0' && out[j] <= '9') || out[j] == ';') {
				j += 1
			}
			params := strings.split(out[start:j], ";", context.temp_allocator)
			space := j < len(out) && out[j] == ' '
			if space {
				j += 1
			}
			if j >= len(out) {
				fail(s, "incomplete sequence")
				return
			}
			apply(s, out[j], params, private, space)
			i = j + 1
		case c == '\r':
			s.col = 0
			i += 1
		case c == '\n':
			s.row += 1
			if s.row >= s.rows {
				fail(s, "the screen scrolled")
			}
			i += 1
		case:
			r, size := utf8.decode_rune_in_string(out[i:])
			if (r == utf8.RUNE_ERROR && size == 1) || r < 0x20 || (r >= 0x7f && r <= 0x9f) {
				fail(s, "a control character or a bad byte reached the screen")
				return
			}
			if s.col >= s.cols {
				fail(s, "text past the right edge")
				return
			}
			cell := s.pen
			cell.r = r
			s.cells[s.row * s.cols + s.col] = cell
			s.col += 1
			i += size
		}
	}
}

@(private = "file")
apply :: proc(s: ^Screen, final: u8, params: []string, private, space: bool) {
	param :: proc(params: []string, i, default: int) -> int {
		if i >= len(params) || params[i] == "" {
			return default
		}
		n, _ := strconv.parse_int(params[i])
		return n
	}
	blank := Cell {
		r  = ' ',
		fg = -1,
	}
	switch {
	case private && (final == 'h' || final == 'l') && param(params, 0, 0) == 25:
		s.cursor_visible = final == 'h'
	case space && final == 'q':
		s.shape = param(params, 0, 0)
	case private || space:
		s.err = "a mode change that render must not send"
	case final == 'H':
		s.row, s.col = param(params, 0, 1) - 1, param(params, 1, 1) - 1
		if s.row < 0 || s.row >= s.rows || s.col < 0 || s.col >= s.cols {
			s.err = "cursor position outside the screen"
		}
	case final == 'G':
		s.col = param(params, 0, 1) - 1
	case final == 'K' && param(params, 0, 0) == 0:
		for c in s.col ..< s.cols {
			s.cells[s.row * s.cols + c] = blank
		}
	case final == 'J' && param(params, 0, 0) == 0:
		for k in s.row * s.cols + s.col ..< len(s.cells) {
			s.cells[k] = blank
		}
	case final == 'm':
		for i in 0 ..< max(len(params), 1) {
			switch p := param(params, i, 0); p {
			case 0:
				s.pen = blank
			case 1:
				s.pen.bold = true
			case 2:
				s.pen.dim = true
			case 30 ..= 37:
				s.pen.fg = p - 30
			case:
				s.err = "an SGR outside spec 8.2"
			}
		}
	case:
		s.err = "a sequence that render must not send"
	}
}

// The text of a screen row, without the spaces at the end.
@(private = "file")
row_text :: proc(s: Screen, row: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in s.cells[row * s.cols:][:s.cols] {
		strings.write_rune(&b, c.r)
	}
	return strings.trim_right(strings.to_string(b), " ")
}

@(private = "file")
cell :: proc(s: Screen, row, col: int) -> Cell {
	return s.cells[row * s.cols + col]
}

@(private = "file")
no_stale :: proc(s: Screen) -> bool {
	for c in s.cells {
		if c.r == STALE {
			return false
		}
	}
	return true
}

@(private = "file")
expect_screen_ok :: proc(t: ^testing.T, s: Screen, loc := #caller_location) -> bool {
	ok := testing.expectf(t, s.err == "", "emulator: %s", s.err, loc = loc)
	ok &&= testing.expect(t, no_stale(s), "a cell was not written or cleared", loc = loc)
	ok &&= testing.expect(t, s.cursor_visible, "the cursor is hidden at the end", loc = loc)
	return ok
}

@(test)
frame_layout :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := []term.Row {
		{text = "src/", style = .Dir},
		{text = "config/", style = .Symlink, suffix = " → ../dotfiles/config"},
		{text = "notes.txt"},
	}
	f := term.Frame {
		title        = "~/x/ [+]",
		rows         = rows,
		status       = "NORMAL",
		status_right = "1 buffer changed",
	}
	s, _ := screen_render(&f, 6, 30)
	defer delete(s.cells)
	if !expect_screen_ok(t, s) {
		return
	}

	testing.expect_value(t, row_text(s, 0), "~/x/ [+]")
	testing.expect_value(t, row_text(s, 1), "src/")
	testing.expect_value(t, row_text(s, 2), "config/ → ../dotfiles/config")
	testing.expect_value(t, row_text(s, 3), "notes.txt")
	testing.expect_value(t, row_text(s, 4), "")
	testing.expect_value(t, row_text(s, 5), "NORMAL        1 buffer changed")

	// Styles of spec 8.2
	testing.expect_value(t, cell(s, 0, 0), Cell{r = '~', bold = true, fg = -1})
	testing.expect_value(t, cell(s, 1, 0), Cell{r = 's', bold = true, fg = 4})
	testing.expect_value(t, cell(s, 2, 0), Cell{r = 'c', fg = 6})
	testing.expect_value(t, cell(s, 2, 8), Cell{r = '→', dim = true, fg = -1})
	testing.expect_value(t, cell(s, 3, 0), Cell{r = 'n', fg = -1})
	testing.expect_value(t, cell(s, 5, 0), Cell{r = 'N', fg = -1})

	// The cursor: line 0 is screen row 1. A block in normal mode.
	testing.expect_value(t, s.row, 1)
	testing.expect_value(t, s.col, 0)
	testing.expect_value(t, s.shape, 2)
}

@(test)
frame_sanitises_all_text :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := []term.Row{{text = "evil\x1b]0;x\x07", style = .Dim, suffix = " → \x9b2J"}}
	f := term.Frame {
		title        = "~/\x1b[2J/",
		rows         = rows,
		status       = "NORMAL a\nb",
		status_right = "\x1b[31m",
	}
	s, _ := screen_render(&f, 4, 30)
	defer delete(s.cells)
	if !expect_screen_ok(t, s) {
		return
	}
	testing.expect_value(t, row_text(s, 0), "~/?[2J/")
	testing.expect_value(t, row_text(s, 1), "evil?]0;x? → ?2J")
	testing.expect_value(t, row_text(s, 3), "NORMAL a?b               ?[31m")
}

@(test)
frame_cuts_long_text :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := []term.Row{{text = "abcdefghijklmnop", suffix = " → target"}, {text = "abcdefgh", suffix = " → target"}}
	f := term.Frame {
		title        = "~/a-long-directory/",
		rows         = rows,
		status       = "NORMAL",
		status_right = "1 buffer changed",
		cursor_byte  = 15,
	}
	s, _ := screen_render(&f, 4, 10)
	defer delete(s.cells)
	if !expect_screen_ok(t, s) {
		return
	}
	testing.expect_value(t, row_text(s, 0), "~/a-long-d")
	testing.expect_value(t, row_text(s, 1), "abcdefghij")
	testing.expect_value(t, row_text(s, 2), "abcdefgh →")
	// The right part does not fit with the left part, so it is left out.
	testing.expect_value(t, row_text(s, 3), "NORMAL")
	// The cursor is past the right edge: it is on the last column.
	testing.expect_value(t, s.col, 9)
}

@(test)
frame_cursor_columns :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := []term.Row{{text = "café.txt"}, {text = "a\xffb", style = .Dim}}
	f := term.Frame {
		rows        = rows,
		cursor_byte = 5, // the '.' after the two bytes of é
	}
	s, _ := screen_render(&f, 5, 20)
	defer delete(s.cells)
	testing.expect_value(t, s.col, 4)

	f.cursor_line, f.cursor_byte = 1, 2 // the b after a bad byte
	s2, _ := screen_render(&f, 5, 20)
	defer delete(s2.cells)
	testing.expect_value(t, s2.row, 2)
	testing.expect_value(t, s2.col, 2)
	testing.expect_value(t, row_text(s2, 2), "a?b")

	// The command line: the cursor is on the last row, as a bar.
	f.cursor_line, f.cursor_byte, f.status, f.cursor_shape = -1, 2, ":w", .Bar
	s3, _ := screen_render(&f, 5, 20)
	defer delete(s3.cells)
	testing.expect_value(t, s3.row, 4)
	testing.expect_value(t, s3.col, 2)
	testing.expect_value(t, s3.shape, 6)
}

@(test)
frame_scrolls_to_the_cursor :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := make([]term.Row, 100)
	defer delete(rows)
	for i in 0 ..< 100 {
		rows[i] = {text = strings.concatenate({"line-", strconv.write_int(make([]u8, 8, context.temp_allocator), i64(i), 10)}, context.temp_allocator)}
	}
	f := term.Frame {
		rows        = rows,
		cursor_line = 50,
	}
	// 12 rows: 10 lines between the first and the last row.
	s, _ := screen_render(&f, 12, 20)
	defer delete(s.cells)
	if !expect_screen_ok(t, s) {
		return
	}
	testing.expect_value(t, f.top, 41)
	testing.expect_value(t, row_text(s, 1), "line-41")
	testing.expect_value(t, row_text(s, 10), "line-50")
	testing.expect_value(t, s.row, 10)
}

@(test)
scroll_table :: proc(t: ^testing.T) {
	Case :: struct {
		top, cursor, count, height, want: int,
	}
	cases := [?]Case {
		{0, 0, 100, 10, 0},
		{0, 9, 100, 10, 0}, // last visible line: no move
		{0, 10, 100, 10, 1}, // one below: one line down
		{0, 50, 100, 10, 41},
		{41, 45, 100, 10, 41}, // visible: no move
		{41, 3, 100, 10, 3}, // above: the cursor goes on the first row
		{41, 45, 100, 200, 0}, // the screen got taller than the buffer
		{95, 99, 100, 10, 90}, // never past the point where the last line is on the last row
		{0, 0, 0, 10, 0}, // empty buffer
		{5, -1, 100, 10, 5}, // command line: no move
		{5, 7, 100, 0, 5}, // no room for lines
	}
	for c in cases {
		got := term.scroll(c.top, c.cursor, c.count, c.height)
		testing.expectf(t, got == c.want, "scroll(%v) = %d, want %d", c, got, c.want)
	}
}

@(test)
frame_tiny_screens :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := []term.Row{{text = "a"}, {text = "b"}}
	for size in ([?][2]int{{1, 1}, {1, 5}, {2, 5}, {3, 1}, {3, 5}}) {
		f := term.Frame {
			title       = "title",
			rows        = rows,
			status      = "NORMAL",
			cursor_line = 1,
		}
		s, _ := screen_render(&f, size[0], size[1])
		defer delete(s.cells)
		testing.expectf(t, s.err == "" && no_stale(s), "%v: %s", size, s.err)
	}
	// No screen: no output.
	f: term.Frame
	b := strings.builder_make(context.temp_allocator)
	term.render(&b, &f, 0, 80)
	testing.expect_value(t, strings.builder_len(b), 0)
}

// Only the visible rows are drawn: a buffer of 100,000 lines makes a small frame.
@(test)
frame_draws_only_visible_rows :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rows := make([]term.Row, 100_000)
	defer delete(rows)
	for &r in rows {
		r = {text = "some-file-name.txt"}
	}
	f := term.Frame {
		rows        = rows,
		cursor_line = 60_000,
	}
	s, out := screen_render(&f, 40, 120)
	delete(s.cells)
	testing.expectf(t, len(out) < 4000, "a frame of 40 rows has %d bytes", len(out))
}

// Random frames with hostile text on random small screens: no control reaches the screen,
// every cell is written or cleared, and the cursor is on the screen.
@(test)
frame_random :: proc(t: ^testing.T) {
	state := rand.create(20261214)
	context.random_generator = rand.default_random_generator(&state)
	pieces := [?]string{"a", "é", "🍷", "\x1b[2J", "\x9b", "\xff", "\n", " → ", "dir/", ""}
	random_text :: proc(pieces: []string) -> string {
		b := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< rand.int_max(6) {
			strings.write_string(&b, pieces[rand.int_max(len(pieces))])
		}
		return strings.to_string(b)
	}
	for _ in 0 ..< 3000 {
		free_all(context.temp_allocator)
		rows := make([]term.Row, rand.int_max(20), context.temp_allocator)
		for &r in rows {
			r = {text = random_text(pieces[:]), style = term.Style(rand.int_max(len(term.Style))), suffix = random_text(pieces[:])}
		}
		f := term.Frame {
			title        = random_text(pieces[:]),
			rows         = rows,
			top          = rand.int_max(30),
			status       = random_text(pieces[:]),
			status_right = random_text(pieces[:]),
			cursor_line  = rand.int_max(len(rows) + 1) - 1,
			cursor_byte  = rand.int_max(12),
			cursor_shape = term.Cursor_Shape(rand.int_max(2)),
		}
		height, width := 1 + rand.int_max(8), 1 + rand.int_max(12)
		s, _ := screen_render(&f, height, width)
		ok := expect_screen_ok(t, s)
		delete(s.cells)
		if !ok {
			return
		}
	}
}
