// Listing (spec 7.1), the entry table (spec 4.1) and rules B1, B2, B5. The tests write only
// inside a temporary directory that they create and remove (rule S5).
package main

import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:testing"
import "vinegar:editor"
import "vinegar:term"

// A tree with every kind of entry, hidden names and hostile names.
@(private = "file")
make_tree :: proc(t: ^testing.T) -> (dir: string, ok: bool) {
	err: os.Error
	dir, err = os.make_directory_temp("", "vinegar-test-*", context.allocator)
	if !testing.expectf(t, err == nil, "temp dir: %v", err) {
		return "", false
	}
	for name in ([]string{"a", "a-b", "A-dir", "b-dir", ".hidden-dir"}) {
		must(t, os.make_directory(join_path(dir, name, context.temp_allocator)))
	}
	for name in ([]string{"c.txt", "B.txt", "a.txt", "X", "x", "Z", ".hidden", "\x1b[2Jevil", "bad\xffname"}) {
		touch(t, join_path(dir, name, context.temp_allocator))
	}
	must(t, os.symlink("b-dir", join_path(dir, "link-to-dir", context.temp_allocator)))
	must(t, os.symlink("c.txt", join_path(dir, "link-to-file", context.temp_allocator)))
	must(t, os.symlink("nowhere", join_path(dir, "broken", context.temp_allocator)))
	pipe := strings.clone_to_cstring(join_path(dir, "pipe", context.temp_allocator), context.temp_allocator)
	testing.expect_value(t, linux.mknodat(linux.AT_FDCWD, pipe, {.IFIFO, .IRUSR, .IWUSR}, 0), linux.Errno.NONE)
	return dir, true
}

@(private = "file")
touch :: proc(t: ^testing.T, path: string, loc := #caller_location) {
	must(t, os.write_entire_file(path, ""), loc)
}

@(private = "file")
must :: proc(t: ^testing.T, err: os.Error, loc := #caller_location) {
	testing.expectf(t, err == nil, "setup: %v", err, loc = loc)
}

@(private = "file")
texts :: proc(b: ^editor.Buffer) -> []string {
	out := make([]string, len(b.lines), context.temp_allocator)
	for line, i in b.lines {
		out[i] = line.text
	}
	return out
}

@(private = "file")
expect_texts :: proc(t: ^testing.T, got, want: []string, loc := #caller_location) {
	testing.expectf(t, len(got) == len(want), "%d lines, want %d:\n%q", len(got), len(want), got, loc = loc)
	for i in 0 ..< min(len(got), len(want)) {
		testing.expectf(t, got[i] == want[i], "line %d: %q, want %q", i, got[i], want[i], loc = loc)
	}
}

@(private = "file")
find :: proc(s: ^Session, b: ^editor.Buffer, text: string) -> ^editor.Entry {
	for line in b.lines {
		if line.text == text {
			return entry(s, line.id)
		}
	}
	return nil
}

@(test)
listing_order_kinds_and_locks :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, ok := make_tree(t)
	if !ok {
		return
	}
	defer delete(dir)
	defer os.remove_all(dir)

	s: Session
	defer session_destroy(&s)
	b := editor.Buffer {
		dir = strings.clone(dir),
	}
	defer editor.buffer_destroy(&b)

	testing.expect_value(t, list(&s, &b), linux.Errno.NONE)
	// B1: directories first (a symlink to a directory is one), then the name without case, then
	// the bytes. B2: no hidden names. B5: no . and ..
	expect_texts(t, texts(&b), {
		"a/", "a-b/", "A-dir/", "b-dir/", "link-to-dir/",
		"\x1b[2Jevil", "a.txt", "B.txt", "bad\xffname", "broken", "c.txt", "link-to-file", "pipe", "X", "x", "Z",
	})

	e := find(&s, &b, "link-to-dir/")
	testing.expect(t, e != nil && e.kind == .Symlink && e.target == "b-dir" && e.target_is_dir, "link-to-dir")
	e = find(&s, &b, "link-to-file")
	testing.expect(t, e != nil && e.kind == .Symlink && e.target == "c.txt" && !e.target_is_dir, "link-to-file")
	e = find(&s, &b, "broken")
	testing.expect(t, e != nil && e.kind == .Symlink && e.target == "nowhere" && !e.target_is_dir, "a broken link counts as a file")
	e = find(&s, &b, "pipe")
	testing.expect(t, e != nil && e.kind == .Other, "a FIFO is Other")
	e = find(&s, &b, "b-dir/")
	testing.expect(t, e != nil && e.kind == .Dir && !e.locked, "b-dir")
	e = find(&s, &b, "a.txt")
	testing.expect(t, e != nil && e.kind == .File && !e.locked, "a.txt")
	testing.expect(t, e != nil && e.path == join_path(dir, "a.txt", context.temp_allocator), "the path is the directory and the name")
	e = find(&s, &b, "\x1b[2Jevil")
	testing.expect(t, e != nil && e.locked, "a name with an escape sequence is locked")
	e = find(&s, &b, "bad\xffname")
	testing.expect(t, e != nil && e.locked, "a name with invalid UTF-8 is locked")

	// The lines as read from disk.
	testing.expect_value(t, len(b.listed), len(b.lines))
	testing.expect(t, !buffer_changed(&b), "a buffer is not changed after a listing")

	// With hidden names: '.' sorts before the letters, after ESC.
	b.show_hidden = true
	testing.expect_value(t, list(&s, &b), linux.Errno.NONE)
	expect_texts(t, texts(&b), {
		".hidden-dir/", "a/", "a-b/", "A-dir/", "b-dir/", "link-to-dir/",
		"\x1b[2Jevil", ".hidden", "a.txt", "B.txt", "bad\xffname", "broken", "c.txt", "link-to-file", "pipe", "X", "x", "Z",
	})
}

@(test)
listing_keeps_ids :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, ok := make_tree(t)
	if !ok {
		return
	}
	defer delete(dir)
	defer os.remove_all(dir)

	s: Session
	defer session_destroy(&s)
	b := editor.Buffer {
		dir = strings.clone(dir),
	}
	defer editor.buffer_destroy(&b)

	list(&s, &b)
	first := make(map[string]editor.Entry_Id, context.temp_allocator)
	seen := make(map[editor.Entry_Id]bool, context.temp_allocator)
	for line in b.lines {
		first[strings.clone(line.text, context.temp_allocator)] = line.id
		testing.expectf(t, line.id >= 1 && !seen[line.id], "id %d of %q is 0 or used twice", line.id, line.text)
		seen[line.id] = true
	}
	count := len(s.entries)

	// A listing of the same paths keeps the ids.
	list(&s, &b)
	for line in b.lines {
		testing.expectf(t, line.id == first[line.text], "%q: id %d, then %d", line.text, first[line.text], line.id)
	}

	// A new path gets a new id. A path that comes back keeps its old id.
	must(t, os.remove(join_path(dir, "a.txt", context.temp_allocator)))
	touch(t, join_path(dir, "new.txt", context.temp_allocator))
	list(&s, &b)
	testing.expect(t, find(&s, &b, "a.txt") == nil, "a.txt is gone")
	e := find(&s, &b, "new.txt")
	testing.expect(t, e != nil && int(e.id) == count + 1, "new.txt gets the next id")
	touch(t, join_path(dir, "a.txt", context.temp_allocator))
	list(&s, &b)
	e = find(&s, &b, "a.txt")
	testing.expect(t, e != nil && e.id == first["a.txt"], "a.txt keeps its id")

	// A file replaced by a directory keeps its id, and takes the new kind.
	must(t, os.remove(join_path(dir, "Z", context.temp_allocator)))
	must(t, os.make_directory(join_path(dir, "Z", context.temp_allocator)))
	list(&s, &b)
	e = find(&s, &b, "Z/")
	testing.expect(t, e != nil && e.id == first["Z"] && e.kind == .Dir, "Z keeps its id as a directory")
}

@(test)
listing_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, ok := make_tree(t)
	if !ok {
		return
	}
	defer delete(dir)
	defer os.remove_all(dir)

	s: Session
	defer session_destroy(&s)
	missing := editor.Buffer {
		dir = strings.clone(join_path(dir, "missing", context.temp_allocator)),
	}
	defer editor.buffer_destroy(&missing)
	testing.expect_value(t, list(&s, &missing), linux.Errno.ENOENT)
	testing.expect_value(t, len(missing.lines), 0)

	file := editor.Buffer {
		dir = strings.clone(join_path(dir, "a.txt", context.temp_allocator)),
	}
	defer editor.buffer_destroy(&file)
	testing.expect_value(t, list(&s, &file), linux.Errno.ENOTDIR)

	empty := editor.Buffer {
		dir = strings.clone(join_path(dir, "b-dir", context.temp_allocator)),
	}
	defer editor.buffer_destroy(&empty)
	testing.expect_value(t, list(&s, &empty), linux.Errno.NONE)
	testing.expect_value(t, len(empty.lines), 0)
}

@(test)
title_table :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Case :: struct {
		home, dir, want: string,
	}
	cases := [?]Case {
		{"/home/u", "/home/u", "~/"},
		{"/home/u", "/home/u/x", "~/x/"},
		{"/home/u", "/home/u/x/y", "~/x/y/"},
		{"/home/u", "/home/ux", "/home/ux/"},
		{"/home/u", "/", "/"},
		{"/home/u", "/nix/store", "/nix/store/"},
		{"", "/home/u", "/home/u/"},
		{"/", "/etc", "/etc/"},
	}
	for c in cases {
		s := Session {
			home = c.home,
		}
		b := editor.Buffer {
			dir = c.dir,
		}
		got := title(&s, &b, context.temp_allocator)
		testing.expectf(t, got == c.want, "home %q, dir %q: %q, want %q", c.home, c.dir, got, c.want)
	}

	// [+] when the lines differ from the listing.
	s := Session{}
	listed := []editor.Line{{1, "a"}}
	b := editor.Buffer {
		dir    = "/x",
		listed = listed,
	}
	append(&b.lines, editor.Line{1, "b"})
	defer delete(b.lines)
	testing.expect_value(t, title(&s, &b, context.temp_allocator), "/x/ [+]")
}

@(test)
view_styles_and_window :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, ok := make_tree(t)
	if !ok {
		return
	}
	defer delete(dir)
	defer os.remove_all(dir)

	s: Session
	defer session_destroy(&s)
	b := editor.Buffer {
		dir = strings.clone(dir),
	}
	defer editor.buffer_destroy(&b)
	list(&s, &b)

	rows, top := view(&s, &b, 100, context.temp_allocator)
	testing.expect_value(t, top, 0)
	testing.expect_value(t, len(rows), len(b.lines))
	for row in rows {
		switch row.text {
		case "b-dir/":
			testing.expect_value(t, row.style, term.Style.Dir)
		case "link-to-dir/":
			testing.expect_value(t, row.style, term.Style.Symlink)
			testing.expect_value(t, row.suffix, " → b-dir")
		case "broken":
			testing.expect_value(t, row.suffix, " → nowhere")
		case "\x1b[2Jevil", "bad\xffname":
			testing.expect_value(t, row.style, term.Style.Dim)
		case "a.txt", "pipe":
			testing.expect_value(t, row.style, term.Style.Plain)
			testing.expect_value(t, row.suffix, "")
		}
	}

	// Only the visible rows: 3 rows, the cursor on line 7.
	b.cursor = {7, 0}
	rows, top = view(&s, &b, 3, context.temp_allocator)
	testing.expect_value(t, top, 5)
	testing.expect_value(t, len(rows), 3)
	testing.expect_value(t, rows[2].text, b.lines[7].text)
}
