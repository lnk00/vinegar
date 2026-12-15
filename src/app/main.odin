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
// it enters raw mode, and the right of the status row shows the last key and the size.
// tests/terminal.sh uses this. Normal builds have no hooks.
TEST_HOOKS :: #config(VINEGAR_TEST_HOOKS, false)

main :: proc() {
	context.assertion_failure_proc = term.assertion_failure

	dir, err := start_dir()
	if err != "" {
		fmt.eprintfln("vinegar: %s", err)
		os.exit(1)
	}
	defer delete(dir)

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
	dir = absolute(arg, working_dir(context.temp_allocator))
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
working_dir returns $PWD when it names the current directory, as the shell keeps it: with the
symlinks I went through. Else it returns the path from getcwd, which has them resolved.
*/
working_dir :: proc(allocator := context.allocator) -> string {
	dot, pwd_st: linux.Stat
	pwd := os.get_env("PWD", allocator)
	if strings.has_prefix(pwd, "/") &&
	   linux.stat(".", &dot) == .NONE &&
	   linux.stat(strings.clone_to_cstring(pwd, context.temp_allocator), &pwd_st) == .NONE &&
	   dot.dev == pwd_st.dev &&
	   dot.ino == pwd_st.ino {
		return pwd
	}
	cwd, _ := os.get_working_directory(allocator)
	return cwd
}

// absolute returns path made absolute from cwd, and cleaned. It allocates the result.
absolute :: proc(path, cwd: string, allocator := context.allocator) -> string {
	full := path if strings.has_prefix(path, "/") else join_path(cwd, path, context.temp_allocator)
	clean, _ := filepath.clean(full, allocator)
	return clean
}

run :: proc(dir: string) {
	a: App
	a.session.home = strings.clone(os.get_env("HOME", context.temp_allocator))
	defer app_destroy(&a)
	open_dir(&a, dir)

	height, width := term.size()
	last_buf: [256]u8
	last := "none"
	for {
		free_all(context.temp_allocator)
		frame := app_frame(&a, height - 2)
		when TEST_HOOKS {
			frame.status_right = fmt.tprintf("last key: %s  size: %d rows, %d columns", last, height, width)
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
			switch action in handle_key(&a, e) {
			case Quit:
				return
			case Edit:
				edit(&a, action.path)
			}
		}
	}
}

/*
edit opens path in $VISUAL, else $EDITOR, else vi (spec 7.7). The path is the argument $1 of
the shell, never a part of the command text (rule S6). After the editor, an unchanged buffer is
read again, because the editor can change the directory.
*/
edit :: proc(a: ^App, path: string) {
	cmd := os.get_env("VISUAL", context.temp_allocator)
	if cmd == "" {
		cmd = os.get_env("EDITOR", context.temp_allocator)
	}
	if cmd == "" {
		cmd = "vi"
	}
	script := strings.clone_to_cstring(strings.concatenate({cmd, ` "$1"`}, context.temp_allocator), context.temp_allocator)
	argv := []cstring{"sh", "-c", script, "vinegar", strings.clone_to_cstring(path, context.temp_allocator), nil}
	status := term.hand_over("/bin/sh", argv)
	switch status {
	case 0:
	case -1:
		say(a, "cannot start %s", cmd)
	case:
		say(a, "%s exited with status %d", cmd, status)
	}
	if b := a.current; !editor.changed(b) {
		if err := list(&a.session, b); err != .NONE {
			say(a, "cannot read %s: %s", b.dir, errno_message(err))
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
