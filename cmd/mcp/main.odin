package main

import "core:bufio"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "z:core"
import "z:lang"
import "z:tools"
import "z:zcad"

LINE_LIMIT :: 16 << 20

Server :: struct {
	path:    string,
	folder:  string,
	binary:  bool,
	project: zcad.Project,
	session: core.Session,
	saved:   u64,
	stamp:   time.Time,
}

note :: proc(format: string, args: ..any) {
	fmt.eprintf("zcad-mcp: ")
	fmt.eprintfln(format, ..args)
}

document_load :: proc(m: ^Server) -> bool {
	doc: core.Document
	if os.exists(m.path) {
		data, err := os.read_entire_file(m.path, context.allocator)
		if err != nil {
			note("cannot read %s: %s", m.path, os.error_string(err))
			return false
		}
		if m.binary {
			project, problem := zcad.decode(data)
			if problem != {} {
				note("%s is not a usable project: %v", m.path, problem)
				delete(data)
				return false
			}
			backing := m.project.backing
			zcad.project_free(&m.project)
			delete(backing)
			m.project = project
			doc = core.doc_clone(&m.project.doc)
		} else {
			defer delete(data)
			core.doc_init(&doc)
			diags := make([dynamic]core.Diag, context.temp_allocator)
			if !lang.parse(&doc, string(data), &diags) {
				for g in diags {
					line, column := tools.diag_location(string(data), g.begin)
					note("%s:%d:%d: %s", m.path, line, column, g.message)
				}
				core.doc_destroy(&doc)
				return false
			}
		}
	} else {
		core.doc_init(&doc)
	}
	tools.session_open(&m.session, doc)
	m.saved = m.session.doc.revision
	m.stamp = file_stamp(m.path)
	return true
}

file_stamp :: proc(path: string) -> time.Time {
	stamp, err := os.last_write_time_by_name(path)
	if err != nil {
		return {}
	}
	return stamp
}

write_file :: proc(path: string, data: []u8) -> bool {
	fresh := strings.concatenate({path, ".tmp"}, context.temp_allocator)
	if err := os.write_entire_file(fresh, data); err != nil {
		note("cannot write %s: %s", fresh, os.error_string(err))
		return false
	}
	if err := os.rename(fresh, path); err != nil {
		note("cannot replace %s: %s", path, os.error_string(err))
		os.remove(fresh)
		return false
	}
	return true
}

document_save :: proc(m: ^Server) -> bool {
	data: []u8
	if m.binary {
		kept := m.project.doc
		m.project.doc = m.session.doc
		data = zcad.encode(&m.project)
		m.project.doc = kept
	} else {
		data = transmute([]u8)lang.print(&m.session.doc)
	}
	defer delete(data)
	write_file(m.path, data) or_return
	m.saved = m.session.doc.revision
	m.stamp = file_stamp(m.path)
	return true
}

save_export :: proc(user: rawptr, name: string, data: []u8) -> (path: string, ok: bool) {
	m := (^Server)(user)
	joined, err := filepath.join({m.folder, name}, context.temp_allocator)
	if err != nil {
		return "", false
	}
	return joined, write_file(joined, data)
}

usage :: proc() -> ! {
	fmt.eprintln("usage: zcad-mcp <model.zcad | model.z> [export folder]")
	os.exit(2)
}

read_line :: proc(r: ^bufio.Reader, line: ^[dynamic]u8) -> (ok, too_long: bool) {
	clear(line)
	for {
		part, err := bufio.reader_read_slice(r, '\n')
		if len(line) + len(part) <= LINE_LIMIT {
			append(line, ..part)
		} else {
			too_long = true
		}
		if err == nil {
			return true, too_long
		}
		if err == .Buffer_Full {
			continue
		}
		return len(line) > 0 || too_long, too_long
	}
}

send :: proc(text: string) -> bool {
	out := strings.concatenate({text, "\n"}, context.temp_allocator)
	rest := transmute([]u8)out
	for len(rest) > 0 {
		n, err := os.write(os.stdout, rest)
		if err != nil || n <= 0 {
			return false
		}
		rest = rest[n:]
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 || len(os.args) > 3 || strings.has_prefix(os.args[1], "-") {
		usage()
	}
	m := new(Server)
	m.path = os.args[1]
	m.binary = strings.equal_fold(filepath.ext(m.path), ".zcad")
	if !m.binary && !strings.equal_fold(filepath.ext(m.path), ".z") {
		usage()
	}
	m.folder = os.args[2] if len(os.args) == 3 else filepath.dir(m.path)
	if !document_load(m) {
		os.exit(1)
	}
	tools.export_sink_set(&m.session, save_export, m)
	reader: bufio.Reader
	bufio.reader_init(&reader, os.to_stream(os.stdin), 1 << 16)
	line := make([dynamic]u8, 0, 1 << 16)
	for {
		free_all(context.temp_allocator)
		ok, too_long := read_line(&reader, &line)
		if !ok {
			break
		}
		if too_long {
			if !send(tools.mcp_error("null", tools.INVALID_REQUEST, "The message is too large")) {
				break
			}
			continue
		}
		if stamp := file_stamp(m.path); stamp != m.stamp && stamp != {} {
			if !document_load(m) {
				refusal, refused := tools.mcp_refuse(string(line[:]), fmt.tprintf("%s changed on disk and can no longer be read. Fix the file and try again.", m.path))
				if refused {
					sent := send(refusal)
					delete(refusal)
					if !sent {
						break
					}
					continue
				}
			}
		}
		reply, has_reply := tools.mcp_handle(&m.session, string(line[:]))
		if m.session.doc.revision != m.saved && !document_save(m) {
			if has_reply {
				delete(reply)
			}
			reply, has_reply = tools.mcp_refuse(string(line[:]), fmt.tprintf("The change was made but could not be saved to %s.", m.path), false)
		}
		if has_reply {
			sent := send(reply)
			delete(reply)
			if !sent {
				break
			}
		}
	}
}
