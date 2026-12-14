package main

import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:sys/linux"
import "vinegar:editor"
import "vinegar:term"

// One entry of a directory, as the disk gives it.
Dir_Entry :: struct {
	name:          string,
	kind:          editor.Kind,
	target:        string, // Symlink only
	target_is_dir: bool,   // Symlink only. A broken link is not a directory.
}

/*
read_dir reads the entries of dir, without `.` and `..` (rule B5), in the order of the disk.

It reads the kind from the d_type of getdents, so it does not follow symlinks. Only a symlink,
or an entry without a d_type, costs more system calls. core:os read_directory makes about four
system calls for each entry: on /nix/store (25,000 entries) it takes 116 to 354 ms, against
8 ms here (spec 7.1).
*/
read_dir :: proc(dir: string, allocator := context.allocator) -> (entries: [dynamic]Dir_Entry, err: linux.Errno) {
	entries = make([dynamic]Dir_Entry, allocator)
	fd, open_err := linux.open(strings.clone_to_cstring(dir, context.temp_allocator), {.DIRECTORY, .CLOEXEC})
	if open_err != .NONE {
		return entries, open_err
	}
	defer linux.close(fd)

	buf := make([]u8, 32 * 1024, context.temp_allocator)
	for {
		n, getdents_err := linux.getdents(fd, buf)
		if getdents_err != .NONE {
			return entries, getdents_err
		}
		if n == 0 {
			return entries, .NONE
		}
		offset := 0
		for d in linux.dirent_iterate_buf(buf[:n], &offset) {
			name := linux.dirent_name(d)
			if name == "." || name == ".." {
				continue
			}
			// The kernel ends each name with a zero byte.
			cname := cstring(raw_data(name))

			type := d.type
			if type == .UNKNOWN {
				st: linux.Stat
				if linux.fstatat(fd, cname, &st, {.SYMLINK_NOFOLLOW}) == .NONE {
					type = dirent_type(st.mode)
				}
			}
			entry := Dir_Entry {
				name = strings.clone(name, allocator),
			}
			#partial switch type {
			case .DIR:
				entry.kind = .Dir
			case .REG:
				entry.kind = .File
			case .LNK:
				entry.kind = .Symlink
			case:
				entry.kind = .Other
			}
			if entry.kind == .Symlink {
				target: [4096]u8
				if len, link_err := linux.readlinkat(fd, cname, target[:]); link_err == .NONE {
					entry.target = strings.clone(string(target[:len]), allocator)
				}
				st: linux.Stat
				if linux.fstatat(fd, cname, &st, {}) == .NONE {
					entry.target_is_dir = linux.S_ISDIR(st.mode)
				}
			}
			append(&entries, entry)
		}
	}
}

@(private = "file")
dirent_type :: proc(mode: linux.Mode) -> linux.Dirent_Type {
	switch {
	case linux.S_ISDIR(mode):
		return .DIR
	case linux.S_ISREG(mode):
		return .REG
	case linux.S_ISLNK(mode):
		return .LNK
	}
	return .UNKNOWN
}

/*
list reads the directory of b again and makes its lines. Hidden names are left out unless
b.show_hidden is set (rule B2). The order is rule B1. Each line gets the id of its path in the
session (spec 4.1). The cursor stays on the same entry if it is still there, else on the same
line number, inside the new lines.

On an error, the buffer has no lines.
*/
list :: proc(s: ^Session, b: ^editor.Buffer) -> linux.Errno {
	keep: editor.Entry_Id
	if b.cursor[0] < len(b.lines) {
		keep = b.lines[b.cursor[0]].id
	}
	virtual.arena_free_all(&b.arena)
	b.lines, b.listed = nil, nil
	alloc := virtual.arena_allocator(&b.arena)

	entries, err := read_dir(b.dir, context.temp_allocator)
	lines := make([dynamic]editor.Line, 0, len(entries), alloc)
	for d in entries {
		if !b.show_hidden && strings.has_prefix(d.name, ".") {
			continue
		}
		path := join_path(b.dir, d.name, context.temp_allocator)
		id := entry_for(s, path, d, locked = !term.is_clean(d.name))
		text := d.name
		if d.kind == .Dir || (d.kind == .Symlink && d.target_is_dir) {
			text = strings.concatenate({d.name, "/"}, alloc)
		} else {
			text = strings.clone(d.name, alloc)
		}
		append(&lines, editor.Line{id = id, text = text})
	}
	slice.sort_by(lines[:], line_less)

	b.lines = lines
	b.listed = slice.clone(lines[:], alloc)
	b.cursor[0] = clamp(b.cursor[0], 0, max(len(lines) - 1, 0))
	if keep != 0 {
		for line, i in lines {
			if line.id == keep {
				b.cursor[0] = i
				break
			}
		}
	}
	b.cursor[1] = 0
	return err
}

/*
line_less is rule B1: directories first, then by name ignoring ASCII case, then by bytes. A
line that ends with `/` is a directory, or a symlink to a directory.
*/
line_less :: proc(a, b: editor.Line) -> bool {
	a_dir, b_dir := strings.has_suffix(a.text, "/"), strings.has_suffix(b.text, "/")
	if a_dir != b_dir {
		return a_dir
	}
	an := strings.trim_suffix(a.text, "/")
	bn := strings.trim_suffix(b.text, "/")
	for i in 0 ..< min(len(an), len(bn)) {
		ac, bc := ascii_lower(an[i]), ascii_lower(bn[i])
		if ac != bc {
			return ac < bc
		}
	}
	if len(an) != len(bn) {
		return len(an) < len(bn)
	}
	return an < bn
}

@(private = "file")
ascii_lower :: proc(c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

join_path :: proc(dir, name: string, allocator := context.allocator) -> string {
	if dir == "/" {
		return strings.concatenate({"/", name}, allocator)
	}
	return strings.concatenate({dir, "/", name}, allocator)
}
