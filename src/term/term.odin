/*
Terminal layer: raw mode, alternate screen, key decoding, drawing, resize (spec section 8).

The only package that writes to the terminal. Every string goes through the sanitising rule
(spec section 8.4) before it is written.
*/
package term

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

@(private)
STDIN :: 0
@(private)
STDOUT :: 1

Error :: enum {
	None,
	Not_A_Terminal,
	Get_Attributes_Failed,
	Set_Attributes_Failed,
	Signal_Setup_Failed,
}

error_message := [Error]string {
	.None                  = "",
	.Not_A_Terminal        = "stdin and stdout must be a terminal",
	.Get_Attributes_Failed = "cannot read the terminal settings",
	.Set_Attributes_Failed = "cannot put the terminal in raw mode",
	.Signal_Setup_Failed   = "cannot install the signal handlers",
}

// Sent by enter: the alternate screen (cleared by the terminal), bracketed paste, cursor at the
// top left.
@(private)
ENTER_SEQUENCE :: "\x1b[?1049h\x1b[?2004h\x1b[H"

// Sent by leave. It also turns off the modes that later steps turn on (colours, bracketed paste,
// cursor shape, hidden cursor), so that one place restores everything.
@(private)
LEAVE_SEQUENCE :: "\x1b[0m\x1b[?2004l\x1b[0 q\x1b[?25h\x1b[?1049l"

// The signals that end vinegar. Their handler restores the terminal, then the signal ends
// vinegar with its default action, so the exit status and the core dump do not change.
// The crash signals are here because a failed bounds check can trap (SIGILL on amd64, SIGTRAP
// on arm64) without a call to the assertion failure procedure.
@(private)
ending_signals := [?]linux.Signal {
	.SIGINT,
	.SIGTERM,
	.SIGHUP,
	.SIGQUIT,
	.SIGILL,
	.SIGTRAP,
	.SIGABRT,
	.SIGBUS,
	.SIGFPE,
	.SIGSEGV,
}

// The settings before enter. leave restores them.
@(private)
saved: posix.termios

// True between enter and leave. The signal handlers read it, so access it only with atomics.
@(private)
active: bool

/*
enter puts the terminal in raw mode and switches to the alternate screen. It installs the
handlers that restore the terminal on the signals of `ending_signals`.

Also set `context.assertion_failure_proc = term.assertion_failure` in main, and call leave
before a normal exit.
*/
enter :: proc() -> Error {
	if !posix.isatty(STDIN) || !posix.isatty(STDOUT) {
		return .Not_A_Terminal
	}
	if posix.tcgetattr(STDIN, &saved) != .OK {
		return .Get_Attributes_Failed
	}
	if !install_handlers() {
		return .Signal_Setup_Failed
	}

	// The flags of cfmakeraw(3).
	raw := saved
	raw.c_iflag -= {.IGNBRK, .BRKINT, .PARMRK, .ISTRIP, .INLCR, .IGNCR, .ICRNL, .IXON}
	raw.c_oflag -= {.OPOST}
	raw.c_lflag -= {.ECHO, .ECHONL, .ICANON, .ISIG, .IEXTEN}
	raw.c_cflag -= {.PARENB}
	// On Linux, CS8 is 0x30: all the bits of CSIZE. Odin's `.CS8` flag is one bit (0x20, the
	// value of CS7), so set the CSIZE mask instead.
	raw.c_cflag += posix.CSIZE
	raw.c_cc[.VMIN] = 1
	raw.c_cc[.VTIME] = 0

	// Set before the changes, so a signal during the changes restores the terminal. The screen
	// changes before the mode: when raw mode is visible (tests/terminal.sh waits for it), the
	// alternate screen is already on.
	intrinsics.atomic_store(&active, true)
	write_all(ENTER_SEQUENCE)
	if posix.tcsetattr(STDIN, .TCSAFLUSH, &raw) != .OK {
		leave()
		return .Set_Attributes_Failed
	}
	return .None
}

/*
leave restores the terminal: the modes of LEAVE_SEQUENCE, the normal screen, and the settings
from before enter. A second call does nothing. It is safe in a signal handler.
*/
leave :: proc "contextless" () {
	// Without the block, a signal could interrupt a restore after `active` is false. Its handler
	// would then skip the restore and end vinegar with the terminal half restored.
	mask := ending_mask()
	old: linux.Sig_Set
	linux.rt_sigprocmask(.SIG_BLOCK, &mask, &old)
	defer linux.rt_sigprocmask(.SIG_SETMASK, &old, nil)

	if !intrinsics.atomic_exchange(&active, false) {
		return
	}
	write_all(LEAVE_SEQUENCE)
	posix.tcsetattr(STDIN, .TCSANOW, &saved)
}

/*
assertion_failure restores the terminal, then runs Odin's default procedure, which prints the
message on the normal screen and traps.
*/
assertion_failure :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	leave()
	runtime.default_assertion_failure_proc(prefix, message, loc)
}

/*
draw_lines draws lines from the top of the screen, in one write. Each line goes through the
sanitising rule and is cut at the screen width, one column per character (spec 8.3). The rows
below the lines are cleared. A temporary frame: the viewer of phase 1 replaces it.
*/
draw_lines :: proc(lines: []string) {
	rows, cols := size()
	frame := strings.builder_make()
	defer strings.builder_destroy(&frame)
	clean := strings.builder_make()
	defer strings.builder_destroy(&clean)

	strings.write_string(&frame, "\x1b[H")
	for line, row in lines {
		if row >= rows {
			break
		}
		if row > 0 {
			strings.write_string(&frame, "\r\n")
		}
		strings.builder_reset(&clean)
		write_sanitised(&clean, line)
		col := 0
		for r in strings.to_string(clean) {
			if col >= cols {
				break
			}
			strings.write_rune(&frame, r)
			col += 1
		}
		strings.write_string(&frame, "\x1b[K")
	}
	strings.write_string(&frame, "\x1b[J")
	write_all(strings.to_string(frame))
}

@(private)
install_handlers :: proc() -> bool {
	// SIGWINCH only sets a flag. No RESTART: poll and read return EINTR, and read_event
	// returns the new size.
	resize_action: linux.Sig_Action
	resize_action.handler = on_resize
	if linux.rt_sigaction(.SIGWINCH, &resize_action, nil) != .NONE {
		return false
	}

	for sig in ending_signals {
		action: linux.Sig_Action
		action.handler = on_ending_signal
		// RESETHAND: in the handler, the action is the default again, for the second raise.
		action.flags = {.RESETHAND}
		// No other ending signal interrupts the handler.
		action.mask = ending_mask()
		if linux.rt_sigaction(sig, &action, nil) != .NONE {
			return false
		}
	}
	return true
}

@(private)
on_ending_signal :: proc "c" (sig: linux.Signal) {
	leave()
	// The signal stays blocked until the handler returns. Then the default action ends vinegar.
	linux.kill(linux.getpid(), sig)
}

@(private)
ending_mask :: proc "contextless" () -> (mask: linux.Sig_Set) {
	BITS :: 8 * size_of(uint)
	for sig in ending_signals {
		bit := uint(sig) - 1
		mask[bit / BITS] |= 1 << (bit % BITS)
	}
	return
}

@(private)
write_all :: proc "contextless" (s: string) -> bool {
	data := transmute([]u8)s
	for len(data) > 0 {
		n, err := linux.write(STDOUT, data)
		if err == .EINTR {
			continue
		}
		if err != .NONE {
			return false
		}
		data = data[n:]
	}
	return true
}
