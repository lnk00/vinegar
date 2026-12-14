package term

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"

// The styles of spec 8.2. Only the 16 ANSI colours and attributes: the terminal theme decides
// the real colours.
Style :: enum u8 {
	Plain,
	Bold,    // the first row
	Dir,     // bold, colour 4 (blue)
	Symlink, // colour 6 (cyan)
	Dim,     // a symlink target, a locked name
}

@(private)
style_sgr := [Style]string {
	.Plain   = "",
	.Bold    = "\x1b[1m",
	.Dir     = "\x1b[1;34m",
	.Symlink = "\x1b[36m",
	.Dim     = "\x1b[2m",
}

Row :: struct {
	text:   string, // the line text
	style:  Style,
	suffix: string, // drawn dim after the text, for example " → ../dotfiles/config"
}

Cursor_Shape :: enum u8 {
	Block, // normal mode
	Bar,   // insert mode, command line
}

/*
A frame is one full screen (spec 8.1): the title on the first row, the lines between, the status
on the last row. All text goes through the sanitising rule when it is drawn.
*/
Frame :: struct {
	title:        string, // the directory, and " [+]" when the buffer is changed
	rows:         []Row,  // all the lines of the buffer. Only the visible ones are drawn.
	top:          int,    // the first visible line. render changes it to keep the cursor visible.
	status:       string, // the mode and a message, or the command line
	status_right: string, // for example "1 buffer changed". Left out when it does not fit.
	cursor_line:  int,    // the line of `rows` with the cursor, or -1 for the status row
	cursor_byte:  int,    // the byte offset of the cursor in that line, or in `status`
	cursor_shape: Cursor_Shape,
}

/*
draw renders f for the current terminal size and writes it with one write().
*/
draw :: proc(f: ^Frame) {
	rows, cols := size()
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	render(&b, f, rows, cols)
	write_all(strings.to_string(b))
}

/*
render appends the bytes of one frame for a screen of `rows` by `cols` to b. It does no I/O.

Each character takes one column (spec 8.3, gate D2). A line longer than the screen is cut. If
the cursor is past the right edge, it is shown on the last column.
*/
render :: proc(b: ^strings.Builder, f: ^Frame, rows, cols: int) {
	if rows <= 0 || cols <= 0 {
		return
	}
	height := max(rows - 2, 0)
	f.top = scroll(f.top, f.cursor_line, len(f.rows), height)

	// The cursor is hidden while the frame is drawn, so it does not jump around the screen.
	strings.write_string(b, "\x1b[?25l\x1b[H")

	// First row
	strings.write_string(b, style_sgr[.Bold])
	write_cut(b, f.title, cols)
	strings.write_string(b, "\x1b[0m\x1b[K")

	// Lines
	for i in 0 ..< height {
		strings.write_string(b, "\r\n")
		line := f.top + i
		if line < len(f.rows) {
			row := f.rows[line]
			strings.write_string(b, style_sgr[row.style])
			used := write_cut(b, row.text, cols)
			strings.write_string(b, "\x1b[0m")
			if row.suffix != "" && used < cols {
				strings.write_string(b, style_sgr[.Dim])
				write_cut(b, row.suffix, cols - used)
				strings.write_string(b, "\x1b[0m")
			}
		}
		strings.write_string(b, "\x1b[K")
	}

	// Last row
	cursor_row, cursor_col: int
	if rows >= 2 {
		strings.write_string(b, "\r\n")
		used := write_cut(b, f.status, cols)
		strings.write_string(b, "\x1b[K")
		right := columns(f.status_right)
		if right > 0 && used + 1 + right <= cols {
			fmt.sbprintf(b, "\x1b[%dG", cols - right + 1)
			write_cut(b, f.status_right, right)
		}
	}

	// Cursor. On a screen with no room for lines, it goes on the last row.
	switch {
	case f.cursor_line < 0:
		cursor_row = rows - 1
		cursor_col = display_col(f.status, f.cursor_byte)
	case height == 0:
		cursor_row = rows - 1
	case:
		cursor_row = clamp(1 + f.cursor_line - f.top, 1, height)
		text := f.rows[f.cursor_line].text if f.cursor_line < len(f.rows) else ""
		cursor_col = display_col(text, f.cursor_byte)
	}
	cursor_col = min(cursor_col, cols - 1)
	shape := "\x1b[2 q" if f.cursor_shape == .Block else "\x1b[6 q"
	fmt.sbprintf(b, "\x1b[%d;%dH%s\x1b[?25h", cursor_row + 1, cursor_col + 1, shape)
}

/*
scroll returns the first visible line, so that line `cursor` is visible in a view of `height`
lines, with the least movement from `top`. The view never starts after the point where the last
line is on the last row. A cursor of -1 keeps the view where it is.
*/
scroll :: proc(top, cursor, count, height: int) -> int {
	top := top
	if height > 0 && cursor >= 0 {
		if cursor < top {
			top = cursor
		} else if cursor >= top + height {
			top = cursor - height + 1
		}
	}
	return clamp(top, 0, max(count - height, 0))
}

/*
display_col returns the screen column of byte `byte_col` in s. Each character, and each byte that
is not valid UTF-8, takes one column, as write_sanitised draws them.
*/
display_col :: proc(s: string, byte_col: int) -> int {
	col := 0
	for i := 0; i < len(s) && i < byte_col; {
		_, size := utf8.decode_rune_in_string(s[i:])
		i += size
		col += 1
	}
	return col
}

// The number of columns of s when it is drawn.
@(private)
columns :: proc(s: string) -> int {
	return display_col(s, len(s))
}

// write_cut appends s with the sanitising rule, at most `max_cols` columns. It returns the
// columns used.
@(private)
write_cut :: proc(b: ^strings.Builder, s: string, max_cols: int) -> int {
	col := 0
	for i := 0; i < len(s) && col < max_cols; {
		r, size := utf8.decode_rune_in_string(s[i:])
		if is_bad(r, size) {
			strings.write_byte(b, '?')
		} else {
			strings.write_string(b, s[i:][:size])
		}
		i += size
		col += 1
	}
	return col
}
