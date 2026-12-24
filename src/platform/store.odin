#+build !js
package platform

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import sdl "vendor:sdl3"

Store :: struct {
	folder:      string,
	memory_only: bool,
	entries:     map[string][]u8,
	failed:      [dynamic]string,
	clashed:     [dynamic]string,
	seen:        map[string]Store_Stamp,
	take:        proc(file: ^os.File) -> Store_Lock,
}

Store_Lock :: enum {
	Held,
	Busy,
	Unsupported,
}

Store_Stamp :: struct {
	inode: u128,
	size:  i64,
	time:  time.Time,
}

store: Store

store_name_ok :: proc(name: string) -> bool {
	if name == "" || len(name) > 100 || name[0] == '.' {
		return false
	}
	for c in transmute([]u8)name {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '_', '-':
		case:
			return false
		}
	}
	return true
}

store_folder :: proc() -> string {
	if store.folder == "" {
		path := sdl.GetPrefPath(nil, "ZCAD")
		if path == nil {
			return ""
		}
		defer sdl.free(path)
		store.folder = strings.clone_from_cstring(cstring(path), shared_allocator())
	}
	return store.folder
}

store_path :: proc(name: string) -> string {
	folder := store_folder()
	if folder == "" {
		return ""
	}
	return strings.concatenate({strings.trim_right(folder, "/\\"), "/", name}, context.temp_allocator)
}

store_get :: proc(name: string) -> []u8 {
	if !store_name_ok(name) {
		return nil
	}
	if store.memory_only {
		data, found := store.entries[name]
		return slice.clone(data) if found else nil
	}
	path := store_path(name)
	if path == "" {
		return nil
	}
	locked, _ := store_lock()
	defer store_unlock(locked)
	store_see(name, store_stamp(path))
	store_mark(&store.clashed, name, false)
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		delete(data)
		return nil
	}
	return data
}

store_set :: proc(name: string, data: []u8) -> bool {
	if !store_name_ok(name) {
		return false
	}
	saved := store_write(name, data)
	store_mark(&store.failed, name, !saved)
	return saved
}

store_clash :: proc(name: string) -> bool {
	return slice.contains(store.clashed[:], name)
}

store_stamp :: proc(path: string) -> Store_Stamp {
	info, err := os.stat(path, context.temp_allocator)
	return {} if err != nil else {info.inode, info.size, info.modification_time}
}

store_see :: proc(name: string, stamp: Store_Stamp) {
	context.allocator = shared_allocator()
	if name in store.seen {
		store.seen[name] = stamp
	} else {
		store.seen[strings.clone(name)] = stamp
	}
}

store_failed :: proc(name: string) -> bool {
	return slice.contains(store.failed[:], name)
}

store_mark :: proc(list: ^[dynamic]string, name: string, on: bool) {
	context.allocator = shared_allocator()
	at, known := slice.linear_search(list[:], name)
	if on && !known {
		append(list, strings.clone(name))
	} else if !on && known {
		delete(list[at])
		unordered_remove(list, at)
	}
}

store_write :: proc(name: string, data: []u8) -> bool {
	if store.memory_only {
		store_keep(name, data)
		return true
	}
	path := store_path(name)
	if path == "" {
		return false
	}
	locked, lock := store_lock()
	defer store_unlock(locked)
	if lock == .Busy {
		return false
	}
	if store_stamp(path) != store.seen[name] {
		store_mark(&store.clashed, name, true)
		return false
	}
	if len(data) == 0 {
		if os.exists(path) && os.remove(path) != nil {
			return false
		}
		store_see(name, {})
		return true
	}
	owner := 0 when IS_IOS else os.get_pid()
	staged := store_path(fmt.tprintf(".%s.%d.new", name, owner))
	os.remove(staged)
	file, open_err := os.open(staged, {.Write, .Create, .Excl}, {.Read_User, .Write_User})
	if open_err != nil {
		return false
	}
	written, write_err := os.write(file, data)
	sync_err := os.sync(file)
	close_err := os.close(file)
	if written != len(data) || write_err != nil || sync_err != nil || close_err != nil || os.rename(staged, path) != nil {
		os.remove(staged)
		return false
	}
	store_see(name, store_stamp(path))
	return true
}

STORE_LOCK :: ".lock"
STORE_LOCK_WAIT :: 50 * time.Millisecond

store_lock :: proc() -> (file: ^os.File, lock: Store_Lock) {
	opened, err := os.open(store_path(STORE_LOCK), {.Read, .Write, .Create}, {.Read_User, .Write_User})
	if err != nil {
		return nil, .Unsupported
	}
	take := store.take if store.take != nil else store_lock_take
	began := time.tick_now()
	for {
		lock = take(opened)
		if lock != .Busy || time.tick_since(began) >= STORE_LOCK_WAIT {
			break
		}
		time.sleep(5 * time.Millisecond)
	}
	return opened, lock
}

store_unlock :: proc(file: ^os.File) {
	if file != nil {
		os.close(file)
	}
}

store_keep :: proc(name: string, data: []u8) {
	context.allocator = shared_allocator()
	if name in store.entries {
		key, old := delete_key(&store.entries, name)
		delete(key)
		delete(old)
	}
	if len(data) > 0 {
		store.entries[strings.clone(name)] = slice.clone(data)
	}
}

store_forget :: proc() {
	context.allocator = shared_allocator()
	for key, data in store.entries {
		delete(key)
		delete(data)
	}
	for name in store.failed {
		delete(name)
	}
	for name in store.clashed {
		delete(name)
	}
	for name in store.seen {
		delete(name)
	}
	delete(store.failed)
	delete(store.clashed)
	delete(store.seen)
	delete(store.entries)
	delete(store.folder)
	store = {}
}
