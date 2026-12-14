// vinegar: the binary. Screens, the session of directory buffers, listing, $EDITOR (spec section 3).
package main

import "core:fmt"
import "core:os"
import "vinegar:term"

// With -define:VINEGAR_TEST_HOOKS=true, vinegar reads VINEGAR_CRASH and crashes on purpose after
// it enters raw mode. tests/restore.sh uses this. Normal builds have no hooks.
TEST_HOOKS :: #config(VINEGAR_TEST_HOOKS, false)

// Until the viewer exists (roadmap phase 1).
PLACEHOLDER :: "vinegar: terminal layer only (roadmap phase 1). Press q to quit."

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

	term.write(PLACEHOLDER)
	buf: [64]u8
	for {
		n, ok := term.read(buf[:])
		if !ok {
			return
		}
		for b in buf[:n] {
			if b == 'q' {
				return
			}
		}
	}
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
