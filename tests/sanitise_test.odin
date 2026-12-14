// The sanitising rule (spec 8.4) and locked names (spec 4.3), with hostile names.
package tests

import "core:math/rand"
import "core:testing"
import "core:unicode/utf8"
import "vinegar:term"

@(private = "file")
Sanitise_Case :: struct {
	name:  string,
	input: string,
	want:  string,
	clean: bool,
}

@(private = "file")
sanitise_cases := [?]Sanitise_Case {
	{"empty", "", "", true},
	{"ascii", "notes.txt", "notes.txt", true},
	{"utf-8", "café — 日本語 🍷", "café — 日本語 🍷", true},
	{"real U+FFFD", "a�b", "a�b", true},
	{"U+00A0, after C1", "a b", "a b", true},
	{"space and tilde", " ~ ", " ~ ", true},

	// Escape sequences: ESC becomes ?, so the rest is plain text.
	{"CSI colour", "\x1b[31mred", "?[31mred", false},
	{"CSI clear screen", "\x1b[2J", "?[2J", false},
	{"OSC title, BEL", "\x1b]0;pwned\x07x", "?]0;pwned?x", false},
	{"OSC 52 clipboard, ST", "\x1b]52;c;cm0gLXJmIH4=\x1b\\", "?]52;c;cm0gLXJmIH4=?\\", false},
	{"alternate screen off", "\x1b[?1049l", "?[?1049l", false},

	// C0, DEL and C1. A C1 character is two bytes in UTF-8 and becomes one ?.
	{"NUL", "a\x00b", "a?b", false},
	{"newline, tab, CR", "a\nb\tc\rd", "a?b?c?d", false},
	{"backspace hides text", "evil\x08\x08\x08\x08good", "evil????good", false},
	{"DEL", "a\x7fb", "a?b", false},
	{"C1 CSI, U+009B", "\u009b2J", "?2J", false},
	{"C1 OSC, U+009D", "\u009d0;t\u009c", "?0;t?", false},
	{"C1 first, U+0080", "a\u0080b", "a?b", false},

	// Invalid UTF-8: each bad byte becomes ?.
	{"lone 0x9b byte", "a\x9bb", "a?b", false},
	{"lone continuation byte", "a\x80b", "a?b", false},
	{"overlong slash", "\xc0\xaf", "??", false},
	{"overlong NUL", "\xc0\x80", "??", false},
	{"surrogate", "\xed\xa0\x80", "???", false},
	{"truncated at the end", "a\xe2\x82", "a??", false},
	{"truncated, then text", "\xe2\x82x", "??x", false},
	{"above U+10FFFF", "\xf4\x90\x80\x80", "????", false},
	{"0xff", "a\xffb", "a?b", false},
}

@(test)
sanitise_table :: proc(t: ^testing.T) {
	for c in sanitise_cases {
		got := term.sanitise(c.input)
		defer delete(got)
		testing.expectf(t, got == c.want, "%s: sanitise(%q) = %q, want %q", c.name, c.input, got, c.want)
		testing.expectf(t, term.is_clean(c.input) == c.clean, "%s: is_clean(%q) = %v, want %v", c.name, c.input, !c.clean, c.clean)
	}
}

// Every string of one or two bytes: the output is clean, has no byte below 0x20 and no 0x7f,
// and a clean input does not change. Two bytes cover every C1 character (0xc2 0x80 to 0xc2 0x9f).
@(test)
sanitise_all_short_strings :: proc(t: ^testing.T) {
	buf: [2]u8
	for n in 1 ..= 2 {
		limit := 1 << uint(8 * n)
		for v in 0 ..< limit {
			buf[0] = u8(v & 0xff)
			buf[1] = u8(v >> 8)
			s := string(buf[:n])
			if !check_sanitised(t, s) {
				return
			}
		}
	}
}

// Random strings of 1 to 12 bytes, with a fixed seed. More weight on the bytes of escape
// sequences and UTF-8 lead bytes.
@(test)
sanitise_random_strings :: proc(t: ^testing.T) {
	state := rand.create(20261213)
	context.random_generator = rand.default_random_generator(&state)
	interesting := [?]u8{0x1b, '[', ']', 0x07, 0x9b, 0x9c, 0x9d, 0xc2, 0xe2, 0xed, 0xf0, 0xf4, 0x80, 0xbf, 'a'}
	buf: [12]u8
	for _ in 0 ..< 100_000 {
		n := 1 + rand.int_max(len(buf))
		for i in 0 ..< n {
			buf[i] = interesting[rand.int_max(len(interesting))] if rand.int_max(2) == 0 else u8(rand.int_max(256))
		}
		if !check_sanitised(t, string(buf[:n])) {
			return
		}
	}
}

@(private = "file")
check_sanitised :: proc(t: ^testing.T, s: string) -> bool {
	got := term.sanitise(s)
	defer delete(got)
	ok := true
	ok &&= testing.expectf(t, utf8.valid_string(got), "sanitise(%q) = %q is not valid UTF-8", s, got)
	ok &&= testing.expectf(t, term.is_clean(got), "sanitise(%q) = %q is not clean", s, got)
	// The spec's definition, written again here, so that a bug in term.is_clean cannot hide itself.
	for r in got {
		control := r < 0x20 || (r >= 0x7f && r <= 0x9f)
		ok &&= testing.expectf(t, !control, "sanitise(%q) = %q has control character %U", s, got, r)
	}
	if term.is_clean(s) {
		ok &&= testing.expectf(t, got == s, "clean %q changed to %q", s, got)
	}
	return ok
}
