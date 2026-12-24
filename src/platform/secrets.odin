package platform

import "core:strings"

Secret_Cache :: struct {
	names:       [dynamic]string,
	values:      [dynamic]string,
	memory_only: bool,
}

secrets: Secret_Cache

secret_get :: proc(name: string) -> string {
	for n, i in secrets.names {
		if n == name {
			return secrets.values[i]
		}
	}
	value := "" if secrets.memory_only else secret_load(name)
	append(&secrets.names, strings.clone(name))
	append(&secrets.values, value)
	return value
}

secret_set :: proc(name, value: string) {
	if secret_get(name) == value {
		return
	}
	if !secrets.memory_only && !secret_store(name, value) {
		return
	}
	for n, i in secrets.names {
		if n == name {
			delete(secrets.values[i])
			secrets.values[i] = strings.clone(value)
		}
	}
}

secrets_forget :: proc() {
	for n in secrets.names {
		delete(n)
	}
	for v in secrets.values {
		delete(v)
	}
	delete(secrets.names)
	delete(secrets.values)
	secrets = {}
}
