package grove

// The .grove file: the only representation of a codebase that is ever stored.
//
//   magic "GROVE\r\n\x1a"  version u32  section count u32
//   per section: tag[4] offset u32 length u32 crc32 u32, then crc32 of all that
//   META  revision, root id, node count, history cursor
//   STRS  deduplicated strings
//   NODS  one record per live node
//   HIST  revisions as before/after node records (undo, redo, authorship)
//
// Integers inside sections are LEB128 varints.

import "core:c"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:reflect"
import "core:slice"
import "core:strings"
import "core:time"

MAGIC :: "GROVE\r\n\x1a"
FORMAT_VERSION :: 1
FILE_LIMIT :: 1 << 30

Span :: struct { offset, length: int }
Section :: struct { tag: string, offset, length: int }

now_unix :: proc() -> i64 { return time.to_unix_seconds(time.now()) }

sort_changes :: proc(c: []Change) {
	slice.sort_by(c, proc(a, b: Change) -> bool { return a.id < b.id })
}

@(private = "file")
Writer :: struct {
	buf:     [dynamic]u8,
	strings: ^map[string]u32,
	table:   ^[dynamic]string,
}
@(private = "file")
put :: proc(w: ^Writer, v: u64) {
	v := v
	for v >= 0x80 { append(&w.buf, u8(v) | 0x80); v >>= 7 }
	append(&w.buf, u8(v))
}
@(private = "file")
put_str :: proc(w: ^Writer, s: string) {
	idx, found := w.strings[s]
	if !found {
		idx = u32(len(w.table))
		w.strings[s] = idx
		append(w.table, s)
	}
	put(w, u64(idx))
}
@(private = "file")
put_node :: proc(w: ^Writer, n: Node) {
	put(w, u64(n.id)); put(w, u64(n.kind))
	if n.kind == .Invalid { return }
	put(w, u64(transmute(u16)n.flags)); put(w, u64(n.parent)); put(w, u64(n.ref))
	put_str(w, n.name); put_str(w, n.text)
	put(w, u64(len(n.kids)))
	for k in n.kids { put(w, u64(k)) }
	put(w, u64(len(n.notes)))
	for k in n.notes { put(w, u64(k)) }
}

encode :: proc(db: ^DB, allocator := context.allocator) -> []u8 {
	lookup := make(map[string]u32, 256, context.temp_allocator)
	table := make([dynamic]string, context.temp_allocator)
	w := Writer{make([dynamic]u8, context.temp_allocator), &lookup, &table}

	nods := w
	live := 0
	for n in db.nodes { if n.kind != .Invalid { live += 1 } }
	put(&nods, u64(live))
	for n in db.nodes { if n.kind != .Invalid { put_node(&nods, n) } }

	hist := Writer{make([dynamic]u8, context.temp_allocator), &lookup, &table}
	put(&hist, u64(len(db.history)))
	for r in db.history {
		put(&hist, r.seq); put(&hist, u64(r.time)); put_str(&hist, r.author); put_str(&hist, r.label)
		put(&hist, u64(len(r.changes)))
		for c in r.changes {
			put(&hist, u64(c.id))
			b, a := c.before, c.after
			b.id, a.id = c.id, c.id
			put_node(&hist, b); put_node(&hist, a)
		}
	}

	meta := Writer{make([dynamic]u8, context.temp_allocator), &lookup, &table}
	put(&meta, db.revision); put(&meta, u64(db.root)); put(&meta, u64(len(db.nodes))); put(&meta, u64(db.cursor))

	strs := make([dynamic]u8, context.temp_allocator)
	sw := Writer{strs, nil, nil}
	put(&sw, u64(len(table)))
	for s in table { put(&sw, u64(len(s))); append(&sw.buf, s) }

	out := make([dynamic]u8, allocator)
	append(&out, MAGIC)
	put_u32(&out, FORMAT_VERSION)
	bodies := [?][]u8{meta.buf[:], sw.buf[:], nods.buf[:], hist.buf[:]}
	tags := [?]string{"META", "STRS", "NODS", "HIST"}
	put_u32(&out, u32(len(tags)))
	at := len(out) + 16 * len(tags) + 4
	for b, i in bodies {
		append(&out, tags[i])
		put_u32(&out, u32(at)); put_u32(&out, u32(len(b))); put_u32(&out, hash.crc32(b))
		at += len(b)
	}
	put_u32(&out, hash.crc32(out[:]))
	for b in bodies { append(&out, ..b) }
	return out[:]
}

@(private = "file")
put_u32 :: proc(b: ^[dynamic]u8, v: u32) { append(b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)) }

@(private = "file")
Reader :: struct {
	data: []u8,
	at:   int,
	bad:  bool,
	strs: []string,
}
@(private = "file")
take :: proc(r: ^Reader) -> u64 {
	v: u64
	shift: uint
	for {
		if r.at >= len(r.data) || shift > 63 { r.bad = true; return 0 }
		b := r.data[r.at]
		r.at += 1
		v |= u64(b & 0x7f) << shift
		if b < 0x80 { return v }
		shift += 7
	}
}
// A length can never exceed the bytes that remain, since every element takes at
// least one byte. That bound keeps a corrupt file from asking for huge memory.
@(private = "file")
take_len :: proc(r: ^Reader) -> int {
	v := take(r)
	if v > u64(len(r.data) - r.at) { r.bad = true; return 0 }
	return int(v)
}
@(private = "file")
take_str :: proc(r: ^Reader) -> string {
	i := take(r)
	if i >= u64(len(r.strs)) { r.bad = true; return "" }
	return r.strs[i]
}
@(private = "file")
take_node :: proc(db: ^DB, r: ^Reader) -> Node {
	n: Node
	n.id = Id(take(r))
	raw := take(r)
	n.kind = Kind(raw)
	if raw > 255 || (n.kind != .Invalid && reflect.enum_string(n.kind) == "") { r.bad = true }
	if r.bad || n.kind == .Invalid { n.id = NONE; return n }
	n.flags = transmute(Flags)u16(take(r))
	n.parent = Id(take(r)); n.ref = Id(take(r))
	n.name = take_str(r); n.text = take_str(r)
	n.kids = make([]Id, take_len(r), db.alloc)
	for &k in n.kids { k = Id(take(r)) }
	n.notes = make([]Id, take_len(r), db.alloc)
	for &k in n.notes { k = Id(take(r)) }
	return n
}

decode :: proc(data: []u8) -> (db: ^DB, err: string) {
	db, err = decode_into(data)
	if err != "" { db_destroy(db); db = nil }
	return
}
@(private = "file")
decode_into :: proc(data: []u8) -> (db: ^DB, err: string) {
	get_u32 :: proc(d: []u8, at: int) -> int { return int(d[at]) | int(d[at + 1]) << 8 | int(d[at + 2]) << 16 | int(d[at + 3]) << 24 }
	if len(data) < 16 || string(data[:8]) != MAGIC { return nil, "not a .grove file" }
	if v := get_u32(data, 8); v != FORMAT_VERSION { return nil, fmt.tprintf("format version %d is not supported (this build reads %d)", v, FORMAT_VERSION) }
	count := get_u32(data, 12)
	table_end := 16 + count * 16
	if count < 0 || count > 64 || table_end + 4 > len(data) { return nil, "truncated section table" }
	if hash.crc32(data[:table_end]) != u32(get_u32(data, table_end)) { return nil, "the section table is corrupt (checksum mismatch)" }

	db = db_create()
	parts: map[string][]u8
	defer delete(parts)
	for i in 0 ..< count {
		e := 16 + i * 16
		tag := str(db, string(data[e:e + 4]))
		off, size, crc := get_u32(data, e + 4), get_u32(data, e + 8), get_u32(data, e + 12)
		if off < 0 || size < 0 || off + size > len(data) { return db, fmt.tprintf("section %s runs past the end of the file", tag) }
		body := data[off:off + size]
		if hash.crc32(body) != u32(crc) { return db, fmt.tprintf("section %s is corrupt (checksum mismatch)", tag) }
		parts[tag] = body
		append(&db.sections, Section{tag, off, size})
	}

	r := Reader{data = parts["STRS"]}
	strs := make([]string, take_len(&r), db.alloc)
	for &s in strs {
		n := take_len(&r)
		if r.bad { return db, "corrupt string table" }
		s = str(db, string(r.data[r.at:r.at + n]))
		r.at += n
	}

	m := Reader{data = parts["META"]}
	db.revision = take(&m)
	db.root = Id(take(&m))
	total := take(&m)
	cursor := take(&m)
	// Deleted ids leave gaps, but the table can never be wildly larger than the file.
	if m.bad || total > u64(len(data)) * 64 + 1024 { return db, "corrupt META section" }
	resize(&db.nodes, int(total))
	resize(&db.spans, int(total))

	nods_at := 0
	for s in db.sections { if s.tag == "NODS" { nods_at = s.offset } }
	nr := Reader{data = parts["NODS"], strs = strs}
	records := take_len(&nr)
	for _ in 0 ..< records {
		start := nr.at
		n := take_node(db, &nr)
		if nr.bad || n.id == NONE || u64(n.id) >= total { return db, "corrupt node record" }
		db.nodes[n.id] = n
		db.spans[n.id] = Span{nods_at + start, nr.at - start}
	}

	h := Reader{data = parts["HIST"], strs = strs}
	revisions := take_len(&h)
	for _ in 0 ..< revisions {
		rev: Revision
		rev.seq = take(&h); rev.time = i64(take(&h)); rev.author = take_str(&h); rev.label = take_str(&h)
		rev.changes = make([]Change, take_len(&h), db.alloc)
		for &c in rev.changes {
			c.id = Id(take(&h))
			c.before = take_node(db, &h)
			c.after = take_node(db, &h)
			if h.bad || c.id == NONE || u64(c.id) >= total { return db, "corrupt history record" }
		}
		append(&db.history, rev)
	}
	if h.bad || cursor > u64(len(db.history)) { return db, "corrupt history" }
	db.cursor = int(cursor)
	if e := verify(db); e != "" { return db, e }
	return db, ""
}

// Structural soundness: one root, consistent parent links, no cycles, and every
// child allowed in its slot.
verify :: proc(db: ^DB) -> string {
	if get(db, db.root).kind != .Module { return "the root node is not a module" }
	seen := make([]bool, len(db.nodes), context.temp_allocator)
	walk :: proc(db: ^DB, seen: []bool, id, parent: Id, depth: int) -> string {
		if !alive(db, id) { return fmt.tprintf("node #%d has a missing child #%d", parent, id) }
		if seen[id] { return fmt.tprintf("node #%d appears twice in the tree", id) }
		if depth > 512 { return "the tree is nested too deeply" }
		seen[id] = true
		n := get(db, id)
		if n.parent != parent { return fmt.tprintf("node #%d has the wrong parent", id) }
		shape := SHAPES[n.kind]
		if len(n.kids) < len(shape.fixed) || (len(n.kids) > len(shape.fixed) && !shape.has_rest) {
			return fmt.tprintf("node #%d (%v) has %d children", id, n.kind, len(n.kids))
		}
		for k, i in n.kids {
			slot, _, _ := slot_at(db, id, i)
			kk := get(db, k).kind
			if !(fits(kk, slot.cat) || (kk == .Empty && slot.optional)) {
				return fmt.tprintf("node #%d: a %v cannot be the %s of a %v", k, kk, slot.name, n.kind)
			}
			if e := walk(db, seen, k, id, depth + 1); e != "" { return e }
		}
		for k in n.notes {
			if get(db, k).kind != .Note { return fmt.tprintf("node #%d is not a note", k) }
			if e := walk(db, seen, k, id, depth + 1); e != "" { return e }
		}
		return ""
	}
	return walk(db, seen, db.root, NONE, 0)
}

// ---------------------------------------------------------------------------
// Files. Several processes (editor, MCP servers, CLI) share one .grove file, so
// every write happens as: lock, reload if someone else wrote, edit, replace.

load :: proc(path: string) -> (db: ^DB, err: string) {
	data, e := os.read_entire_file(path, context.allocator)
	if e != nil { return nil, fmt.tprintf("cannot read %s: %v", path, e) }
	defer delete(data)
	if len(data) > FILE_LIMIT { return nil, "file is too large" }
	db, err = decode(data)
	if db != nil { db.path = str(db, path) }
	return
}

save :: proc(db: ^DB) -> string {
	data := encode(db)
	defer delete(data)
	tmp := fmt.tprintf("%s.tmp%d", db.path, os.get_pid())
	if e := os.write_entire_file(tmp, data); e != nil { return fmt.tprintf("cannot write %s: %v", tmp, e) }
	if e := os.rename(tmp, db.path); e != nil {
		os.remove(tmp)
		return fmt.tprintf("cannot replace %s: %v", db.path, e)
	}
	return ""
}

foreign import libc_ "system:c"
foreign libc_ {
	@(link_name = "flock") c_flock :: proc(fd: c.int, op: c.int) -> c.int ---
}

lock :: proc(path: string) -> ^os.File {
	name := fmt.tprintf("%s/lock", project_dir(path))
	f, e := os.open(name, {.Read, .Write, .Create}, os.perm(0o644))
	if e != nil { return nil }
	c_flock(c.int(os.fd(f)), 2) // LOCK_EX
	return f
}
unlock :: proc(f: ^os.File) {
	if f == nil { return }
	c_flock(c.int(os.fd(f)), 8) // LOCK_UN
	os.close(f)
}

// Read just enough of the header to learn whether the file moved on.
peek_revision :: proc(path: string) -> (rev: u64, ok: bool) {
	f, e := os.open(path)
	if e != nil { return }
	defer os.close(f)
	buf: [256]u8
	n, _ := os.read_full(f, buf[:])
	if n < 96 || string(buf[:8]) != MAGIC { return }
	off := int(buf[20]) | int(buf[21]) << 8 | int(buf[22]) << 16
	if string(buf[16:20]) != "META" || off + 10 > n { return }
	r := Reader{data = buf[off:n]}
	return take(&r), true
}

// Scratch space for locks and builds, keyed by the absolute path of the project.
project_dir :: proc(path: string) -> string {
	abs, e := os.get_absolute_path(path, context.temp_allocator)
	if e != nil { abs = path }
	base := os.get_env("GROVE_CACHE", context.temp_allocator)
	if base == "" {
		cache, ce := os.user_cache_dir(context.temp_allocator)
		if ce != nil || cache == "" { cache = "/tmp" }
		base = fmt.tprintf("%s/grove", cache)
	}
	h := hash.fnv64a(transmute([]u8)abs)
	stem := os.stem(abs)
	dir := fmt.tprintf("%s/%s-%016x", base, stem, h)
	os.make_directory_all(dir)
	return dir
}

file_summary :: proc(db: ^DB) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s in db.sections { fmt.sbprintf(&b, "%s %d bytes  ", s.tag, s.length) }
	return strings.to_string(b)
}
