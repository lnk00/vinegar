// vinegar: the binary. Screens, the session of directory buffers, listing, $EDITOR (spec section 3).
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/linux"
import "vinegar:editor"
import "vinegar:term"

// With -define:VINEGAR_TEST_HOOKS=true, vinegar reads VINEGAR_CRASH and crashes on purpose after
// it enters raw mode, and the status row shows the last key and the size. tests/terminal.sh uses
// this. Normal builds have no hooks.
TEST_HOOKS :: #config(VINEGAR_TEST_HOOKS, false)

main :: proc() {
	context.assertion_failure_proc = term.assertion_failure

	dir, err := start_dir()
	if err != "" {
		fmt.eprintfln("vinegar: %s", err)
		os.exit(1)
	}

	if err := term.enter(); err != .None {
		fmt.eprintfln("vinegar: %s", term.error_message[err])
		os.exit(1)
	}
	defer term.leave()

	when TEST_HOOKS {
		crash_on_request()
	}

	run(dir)
}

/*
start_dir returns the directory to show: the first argument, or the current directory. The path
is absolute and cleaned. Symlinks in it are not resolved (spec 4.1).
*/
start_dir :: proc() -> (dir: string, err: string) {
	arg := os.args[1] if len(os.args) > 1 else "."
	path := arg
	if !strings.has_prefix(arg, "/") {
		cwd, cwd_err := os.get_working_directory(context.temp_allocator)
		if cwd_err != nil {
			return "", "cannot read the current directory"
		}
		path = join_path(cwd, arg, context.temp_allocator)
	}
	dir, _ = filepath.clean(path)
	st: linux.Stat
	if stat_err := linux.stat(strings.clone_to_cstring(dir, context.temp_allocator), &st); stat_err != .NONE {
		delete(dir)
		return "", fmt.tprintf("%s: %s", arg, errno_message(stat_err))
	}
	if !linux.S_ISDIR(st.mode) {
		delete(dir)
		return "", fmt.tprintf("%s: not a directory", arg)
	}
	return dir, ""
}

/*
run shows the directory until q. Until the keys of phase 1 exist: j k move, g and G go to the
first and last line.
*/
run :: proc(dir: string) {
	s: Session
	s.home = strings.clone(os.get_env("HOME", context.temp_allocator))
	defer session_destroy(&s)
	b := editor.Buffer {
		dir = dir,
	}
	defer editor.buffer_destroy(&b)

	message_buf: [512]u8
	message := ""
	if err := list(&s, &b); err != .NONE {
		message = fmt.bprintf(message_buf[:], "cannot read %s: %s", b.dir, errno_message(err))
	}

	height, width := term.size()
	last_buf: [256]u8
	last := "none"
	for {
		free_all(context.temp_allocator)
		rows, top := view(&s, &b, height - 2, context.temp_allocator)
		b.top = top
		frame := term.Frame {
			title       = title(&s, &b, context.temp_allocator),
			rows        = rows,
			status      = fmt.tprintf("NORMAL  %s", message),
			cursor_line = b.cursor[0] - top,
			cursor_byte = b.cursor[1],
		}
		when TEST_HOOKS {
			frame.status = fmt.tprintf("NORMAL  last key: %s", last)
			frame.status_right = fmt.tprintf("size: %d rows, %d columns", height, width)
		}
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
			if e.kind != .Rune {
				continue
			}
			switch e.r {
			case 'q':
				return
			case 'j':
				b.cursor = {min(b.cursor[0] + 1, max(len(b.lines) - 1, 0)), 0}
			case 'k':
				b.cursor = {max(b.cursor[0] - 1, 0), 0}
			case 'g':
				b.cursor = {0, 0}
			case 'G':
				b.cursor = {max(len(b.lines) - 1, 0), 0}
			}
		}
	}
}

errno_message :: proc(err: linux.Errno) -> string {
	#partial switch err {
	case .EACCES:
		return "permission denied"
	case .ENOENT:
		return "no such file or directory"
	case .ENOTDIR:
		return "not a directory"
	case .ELOOP:
		return "too many levels of symlinks"
	}
	return fmt.tprintf("error %v", err)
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
