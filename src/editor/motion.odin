package editor

import "core:unicode/utf8"

/*
The motions of normal mode (spec 6.2). The word motions are ports of vim's fwd_word(),
bck_word() and end_word() (search.c, textobject.c), with their helpers inc(), dec() and cls().
A port keeps the edge cases of vim: empty lines, lines of blanks, the ends of the buffer.
tests/vim/motions.txt holds what vim 9.2 does, and the tests compare.

Columns are bytes. Each character, and each byte that is not valid UTF-8, takes one column on
the screen (gate D2), so a column on the screen is a count of characters.
*/

Motion :: enum u8 {
	Left,       // h
	Right,      // l
	Word,       // w
	Back,       // b
	Word_End,   // e
	Line_Start, // 0
	First_Char, // ^
	Line_End,   // $
	Down,       // j
	Up,         // k
	First_Line, // gg
	Last_Line,  // G
}

// A position in the lines: line, byte column. A column equal to the length of the line is the
// end of the line, where vim's NUL is. Only the word motions use it, between two steps.
Pos :: [2]int

/*
move runs a motion of normal mode on the cursor of b. As in vim, a motion that cannot move
does nothing, except that a word motion still sets the column that j and k keep.
*/
move :: proc(b: ^Buffer, m: Motion) {
	if len(b.lines) == 0 {
		return
	}
	lines := b.lines[:]
	p := b.cursor
	text := lines[p[0]].text

	switch m {
	case .Left:
		if p[1] == 0 {
			return
		}
		p[1] = char_start(text, p[1] - 1)
	case .Right:
		if p[1] >= len(text) {
			return
		}
		_, size := utf8.decode_rune_in_string(text[p[1]:])
		if p[1] + size >= len(text) {
			return
		}
		p[1] += size
	case .Word:
		fwd_word(lines, &p)
	case .Back:
		bck_word(lines, &p)
	case .Word_End:
		end_word(lines, &p)
	case .Line_Start:
		p[1] = 0
	case .First_Char:
		p[1] = first_char(text)
	case .Line_End:
		b.cursor = {p[0], char_start(text, len(text) - 1)}
		b.want = END_OF_LINE
		return
	case .Down, .Up:
		line := p[0] + 1 if m == .Down else p[0] - 1
		if line < 0 || line >= len(lines) {
			return
		}
		b.cursor = {line, char_byte(lines[line].text, b.want)}
		return
	case .First_Line, .Last_Line:
		// As vim with 'startofline', its default: the first character that is not blank.
		line := 0 if m == .First_Line else len(lines) - 1
		p = {line, first_char(lines[line].text)}
	}

	// As vim's adjust_cursor(): in normal mode the cursor is never on the end of a line that is
	// not empty.
	text = lines[p[0]].text
	if p[1] >= len(text) {
		p[1] = char_start(text, len(text) - 1)
	}
	b.cursor = p
	b.want = char_col(text, p[1])
}

/*
char_start returns the first byte of the character that holds byte i of text. For i past the
end, it is the start of the last character. For an empty text, or i < 0, it is 0.
*/
char_start :: proc(text: string, i: int) -> int {
	start := 0
	for at := 0; at < len(text) && at <= i; {
		start = at
		_, size := utf8.decode_rune_in_string(text[at:])
		at += size
	}
	return start
}

// char_col returns the number of characters before byte i of text: its column on the screen.
char_col :: proc(text: string, i: int) -> int {
	col := 0
	for at := 0; at < len(text) && at < i; col += 1 {
		_, size := utf8.decode_rune_in_string(text[at:])
		at += size
	}
	return col
}

// char_byte returns the first byte of character n of text, or of the last character when the
// text is shorter.
char_byte :: proc(text: string, n: int) -> int {
	at, last := 0, 0
	for count := 0; at < len(text) && count <= n; count += 1 {
		last = at
		_, size := utf8.decode_rune_in_string(text[at:])
		at += size
	}
	return last
}

/*
first_char returns the first character that is not blank, as vim's beginline() with BL_FIX: in a
line of blanks, the last one.
*/
first_char :: proc(text: string) -> int {
	i := 0
	for i + 1 < len(text) && is_blank(text[i]) {
		i += 1
	}
	return i
}

@(private)
is_blank :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t'
}

/*
cls returns the class of the character at p (spec 6.3): 0 for a blank or the end of a line, 2
for a keyword character, 1 for any other character. Keyword characters are ASCII letters and
digits, `_`, any character that is not ASCII, and each byte that is not valid UTF-8.

Vim gives some characters that are not ASCII other classes: CJK, emoji, Unicode punctuation, and
U+00A0 as a blank. The spec does not.
*/
@(private)
cls :: proc(lines: []Line, p: Pos) -> int {
	return class_at(lines[p[0]].text, p[1])
}

// class_at is cls for the character at byte i of text.
@(private)
class_at :: proc(text: string, i: int) -> int {
	if i >= len(text) {
		return 0
	}
	c := text[i]
	switch {
	case is_blank(c):
		return 0
	case c >= 0x80, c == '_', c >= '0' && c <= '9', c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z':
		return 2
	}
	return 1
}

/*
inc moves p one character forward, as vim's inc(). It returns 0 when p lands on a character of
the same line, 2 when it lands on the end of the line, 1 when it goes to the start of the next
line, and -1 when p is at the end of the last line: then p does not move.
*/
@(private)
inc :: proc(lines: []Line, p: ^Pos) -> int {
	text := lines[p[0]].text
	if p[1] < len(text) {
		_, size := utf8.decode_rune_in_string(text[p[1]:])
		p[1] += size
		return 0 if p[1] < len(text) else 2
	}
	if p[0] + 1 < len(lines) {
		p^ = {p[0] + 1, 0}
		return 1
	}
	return -1
}

/*
dec moves p one character back, as vim's dec(). It returns 0 inside the line, 1 when it goes
to the end of the line before, and -1 at the start of the first line: then p does not move.
*/
@(private)
dec :: proc(lines: []Line, p: ^Pos) -> int {
	if p[1] > 0 {
		p[1] = char_start(lines[p[0]].text, p[1] - 1)
		return 0
	}
	if p[0] > 0 {
		p^ = {p[0] - 1, len(lines[p[0] - 1].text)}
		return 1
	}
	return -1
}

@(private)
line_empty :: proc(lines: []Line, p: Pos) -> bool {
	return p[1] == 0 && len(lines[p[0]].text) == 0
}

/*
fwd_word moves p to the start of the next word: vim's fwd_word() for one word, outside an
operator. An empty line is a word. It returns false when p started on the last character of the
buffer.
*/
@(private)
fwd_word :: proc(lines: []Line, p: ^Pos) -> bool {
	start := cls(lines, p^)
	last_line := p[0] == len(lines) - 1
	i := inc(lines, p)
	if i == -1 || (i >= 1 && last_line) {
		return false
	}
	// One character past the end of the current word, if any.
	if start != 0 {
		for cls(lines, p^) == start {
			if inc(lines, p) == -1 {
				return true
			}
		}
	}
	// The next character that is not blank. An empty line stops it.
	for cls(lines, p^) == 0 {
		if line_empty(lines, p^) {
			break
		}
		if inc(lines, p) == -1 {
			return true
		}
	}
	return true
}

/*
bck_word moves p to the start of the word before: vim's bck_word() for one word. An empty line
is a word. It returns false when p started at the start of the buffer.
*/
@(private)
bck_word :: proc(lines: []Line, p: ^Pos) -> bool {
	if dec(lines, p) == -1 {
		return false
	}
	// The blanks before the word. An empty line stops it.
	for cls(lines, p^) == 0 {
		if line_empty(lines, p^) {
			return true
		}
		if dec(lines, p) == -1 {
			return true
		}
	}
	// Back to the start of this word, then one step forward.
	class := cls(lines, p^)
	for cls(lines, p^) == class {
		if dec(lines, p) == -1 {
			return true
		}
	}
	inc(lines, p)
	return true
}

/*
end_word moves p to the end of the word: vim's end_word() for one word, which does not stop on
empty lines. It returns false when it reaches the end of the buffer.
*/
@(private)
end_word :: proc(lines: []Line, p: ^Pos) -> bool {
	start := cls(lines, p^)
	if inc(lines, p) == -1 {
		return false
	}
	if start != 0 && cls(lines, p^) == start {
		// Inside a word: to its end.
		for cls(lines, p^) == start {
			if inc(lines, p) == -1 {
				return false
			}
		}
	} else {
		// At the end of a word: the blanks, then to the end of the next word.
		for cls(lines, p^) == 0 {
			if inc(lines, p) == -1 {
				return false
			}
		}
		class := cls(lines, p^)
		for cls(lines, p^) == class {
			if inc(lines, p) == -1 {
				return false
			}
		}
	}
	dec(lines, p)
	return true
}
