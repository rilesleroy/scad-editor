package platform

import "core:strings"
import win "core:sys/windows"

foreign import advapi "system:Advapi32.lib"

CRED_TYPE_GENERIC :: 1
CRED_PERSIST_LOCAL_MACHINE :: 2

Credential :: struct {
	flags:           win.DWORD,
	type:            win.DWORD,
	target:          win.LPWSTR,
	comment:         win.LPWSTR,
	written:         win.FILETIME,
	blob_size:       win.DWORD,
	blob:            [^]u8,
	persist:         win.DWORD,
	attribute_count: win.DWORD,
	attributes:      rawptr,
	alias:           win.LPWSTR,
	user:            win.LPWSTR,
}

@(default_calling_convention = "system")
foreign advapi {
	CredReadW :: proc(target: win.LPCWSTR, type, flags: win.DWORD, credential: ^^Credential) -> win.BOOL ---
	CredWriteW :: proc(credential: ^Credential, flags: win.DWORD) -> win.BOOL ---
	CredDeleteW :: proc(target: win.LPCWSTR, type, flags: win.DWORD) -> win.BOOL ---
	CredFree :: proc(buffer: rawptr) ---
}

secret_target :: proc(name: string) -> win.LPCWSTR {
	return win.utf8_to_wstring(strings.concatenate({"ZCAD/", name}, context.temp_allocator), context.temp_allocator)
}

secret_load :: proc(name: string) -> string {
	found: ^Credential
	if !CredReadW(secret_target(name), CRED_TYPE_GENERIC, 0, &found) {
		return ""
	}
	defer CredFree(found)
	return strings.clone(string(found.blob[:found.blob_size]))
}

secret_store :: proc(name, value: string) -> bool {
	target := secret_target(name)
	if value == "" {
		return bool(CredDeleteW(target, CRED_TYPE_GENERIC, 0))
	}
	entry := Credential {
		type      = CRED_TYPE_GENERIC,
		target    = win.LPWSTR(target),
		blob_size = win.DWORD(len(value)),
		blob      = raw_data(value),
		persist   = CRED_PERSIST_LOCAL_MACHINE,
		user      = win.LPWSTR(target),
	}
	return bool(CredWriteW(&entry, 0))
}
