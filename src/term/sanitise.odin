package term

import "core:strings"
import "core:unicode/utf8"

/*
is_clean reports whether s can be shown as it is: valid UTF-8 with no control character
(U+0000 to U+001F, U+007F, U+0080 to U+009F). A name that is not clean is locked (spec 4.3).
*/
is_clean :: proc(s: string) -> bool {
	for i := 0; i < len(s); {
		r, size := utf8.decode_rune_in_string(s[i:])
		if is_bad(r, size) {
			return false
		}
		i += size
	}
	return true
}

/*
write_sanitised appends s to b with the sanitising rule (spec 8.4): each byte that is not part of
valid UTF-8 becomes `?`, and each control character becomes `?`. The result never changes the
terminal state. Every text from the file system goes through it before it reaches the terminal.
*/
write_sanitised :: proc(b: ^strings.Builder, s: string) {
	for i := 0; i < len(s); {
		r, size := utf8.decode_rune_in_string(s[i:])
		if is_bad(r, size) {
			strings.write_byte(b, '?')
		} else {
			strings.write_string(b, s[i:][:size])
		}
		i += size
	}
}

/*
sanitise returns a new string, allocated with `allocator`, made by write_sanitised. The caller
frees it.
*/
sanitise :: proc(s: string, allocator := context.allocator) -> string {
	b := strings.builder_make(0, len(s), allocator)
	write_sanitised(&b, s)
	return strings.to_string(b)
}

// An invalid byte decodes as (RUNE_ERROR, 1). A real U+FFFD in the text has size 3, and is valid.
@(private)
is_bad :: proc(r: rune, size: int) -> bool {
	if r == utf8.RUNE_ERROR && size == 1 {
		return true
	}
	return r < 0x20 || (r >= 0x7f && r <= 0x9f)
}
