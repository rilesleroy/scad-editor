package platform

import "core:encoding/base64"
import "core:os"
import "core:strings"

secret_dir :: proc() -> string {
	base := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	if base == "" {
		home := os.get_env("HOME", context.temp_allocator)
		if home == "" {
			return ""
		}
		base = strings.concatenate({home, "/.config"}, context.temp_allocator)
	}
	return strings.concatenate({base, "/zcad"}, context.temp_allocator)
}

secret_file :: proc(dir: string) -> string {
	return strings.concatenate({dir, "/secrets"}, context.temp_allocator)
}

secret_load :: proc(name: string) -> string {
	dir := secret_dir()
	if dir == "" {
		return ""
	}
	data, err := os.read_entire_file(secret_file(dir), context.temp_allocator)
	if err != nil {
		return ""
	}
	lines := string(data)
	for line in strings.split_lines_iterator(&lines) {
		key, _, encoded := strings.partition(line, " ")
		if key != secret_key(name) {
			continue
		}
		value, decode_err := base64.decode(encoded)
		if decode_err != nil {
			return ""
		}
		return string(value)
	}
	return ""
}

secret_key :: proc(name: string) -> string {
	key, _ := base64.encode(transmute([]u8)name, allocator = context.temp_allocator)
	return key
}

secret_store :: proc(name, value: string) -> bool {
	dir := secret_dir()
	if dir == "" {
		return false
	}
	os.make_directory_all(dir, {.Read_User, .Write_User, .Execute_User})
	path := secret_file(dir)
	out := strings.builder_make(context.temp_allocator)
	if data, err := os.read_entire_file(path, context.temp_allocator); err == nil {
		lines := string(data)
		for line in strings.split_lines_iterator(&lines) {
			key, _, _ := strings.partition(line, " ")
			if key != "" && key != secret_key(name) {
				strings.write_string(&out, line)
				strings.write_byte(&out, '\n')
			}
		}
	}
	if value != "" {
		encoded, _ := base64.encode(transmute([]u8)value, allocator = context.temp_allocator)
		strings.write_string(&out, secret_key(name))
		strings.write_byte(&out, ' ')
		strings.write_string(&out, encoded)
		strings.write_byte(&out, '\n')
	}
	staged := strings.concatenate({path, ".new"}, context.temp_allocator)
	os.remove(staged)
	file, open_err := os.open(staged, {.Write, .Create, .Excl}, {.Read_User, .Write_User})
	if open_err != nil {
		return false
	}
	_, write_err := os.write(file, out.buf[:])
	sync_err := os.sync(file)
	os.close(file)
	if write_err != nil || sync_err != nil {
		os.remove(staged)
		return false
	}
	return os.rename(staged, path) == nil
}
