// vinegar: the binary. Screens, the session of directory buffers, listing, $EDITOR (spec section 3).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import "vinegar:term"

// With -define:VINEGAR_TEST_HOOKS=true, vinegar reads VINEGAR_CRASH and crashes on purpose after
// it enters raw mode. tests/terminal.sh uses this. Normal builds have no hooks.
TEST_HOOKS :: #config(VINEGAR_TEST_HOOKS, false)

main :: proc() {
	context.assertion_failure_proc = term.assertion_failure

	if err := term.enter(); err != .None {
		fmt.eprintfln("vinegar: %s", term.error_message[err])
		os.exit(1)
	}
	defer term.leave()

	when TEST_HOOKS {
		crash_on_request()
	}

	demo()
}

/*
Until the listing exists (roadmap phase 1), vinegar shows sample lines, to check the frame by
hand: the styles, the scroll, a long line, a locked name, the cursor shapes. Keys: j k move,
g and G go to the first and last line, h l move in the line, i shows the insert cursor, Esc
goes back, q quits. The status row shows the last key and the size.
*/
demo :: proc() {
	rows := make([dynamic]term.Row)
	defer delete(rows)
	append(&rows, term.Row{text = "src/", style = .Dir})
	append(&rows, term.Row{text = "config/", style = .Symlink, suffix = " → ../dotfiles/config"})
	append(&rows, term.Row{text = "notes.txt"})
	append(&rows, term.Row{text = "locked\x1b[2Jname\xff", style = .Dim})
	long := strings.repeat("a-very-long-file-name-", 12)
	defer delete(long)
	append(&rows, term.Row{text = long})
	names := make([dynamic]string)
	defer {
		for name in names {
			delete(name)
		}
		delete(names)
	}
	for i in 1 ..= 200 {
		name := fmt.aprintf("file-%03d.txt", i)
		append(&names, name)
		append(&rows, term.Row{text = name})
	}

	frame := term.Frame {
		title = "~/demo/ [+]",
		rows  = rows[:],
	}
	height, width := term.size()
	insert := false
	last_buf: [256]u8
	last := "none"
	for {
		free_all(context.temp_allocator)
		frame.cursor_shape = .Bar if insert else .Block
		frame.status = fmt.tprintf("%s  last key: %s", "INSERT" if insert else "NORMAL", last)
		frame.status_right = fmt.tprintf("size: %d rows, %d columns", height, width)
		term.draw(&frame)

		event, ok := term.read_event()
		if !ok {
			return
		}
		switch e in event {
		case term.Resize:
			height, width = e.rows, e.cols
		case term.Key:
			last = describe(last_buf[:], e)
			text := rows[frame.cursor_line].text
			#partial switch e.kind {
			case .Esc:
				insert = false
			case .Rune:
				switch e.r {
				case 'q':
					return
				case 'i':
					insert = true
				case 'j':
					frame.cursor_line = min(frame.cursor_line + 1, len(rows) - 1)
					frame.cursor_byte = 0
				case 'k':
					frame.cursor_line = max(frame.cursor_line - 1, 0)
					frame.cursor_byte = 0
				case 'g':
					frame.cursor_line, frame.cursor_byte = 0, 0
				case 'G':
					frame.cursor_line, frame.cursor_byte = len(rows) - 1, 0
				case 'l':
					if frame.cursor_byte < len(text) {
						_, size := utf8.decode_rune_in_string(text[frame.cursor_byte:])
						frame.cursor_byte += size
					}
				case 'h':
					if frame.cursor_byte > 0 {
						_, size := utf8.decode_last_rune_in_string(text[:frame.cursor_byte])
						frame.cursor_byte -= size
					}
				}
			}
		}
	}
}

describe :: proc(buf: []u8, key: term.Key) -> string {
	#partial switch key.kind {
	case .Rune:
		return fmt.bprintf(buf, "%c", key.r)
	case .Ctrl:
		return fmt.bprintf(buf, "Ctrl-%c", key.r)
	case .Paste:
		return fmt.bprintf(buf, "paste of %d bytes: %s", len(key.text), key.text)
	}
	return fmt.bprintf(buf, "%v", key.kind)
}

// VINEGAR_CRASH=assert fails an assertion. VINEGAR_CRASH=bounds fails a bounds check.
crash_on_request :: proc() {
	switch os.get_env("VINEGAR_CRASH", context.temp_allocator) {
	case "assert":
		assert(false, "forced by VINEGAR_CRASH=assert")
	case "bounds":
		values := []int{1, 2, 3}
		// A value known only at run time, so the compiler cannot check the index.
		index := len(os.args) + 3
		fmt.println(values[index])
	}
}
