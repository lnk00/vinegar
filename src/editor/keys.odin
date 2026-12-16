package editor

import "core:strings"
import "core:unicode/utf8"
import "vinegar:term"

/*
The modes and the keys of spec 6. editor imports term only for its Key type: it calls no
procedure of term, so it does no I/O.

The keys that need the disk or the whole session (open an entry, go to the parent, show hidden
names, run a command) come back to the app as a Request.
*/

Mode :: enum u8 {
	Normal,
	Insert,
	Command,
}

State :: struct {
	mode:    Mode,
	pending: rune,            // 'g' after a first g, else 0
	command: strings.Builder, // the command line, without ':'
	// A message for the status row, for example "already at oldest change". The app shows it
	// and clears it.
	message: string,
}

// Enter and L: open the entry of the cursor line.
Open :: struct {}
// - and H: open the buffer of the parent directory.
Parent :: struct {}
// g.: show or hide the hidden entries.
Toggle_Hidden :: struct {}
// A command line, without ':'. The text is valid until the next key.
Run :: struct {
	command: string,
}
Request :: union {
	Open,
	Parent,
	Toggle_Hidden,
	Run,
}

state_destroy :: proc(s: ^State) {
	strings.builder_destroy(&s.command)
	s^ = {}
}

/*
handle_key runs one key on the buffer b. Keys outside spec 6 do nothing (G5): arrows, Alt keys,
a paste outside insert mode.
*/
handle_key :: proc(s: ^State, b: ^Buffer, key: term.Key) -> Request {
	switch s.mode {
	case .Normal:
		return normal_key(s, b, key)
	case .Insert:
		insert_key(s, b, key)
	case .Command:
		return command_key(s, key)
	}
	return nil
}

@(private = "file")
normal_key :: proc(s: ^State, b: ^Buffer, key: term.Key) -> Request {
	if s.pending == 'g' {
		s.pending = 0
		if key.kind == .Rune && key.r == 'g' {
			move(b, .First_Line)
		} else if key.kind == .Rune && key.r == '.' {
			return Toggle_Hidden{}
		}
		return nil
	}

	#partial switch key.kind {
	case .Enter:
		return Open{}
	case .Ctrl:
		// Ctrl-l: each key draws a full frame, so the redraw needs nothing more.
		if key.r == 'r' && !redo(b) {
			s.message = "already at newest change"
		}
	case .Rune:
		switch key.r {
		case 'h':
			move(b, .Left)
		case 'l':
			move(b, .Right)
		case 'w':
			move(b, .Word)
		case 'b':
			move(b, .Back)
		case 'e':
			move(b, .Word_End)
		case '0':
			move(b, .Line_Start)
		case '^':
			move(b, .First_Char)
		case '$':
			move(b, .Line_End)
		case 'j':
			move(b, .Down)
		case 'k':
			move(b, .Up)
		case 'G':
			move(b, .Last_Line)
		case 'g':
			s.pending = 'g'
		case 'i', 'a', 'I', 'A', 'o', 'O':
			begin_insert(s, b, key.r)
		case 'u':
			if !undo(b) {
				s.message = "already at oldest change"
			}
		case '-', 'H':
			return Parent{}
		case 'L':
			return Open{}
		case 'q':
			// As :q, so a stray q never drops changes.
			return Run{command = "q"}
		case ':':
			s.mode = .Command
			strings.builder_reset(&s.command)
		}
	}
	return nil
}

@(private = "file")
command_key :: proc(s: ^State, key: term.Key) -> Request {
	#partial switch key.kind {
	case .Esc:
		s.mode = .Normal
	case .Enter:
		s.mode = .Normal
		return Run{command = strings.to_string(s.command)}
	case .Backspace:
		// As in vim, Backspace on an empty command line leaves it.
		if strings.builder_len(s.command) == 0 {
			s.mode = .Normal
		} else {
			text := strings.to_string(s.command)
			_, size := utf8.decode_last_rune_in_string(text)
			resize(&s.command.buf, len(text) - size)
		}
	case .Rune:
		strings.write_rune(&s.command, key.r)
	}
	return nil
}
