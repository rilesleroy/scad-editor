#+build !js
package platform

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"

Store :: struct {
	folder:      string,
	memory_only: bool,
	entries:     map[string][]u8,
	failed:      [dynamic]string,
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
	store_note(name, !saved)
	return saved
}

store_failed :: proc(name: string) -> bool {
	return slice.contains(store.failed[:], name)
}

store_note :: proc(name: string, failed: bool) {
	context.allocator = shared_allocator()
	at, known := slice.linear_search(store.failed[:], name)
	if failed && !known {
		append(&store.failed, strings.clone(name))
	} else if !failed && known {
		delete(store.failed[at])
		unordered_remove(&store.failed, at)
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
	if len(data) == 0 {
		return !os.exists(path) || os.remove(path) == nil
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
	return true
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
	delete(store.failed)
	delete(store.entries)
	delete(store.folder)
	store = {}
}
