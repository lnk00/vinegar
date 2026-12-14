package term

import "base:intrinsics"
import "core:bytes"
import "core:sys/linux"
import "core:unicode/utf8"

// A lone Esc is the Esc key when no other byte follows within this time (spec 8.3).
ESC_TIMEOUT_MS :: 25

Key_Kind :: enum u8 {
	None,
	Rune,      // A printable character, in `r`
	Ctrl,      // Ctrl and the character in `r`: 'a' to 'z', '@', '\\', ']', '^' or '_'
	Enter,
	Esc,
	Backspace,
	Paste,     // Bracketed paste. The text is in `text`, without changes.
	Unknown,   // A key that vinegar does not use: arrows, function keys, Alt keys, bad bytes
}

Key :: struct {
	kind: Key_Kind,
	r:    rune,
	// Paste only. It points into the input buffer and is valid until the next read_event.
	text: string,
}

Resize :: struct {
	rows, cols: int,
}

Event :: union {
	Key,
	Resize,
}

@(private)
PASTE_START :: "\x1b[200~"
@(private)
PASTE_END :: "\x1b[201~"

/*
decode reads one key from the start of buf. It does no I/O.

It returns size 0 when buf holds only the start of a key and more bytes can complete it.
`at_timeout` is true when no byte came within ESC_TIMEOUT_MS: then a lone Esc is the Esc key,
and an incomplete sequence is an Unknown key. A bracketed paste waits for its end marker,
even at the timeout.
*/
decode :: proc(buf: []u8, at_timeout: bool) -> (key: Key, size: int) {
	if len(buf) == 0 {
		return {}, 0
	}
	b := buf[0]
	switch {
	case b == 0x1b:
		return decode_escape(buf, at_timeout)
	case b == '\r':
		return {kind = .Enter}, 1
	case b == 0x7f:
		return {kind = .Backspace}, 1
	case b >= 0x01 && b <= 0x1a:
		return {kind = .Ctrl, r = rune('a' + b - 1)}, 1
	case b < 0x20:
		// 0x00 and 0x1c to 0x1f: Ctrl-@, Ctrl-\, Ctrl-], Ctrl-^, Ctrl-_
		return {kind = .Ctrl, r = rune(b + 0x40)}, 1
	case b < 0x80:
		return {kind = .Rune, r = rune(b)}, 1
	}

	if !utf8.full_rune(buf) {
		if at_timeout {
			return {kind = .Unknown}, 1
		}
		return {}, 0
	}
	r, n := utf8.decode_rune(buf)
	if r == utf8.RUNE_ERROR && n == 1 {
		return {kind = .Unknown}, 1
	}
	if r >= 0x80 && r <= 0x9f {
		// C1 control characters are not printable.
		return {kind = .Unknown}, n
	}
	return {kind = .Rune, r = r}, n
}

@(private)
decode_escape :: proc(buf: []u8, at_timeout: bool) -> (key: Key, size: int) {
	if len(buf) == 1 {
		if at_timeout {
			return {kind = .Esc}, 1
		}
		return {}, 0
	}

	switch buf[1] {
	case 0x1b:
		// Esc twice: the first one is the Esc key. The second one starts the next key.
		return {kind = .Esc}, 1

	case '[':
		// CSI: parameter bytes 0x30 to 0x3f, intermediate bytes 0x20 to 0x2f, one final byte
		// 0x40 to 0x7e.
		for i in 2 ..< len(buf) {
			c := buf[i]
			if c >= 0x20 && c <= 0x3f {
				continue
			}
			if c < 0x40 || c > 0x7e {
				// Not a CSI byte: drop the part before it.
				return {kind = .Unknown}, i
			}
			size = i + 1
			if string(buf[:size]) == PASTE_START {
				return decode_paste(buf)
			}
			return {kind = .Unknown}, size
		}
		return incomplete(buf, at_timeout)

	case 'O':
		// SS3: one final byte. Some terminals send it for F1 to F4 and the arrows.
		if len(buf) < 3 {
			return incomplete(buf, at_timeout)
		}
		return {kind = .Unknown}, 3

	case ']', 'P', '_', '^', 'X':
		// OSC, DCS, APC, PM, SOS: a string that ends with BEL or ST (Esc \).
		for i in 2 ..< len(buf) {
			if buf[i] == 0x07 {
				return {kind = .Unknown}, i + 1
			}
			if buf[i] == 0x1b && i + 1 < len(buf) && buf[i + 1] == '\\' {
				return {kind = .Unknown}, i + 2
			}
		}
		return incomplete(buf, at_timeout)
	}

	// Esc and a key in the same read: an Alt key (spec 8.3).
	_, n := decode(buf[1:], at_timeout)
	if n == 0 {
		return {}, 0
	}
	return {kind = .Unknown}, 1 + n
}

@(private)
decode_paste :: proc(buf: []u8) -> (key: Key, size: int) {
	start := len(PASTE_START)
	end := bytes.index(buf[start:], transmute([]u8)string(PASTE_END))
	if end < 0 {
		// The paste ends only with its marker, even at the timeout.
		return {}, 0
	}
	text := string(buf[start:][:end])
	return {kind = .Paste, text = text}, start + end + len(PASTE_END)
}

@(private)
incomplete :: proc(buf: []u8, at_timeout: bool) -> (key: Key, size: int) {
	if at_timeout {
		return {kind = .Unknown}, len(buf)
	}
	return {}, 0
}

// Bytes read from stdin and not yet decoded. `consumed` bytes at the start belong to the key
// that read_event returned last. The next call removes them.
@(private)
pending: [dynamic]u8
@(private)
consumed: int

// Set by the SIGWINCH handler. Access it only with atomics.
@(private)
resized: bool

/*
read_event waits for the next key or window size change. It returns false at the end of the
input or on an error.
*/
read_event :: proc() -> (event: Event, ok: bool) {
	remove_range(&pending, 0, consumed)
	consumed = 0

	at_timeout := false
	for {
		if intrinsics.atomic_exchange(&resized, false) {
			rows, cols := size()
			return Resize{rows, cols}, true
		}
		if len(pending) > 0 {
			key, n := decode(pending[:], at_timeout)
			if n > 0 {
				consumed = n
				return key, true
			}
		}

		// While a key is incomplete, wait ESC_TIMEOUT_MS for the rest. After one timeout,
		// only a paste can still be incomplete, and it waits for its end marker.
		timeout: i32 = -1
		if len(pending) > 0 && !at_timeout {
			timeout = ESC_TIMEOUT_MS
		}
		fds := [1]linux.Poll_Fd{{fd = STDIN, events = {.IN}}}
		ready, poll_err := linux.poll(fds[:], timeout)
		if poll_err == .EINTR {
			continue
		}
		if poll_err != .NONE {
			return nil, false
		}
		if ready == 0 {
			at_timeout = true
			continue
		}

		chunk: [4096]u8
		n, read_err := linux.read(STDIN, chunk[:])
		if read_err == .EINTR || read_err == .EAGAIN {
			continue
		}
		if read_err != .NONE || n == 0 {
			return nil, false
		}
		append(&pending, ..chunk[:n])
		at_timeout = false
	}
}

/*
size returns the terminal size. It returns 24 rows and 80 columns if the size is unknown.
*/
size :: proc() -> (rows, cols: int) {
	// struct winsize of <asm-generic/termios.h>. core:sys/linux does not have it.
	Winsize :: struct {
		rows, cols, x_pixels, y_pixels: u16,
	}
	ws: Winsize
	ret := linux.ioctl(STDOUT, linux.TIOCGWINSZ, uintptr(&ws))
	if int(ret) < 0 || ws.rows == 0 || ws.cols == 0 {
		return 24, 80
	}
	return int(ws.rows), int(ws.cols)
}

@(private)
on_resize :: proc "c" (sig: linux.Signal) {
	intrinsics.atomic_store(&resized, true)
}
