package grove

// Every client edits the file the same way: take the lock, catch up with
// whatever others wrote, make one transaction, replace the file.

import "core:fmt"
import "core:os"

Edit_Proc :: #type proc(db: ^DB, data: rawptr) -> string

// Runs `edit` as one transaction on the newest version of the file and returns
// the database, which the caller owns.
transact :: proc(path, author, label: string, base: u64, data: rawptr, edit: Edit_Proc) -> (db: ^DB, changed: bool, err: string) {
	l := lock(path)
	if l == nil { return nil, false, "cannot lock the project" }
	defer unlock(l)
	db, err = load(path)
	if err != "" { return }
	if base != 0 && db.revision != base {
		err = fmt.tprintf("the codebase moved on: it is at revision %d, not %d. Read it again and retry.", db.revision, base)
		return
	}
	begin(db, author, label)
	if err = edit(db, data); err != "" { rollback(db); return }
	changed = commit(db)
	if e := verify(db); e != "" { // never let a bug in an edit reach the disk
		undo(db)
		return db, false, fmt.tprintf("internal error, nothing was changed: %s", e)
	}
	if changed { err = save(db) }
	return
}

// Undo or redo `count` steps for everyone.
time_travel :: proc(path: string, count: int, forward: bool) -> (db: ^DB, revs: []Revision, err: string) {
	l := lock(path)
	if l == nil { return nil, nil, "cannot lock the project" }
	defer unlock(l)
	db, err = load(path)
	if err != "" { return }
	out := make([dynamic]Revision, context.temp_allocator)
	for _ in 0 ..< count {
		r: Revision
		ok: bool
		if forward { r, ok = redo(db) } else { r, ok = undo(db) }
		if !ok { break }
		append(&out, r)
	}
	if len(out) == 0 { return db, nil, "nothing to redo" if forward else "nothing to undo" }
	err = save(db)
	return db, out[:], err
}

create_project :: proc(path: string) -> string {
	if os.exists(path) { return fmt.tprintf("%s already exists", path) }
	db := db_new_module()
	defer db_destroy(db)
	db.path = str(db, path)
	return save(db)
}
