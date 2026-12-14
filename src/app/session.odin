package main

import "core:strings"
import "vinegar:editor"
import "vinegar:term"

/*
The session: the table of entries, by id and by path (spec 4.1). Ids start at 1 and are never
reused. The table lives as long as vinegar runs.
*/
Session :: struct {
	entries: [dynamic]editor.Entry, // entries[id - 1]
	by_path: map[string]editor.Entry_Id,
	home:    string, // $HOME, shown as ~ in the title. Can be empty.
}

session_destroy :: proc(s: ^Session) {
	for e in s.entries {
		delete(e.path)
		delete(e.target)
	}
	delete(s.entries)
	delete(s.by_path)
	delete(s.home)
	s^ = {}
}

/*
entry_for returns the id of the entry at path. A path that is already in the table keeps its
id. The entry takes the kind, target and lock of this listing, because the disk can change
between two listings.
*/
entry_for :: proc(s: ^Session, path: string, d: Dir_Entry, locked: bool) -> editor.Entry_Id {
	if id, found := s.by_path[path]; found {
		e := &s.entries[id - 1]
		e.kind, e.target_is_dir, e.locked = d.kind, d.target_is_dir, locked
		if e.target != d.target {
			delete(e.target)
			e.target = strings.clone(d.target)
		}
		return id
	}
	id := editor.Entry_Id(len(s.entries) + 1)
	e := editor.Entry {
		id            = id,
		path          = strings.clone(path),
		kind          = d.kind,
		target        = strings.clone(d.target),
		target_is_dir = d.target_is_dir,
		locked        = locked,
	}
	append(&s.entries, e)
	s.by_path[e.path] = id
	return id
}

entry :: proc(s: ^Session, id: editor.Entry_Id) -> ^editor.Entry {
	if id == 0 || int(id) > len(s.entries) {
		return nil
	}
	return &s.entries[id - 1]
}

/*
title is the first row of spec 8.1: the directory with ~ for the home, a final /, and [+]
when the buffer is changed.
*/
title :: proc(s: ^Session, b: ^editor.Buffer, allocator := context.allocator) -> string {
	dir := b.dir
	prefix := ""
	if s.home != "" && s.home != "/" {
		if dir == s.home {
			dir, prefix = "", "~"
		} else if strings.has_prefix(dir, s.home) && dir[len(s.home)] == '/' {
			dir, prefix = dir[len(s.home):], "~"
		}
	}
	slash := "" if strings.has_suffix(dir, "/") else "/"
	changed := " [+]" if buffer_changed(b) else ""
	return strings.concatenate({prefix, dir, slash, changed}, allocator)
}

buffer_changed :: proc(b: ^editor.Buffer) -> bool {
	if len(b.lines) != len(b.listed) {
		return true
	}
	for line, i in b.lines {
		if line != b.listed[i] {
			return true
		}
	}
	return false
}

/*
view returns the rows of b that fit in `height` rows, and the first of them. The frame needs
only the visible rows, so a large directory costs nothing more per frame.
*/
view :: proc(s: ^Session, b: ^editor.Buffer, height: int, allocator := context.allocator) -> (rows: []term.Row, top: int) {
	top = term.scroll(b.top, b.cursor[0], len(b.lines), height)
	count := clamp(len(b.lines) - top, 0, max(height, 0))
	rows = make([]term.Row, count, allocator)
	for i in 0 ..< count {
		line := b.lines[top + i]
		rows[i] = {text = line.text}
		e := entry(s, line.id)
		if e == nil {
			continue
		}
		switch {
		case e.locked:
			rows[i].style = .Dim
		case e.kind == .Dir:
			rows[i].style = .Dir
		case e.kind == .Symlink:
			rows[i].style = .Symlink
		}
		if e.kind == .Symlink && e.target != "" {
			rows[i].suffix = strings.concatenate({" → ", e.target}, allocator)
		}
	}
	return
}
