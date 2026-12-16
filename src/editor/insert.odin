package editor

import "core:strings"
import "core:unicode/utf8"
import "vinegar:term"

/*
Insert mode (spec 6.4). In insert mode the cursor can be on the end of the line, one byte past
its last character. Only edits move it: insert mode has no motions.

The keys do what vim 9.2 does with backspace=indent,start,nostop: Backspace, Ctrl-w and Ctrl-u
delete text that was there before insert mode started, they never join lines, and Ctrl-w and
Ctrl-u do not stop at the place where insert mode started. tests/vim/insert.txt checks this.
*/

/*
begin_insert runs i a I A o O: it moves the cursor, opens a line for o and O, and enters insert
mode. vim's buffer always has a line, but an empty directory has none: there, each of these keys
adds one line with id 0, and insert mode starts on it.
*/
@(private)
begin_insert :: proc(s: ^State, b: ^Buffer, key: rune) {
	s.mode = .Insert
	if len(b.lines) == 0 {
		begin_change(b)
		append(&b.lines, Line{})
		b.cursor = {0, 0}
		return
	}
	line := b.cursor[0]
	text := b.lines[line].text
	switch key {
	case 'a':
		if b.cursor[1] < len(text) {
			_, size := utf8.decode_rune_in_string(text[b.cursor[1]:])
			b.cursor[1] += size
		}
	case 'I':
		// The first character that is not blank, as vim's beginline(BL_WHITE). In a line of
		// blanks, the end of the line.
		col := 0
		for col < len(text) && is_blank(text[col]) {
			col += 1
		}
		b.cursor[1] = col
	case 'A':
		b.cursor[1] = len(text)
	case 'o', 'O':
		// A new line, id 0: a new entry.
		begin_change(b)
		at := line + 1 if key == 'o' else line
		inject_at(&b.lines, at, Line{})
		b.cursor = {at, 0}
	}
}

@(private)
insert_key :: proc(s: ^State, b: ^Buffer, key: term.Key) {
	col := b.cursor[1]
	text := b.lines[b.cursor[0]].text
	#partial switch key.kind {
	case .Esc:
		// As in vim, the cursor moves one character left, and j and k keep its column.
		s.mode = .Normal
		end_change(b)
		if col > 0 {
			col = char_start(text, col - 1)
		}
		b.cursor[1] = col
		b.want = char_col(text, col)
	case .Rune:
		buf, n := utf8.encode_rune(key.r)
		insert_parts(b, {string(buf[:n])})
	case .Enter:
		insert_parts(b, {"", ""})
	case .Paste:
		insert_parts(b, paste_parts(key.text))
	case .Backspace:
		if col > 0 {
			delete_back(b, char_start(text, col - 1))
		}
	case .Ctrl:
		switch key.r {
		case 'w':
			delete_back(b, word_before(text, col))
		case 'u':
			delete_back(b, 0)
		}
	}
	// Other control keys, arrows and Alt keys do nothing.
}

/*
insert_parts inserts text at the cursor, with a line break between each two parts, and puts the
cursor after it. {"", ""} is Enter: it splits the line.

At each line break, the part before the cursor keeps the id of the line, and the part after it
gets id 0: a new entry (spec 6.4). When the part before is a text that the planner ignores (empty
or only spaces), the id goes on with the rest of the line instead. So Enter at the start of a name
opens a line above it, and does not move the entry to an empty line, which would trash it.
*/
@(private)
insert_parts :: proc(b: ^Buffer, parts: []string) {
	if len(parts) == 0 || (len(parts) == 1 && parts[0] == "") {
		return
	}
	begin_change(b)
	alloc := buffer_allocator(b)
	l, col := b.cursor[0], b.cursor[1]
	line := b.lines[l]
	before, after := line.text[:col], line.text[col:]
	last := len(parts) - 1
	if last == 0 {
		b.lines[l].text = strings.concatenate({before, parts[0], after}, alloc)
		b.cursor[1] += len(parts[0])
		return
	}

	// The parts are copied into the arena. A slice of the line text is not: a text never
	// changes, so the slice stays valid.
	added := make([]Line, len(parts), context.temp_allocator)
	added[0].text = before if parts[0] == "" else strings.concatenate({before, parts[0]}, alloc)
	for i in 1 ..< last {
		added[i].text = strings.clone(parts[i], alloc)
	}
	added[last].text = after if parts[last] == "" else strings.concatenate({parts[last], after}, alloc)
	// The line before break k is added[k]: the id goes down while that line is ignored.
	keep := 0
	for keep < last && ignored(added[keep].text) {
		keep += 1
	}
	added[keep].id = line.id

	b.lines[l] = added[0]
	inject_at(&b.lines, l + 1, ..added[1:])
	b.cursor = {l + last, len(parts[last])}
}

// delete_back deletes the text from byte `from` to the cursor, in the cursor line.
@(private)
delete_back :: proc(b: ^Buffer, from: int) {
	l, col := b.cursor[0], b.cursor[1]
	if from >= col {
		return
	}
	begin_change(b)
	text := b.lines[l].text
	switch {
	case from == 0:
		b.lines[l].text = text[col:]
	case col == len(text):
		b.lines[l].text = text[:from]
	case:
		b.lines[l].text = strings.concatenate({text[:from], text[col:]}, buffer_allocator(b))
	}
	b.cursor[1] = from
}

/*
word_before returns the start of the word before byte col, for Ctrl-w: the blanks before col,
then the characters of one class (spec 6.3) before them, as vim's Ctrl-w.
*/
@(private)
word_before :: proc(text: string, col: int) -> int {
	i := col
	for i > 0 {
		prev := char_start(text, i - 1)
		if !is_blank(text[prev]) {
			break
		}
		i = prev
	}
	if i == 0 {
		return 0
	}
	class := class_at(text, char_start(text, i - 1))
	for i > 0 {
		prev := char_start(text, i - 1)
		if class_at(text, prev) != class {
			break
		}
		i = prev
	}
	return i
}

/*
paste_parts splits pasted text into the parts of insert_parts. A line break is "\n", "\r\n" or
"\r". The other control characters (C0, DEL, C1) and the bytes that are not valid UTF-8 are
dropped: a paste inserts only what typing can insert. The parts live in the temp allocator.
*/
paste_parts :: proc(text: string) -> []string {
	parts := make([dynamic]string, context.temp_allocator)
	part := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(text); {
		r, size := utf8.decode_rune_in_string(text[i:])
		switch {
		case r == '\n' || r == '\r':
			append(&parts, strings.clone(strings.to_string(part), context.temp_allocator))
			strings.builder_reset(&part)
			if r == '\r' && i + 1 < len(text) && text[i + 1] == '\n' {
				size = 2
			}
		case r == utf8.RUNE_ERROR && size == 1, r < 0x20, r >= 0x7f && r <= 0x9f:
		case:
			strings.write_string(&part, text[i:][:size])
		}
		i += size
	}
	append(&parts, strings.to_string(part))
	return parts[:]
}
