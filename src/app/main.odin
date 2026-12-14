// vinegar: the binary. Screens, the session of directory buffers, listing, $EDITOR (spec section 3).
package main

import "core:fmt"
import "core:os"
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

	// Until the viewer exists (roadmap phase 1), the screen shows the last key, to check the
	// key decoding by hand.
	rows, cols := term.size()
	last_buf: [256]u8
	last := "none"
	for {
		free_all(context.temp_allocator)
		term.draw_lines(
			{
				"vinegar: terminal layer only (roadmap phase 1). Press q to quit.",
				fmt.tprintf("size: %d rows, %d columns", rows, cols),
				fmt.tprintf("last key: %s", last),
			},
		)

		event, ok := term.read_event()
		if !ok {
			return
		}
		switch e in event {
		case term.Resize:
			rows, cols = e.rows, e.cols
		case term.Key:
			if e.kind == .Rune && e.r == 'q' {
				return
			}
			last = describe(last_buf[:], e)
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
