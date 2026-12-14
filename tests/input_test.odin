// Key decoding (spec 8.3): UTF-8, escape sequences, the Esc timeout, bracketed paste.
package tests

import "core:testing"
import "vinegar:term"

@(private = "file")
Decode_Case :: struct {
	name:       string,
	input:      string,
	at_timeout: bool,
	want:       term.Key,
	size:       int, // 0: the key is incomplete, decode waits for more bytes
}

@(private = "file")
decode_cases := [?]Decode_Case {
	// Characters
	{"ascii", "a", false, {kind = .Rune, r = 'a'}, 1},
	{"one key at a time", "jk", false, {kind = .Rune, r = 'j'}, 1},
	{"space", " ", false, {kind = .Rune, r = ' '}, 1},
	{"two-byte UTF-8", "é", false, {kind = .Rune, r = 'é'}, 2},
	{"four-byte UTF-8", "🍷", false, {kind = .Rune, r = '🍷'}, 4},
	{"incomplete UTF-8 waits", "\xf0\x9f", false, {}, 0},
	{"incomplete UTF-8 at the timeout", "\xf0\x9f", true, {kind = .Unknown}, 1},
	{"invalid byte", "\xff", false, {kind = .Unknown}, 1},
	{"lone continuation byte", "\x80", false, {kind = .Unknown}, 1},
	{"8-bit CSI byte", "\x9b", false, {kind = .Unknown}, 1},
	{"C1 character", "\u009b", false, {kind = .Unknown}, 2},

	// Control keys
	{"Enter", "\r", false, {kind = .Enter}, 1},
	{"Backspace", "\x7f", false, {kind = .Backspace}, 1},
	{"Ctrl-r", "\x12", false, {kind = .Ctrl, r = 'r'}, 1},
	{"Ctrl-l", "\x0c", false, {kind = .Ctrl, r = 'l'}, 1},
	{"Ctrl-w", "\x17", false, {kind = .Ctrl, r = 'w'}, 1},
	{"Ctrl-u", "\x15", false, {kind = .Ctrl, r = 'u'}, 1},
	{"Ctrl-a", "\x01", false, {kind = .Ctrl, r = 'a'}, 1},
	{"Ctrl-z", "\x1a", false, {kind = .Ctrl, r = 'z'}, 1},
	{"Tab is Ctrl-i", "\t", false, {kind = .Ctrl, r = 'i'}, 1},
	{"newline is Ctrl-j", "\n", false, {kind = .Ctrl, r = 'j'}, 1},
	{"Ctrl-h", "\x08", false, {kind = .Ctrl, r = 'h'}, 1},
	{"Ctrl-@", "\x00", false, {kind = .Ctrl, r = '@'}, 1},
	{"Ctrl-backslash", "\x1c", false, {kind = .Ctrl, r = '\\'}, 1},
	{"Ctrl-_", "\x1f", false, {kind = .Ctrl, r = '_'}, 1},

	// Esc and the timeout
	{"lone Esc waits", "\x1b", false, {}, 0},
	{"lone Esc at the timeout", "\x1b", true, {kind = .Esc}, 1},
	{"Esc Esc", "\x1b\x1b", false, {kind = .Esc}, 1},
	{"Alt-j", "\x1bj", false, {kind = .Unknown}, 2},
	{"Alt-é", "\x1bé", false, {kind = .Unknown}, 3},
	{"Alt and incomplete UTF-8 waits", "\x1b\xc3", false, {}, 0},
	{"Alt-Enter", "\x1b\r", false, {kind = .Unknown}, 2},

	// CSI and SS3: arrows, function keys
	{"up arrow", "\x1b[A", false, {kind = .Unknown}, 3},
	{"up arrow, then a key", "\x1b[Aj", false, {kind = .Unknown}, 3},
	{"Ctrl-right", "\x1b[1;5C", false, {kind = .Unknown}, 6},
	{"F5", "\x1b[15~", false, {kind = .Unknown}, 5},
	{"Delete", "\x1b[3~", false, {kind = .Unknown}, 4},
	{"F1, SS3", "\x1bOP", false, {kind = .Unknown}, 3},
	{"incomplete CSI waits", "\x1b[1;5", false, {}, 0},
	{"incomplete CSI at the timeout", "\x1b[1;5", true, {kind = .Unknown}, 5},
	{"CSI alone waits", "\x1b[", false, {}, 0},
	{"CSI alone at the timeout", "\x1b[", true, {kind = .Unknown}, 2},
	{"incomplete SS3 at the timeout", "\x1bO", true, {kind = .Unknown}, 2},
	{"CSI broken by Esc", "\x1b[1\x1b", false, {kind = .Unknown}, 3},

	// Strings: OSC and DCS, ended by BEL or ST
	{"OSC with BEL", "\x1b]11;rgb:0/0/0\x07j", false, {kind = .Unknown}, 15},
	{"OSC with ST", "\x1b]11;rgb:0/0/0\x1b\\j", false, {kind = .Unknown}, 16},
	{"DCS with ST", "\x1bP1$r0m\x1b\\", false, {kind = .Unknown}, 9},
	{"incomplete OSC waits", "\x1b]11;rgb", false, {}, 0},

	// Bracketed paste
	{"paste", "\x1b[200~hello\x1b[201~", false, {kind = .Paste, text = "hello"}, 17},
	{"empty paste", "\x1b[200~\x1b[201~", false, {kind = .Paste, text = ""}, 12},
	{"paste, then a key", "\x1b[200~x\x1b[201~j", false, {kind = .Paste, text = "x"}, 13},
	{"paste keeps control bytes", "\x1b[200~a\nb\x1b[A\x1b[201~", false, {kind = .Paste, text = "a\nb\x1b[A"}, 18},
	{"incomplete paste waits", "\x1b[200~abc", false, {}, 0},
	{"incomplete paste waits at the timeout", "\x1b[200~abc", true, {}, 0},
	{"paste start alone waits", "\x1b[200~", true, {}, 0},
	{"paste end alone is a sequence", "\x1b[201~", false, {kind = .Unknown}, 6},
}

@(test)
decode_table :: proc(t: ^testing.T) {
	for c in decode_cases {
		key, size := term.decode(transmute([]u8)c.input, c.at_timeout)
		testing.expectf(t, size == c.size, "%s: size %d, want %d", c.name, size, c.size)
		if c.size == 0 {
			continue
		}
		testing.expectf(t, key == c.want, "%s: key %v, want %v", c.name, key, c.want)
	}
}

// A stream as a person types it: the keys come out in order, and a final lone Esc needs the
// timeout.
@(test)
decode_stream :: proc(t: ^testing.T) {
	input := "ifoo\x7f\x1b[200~a b\x1b[201~\r\x1b[B\x12\x1b"
	want := [?]term.Key {
		{kind = .Rune, r = 'i'},
		{kind = .Rune, r = 'f'},
		{kind = .Rune, r = 'o'},
		{kind = .Rune, r = 'o'},
		{kind = .Backspace},
		{kind = .Paste, text = "a b"},
		{kind = .Enter},
		{kind = .Unknown},
		{kind = .Ctrl, r = 'r'},
	}
	buf := transmute([]u8)input
	for w, i in want {
		key, size := term.decode(buf, false)
		if !testing.expectf(t, size > 0 && key == w, "key %d: %v (size %d), want %v", i, key, size, w) {
			return
		}
		buf = buf[size:]
	}
	_, size := term.decode(buf, false)
	testing.expectf(t, size == 0, "the final Esc must wait, got size %d", size)
	key, esc_size := term.decode(buf, true)
	testing.expectf(t, key.kind == .Esc && esc_size == 1, "the final Esc at the timeout: %v, size %d", key, esc_size)
}

// Every input of one to three bytes, with and without the timeout: decode never reads past the
// input, never returns a size of 0 at the timeout unless a paste is open, and a printable key is
// never a control character.
@(test)
decode_all_short_inputs :: proc(t: ^testing.T) {
	buf: [3]u8
	for n in 1 ..= 3 {
		limit := 1 << uint(8 * n)
		for v in 0 ..< limit {
			for i in 0 ..< n {
				buf[i] = u8(v >> uint(8 * i))
			}
			for at_timeout in ([2]bool{false, true}) {
				key, size := term.decode(buf[:n], at_timeout)
				if !testing.expectf(t, size <= n, "%q: size %d is past the input", string(buf[:n]), size) {
					return
				}
				if at_timeout && !testing.expectf(t, size > 0, "%q: incomplete at the timeout", string(buf[:n])) {
					return
				}
				if key.kind == .Rune {
					control := key.r < 0x20 || (key.r >= 0x7f && key.r <= 0x9f)
					if !testing.expectf(t, !control, "%q: control character %U as a printable key", string(buf[:n]), key.r) {
						return
					}
				}
			}
		}
	}
}
