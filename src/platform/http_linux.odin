package platform

import "base:runtime"
import "core:c"
import "core:dynlib"
import "core:fmt"
import "core:strings"
import "core:sync"
import "z:core"

CURLOPT_WRITEDATA :: 10001
CURLOPT_URL :: 10002
CURLOPT_ERRORBUFFER :: 10010
CURLOPT_POSTFIELDS :: 10015
CURLOPT_HTTPHEADER :: 10023
CURLOPT_CUSTOMREQUEST :: 10036
CURLOPT_ACCEPT_ENCODING :: 10102
CURLOPT_LOW_SPEED_LIMIT :: 19
CURLOPT_LOW_SPEED_TIME :: 20
CURLOPT_NOBODY :: 44
CURLOPT_CONNECTTIMEOUT :: 78
CURLOPT_NOSIGNAL :: 99
CURLOPT_WRITEFUNCTION :: 20011
CURLOPT_POSTFIELDSIZE_LARGE :: 30120
CURLINFO_RESPONSE_CODE :: 0x200002
CURL_GLOBAL_DEFAULT :: 3

Curl_Write :: #type proc "c" (data: [^]u8, size, count: c.size_t, user: rawptr) -> c.size_t

Curl :: struct {
	global_init:  proc "c" (flags: c.long) -> c.int,
	easy_init:    proc "c" () -> rawptr,
	easy_setopt:  proc "c" (h: rawptr, option: c.int, #c_vararg args: ..any) -> c.int,
	easy_perform: proc "c" (h: rawptr) -> c.int,
	easy_getinfo: proc "c" (h: rawptr, info: c.int, #c_vararg args: ..any) -> c.int,
	easy_cleanup: proc "c" (h: rawptr),
	easy_strerror: proc "c" (code: c.int) -> cstring,
	slist_append: proc "c" (list: rawptr, text: cstring) -> rawptr,
	slist_free_all: proc "c" (list: rawptr),
	_lib:         dynlib.Library,
}

curl: Curl
curl_ready: bool
curl_once: sync.Once

curl_load :: proc() {
	names := [?]string{"libcurl.so.4", "libcurl-gnutls.so.4", "libcurl.so"}
	for name in names {
		count, ok := dynlib.initialize_symbols(&curl, name, "curl_", "_lib")
		if ok && count >= 9 {
			curl_ready = curl.global_init(CURL_GLOBAL_DEFAULT) == 0
			return
		}
	}
}

Curl_Sink :: struct {
	ctx:   runtime.Context,
	bytes: [dynamic]u8,
}

curl_receive :: proc "c" (data: [^]u8, size, count: c.size_t, user: rawptr) -> c.size_t {
	sink := (^Curl_Sink)(user)
	context = sink.ctx
	n := size * count
	if len(sink.bytes) + int(n) > HTTP_BODY_LIMIT {
		return 0
	}
	append(&sink.bytes, ..data[:n])
	return n
}

http_perform :: proc(req: core.Http_Request) -> (status: int, body: []u8, error: string) {
	sync.once_do(&curl_once, curl_load)
	if !curl_ready {
		return 0, nil, "libcurl is not installed"
	}
	handle := curl.easy_init()
	if handle == nil {
		return 0, nil, "Could not start a request"
	}
	defer curl.easy_cleanup(handle)

	sink := Curl_Sink {
		ctx = context,
	}
	message: [256]u8
	headers: rawptr
	defer curl.slist_free_all(headers)
	for h in req.headers {
		line := fmt.tprintf("%s: %s", h.name, h.value)
		headers = curl.slist_append(headers, strings.clone_to_cstring(line, context.temp_allocator))
	}
	headers = curl.slist_append(headers, "Expect:")

	url := strings.clone_to_cstring(req.url, context.temp_allocator)
	method := strings.clone_to_cstring(req.method if req.method != "" else "GET", context.temp_allocator)
	curl.easy_setopt(handle, CURLOPT_URL, url)
	curl.easy_setopt(handle, CURLOPT_CUSTOMREQUEST, method)
	curl.easy_setopt(handle, CURLOPT_HTTPHEADER, headers)
	curl.easy_setopt(handle, CURLOPT_ACCEPT_ENCODING, cstring(""))
	curl.easy_setopt(handle, CURLOPT_ERRORBUFFER, rawptr(&message))
	curl.easy_setopt(handle, CURLOPT_WRITEFUNCTION, Curl_Write(curl_receive))
	curl.easy_setopt(handle, CURLOPT_WRITEDATA, rawptr(&sink))
	curl.easy_setopt(handle, CURLOPT_NOSIGNAL, c.long(1))
	curl.easy_setopt(handle, CURLOPT_CONNECTTIMEOUT, c.long(20))
	curl.easy_setopt(handle, CURLOPT_LOW_SPEED_LIMIT, c.long(1))
	curl.easy_setopt(handle, CURLOPT_LOW_SPEED_TIME, c.long(300))
	if req.method == "HEAD" {
		curl.easy_setopt(handle, CURLOPT_NOBODY, c.long(1))
	} else if len(req.body) > 0 {
		curl.easy_setopt(handle, CURLOPT_POSTFIELDSIZE_LARGE, i64(len(req.body)))
		curl.easy_setopt(handle, CURLOPT_POSTFIELDS, rawptr(raw_data(req.body)))
	}

	code := curl.easy_perform(handle)
	response: c.long
	curl.easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &response)
	if code != 0 {
		delete(sink.bytes)
		text := string(cstring(&message[0]))
		if text == "" {
			text = string(curl.easy_strerror(code))
		}
		return int(response), nil, fmt.tprint(text)
	}
	return int(response), sink.bytes[:], ""
}
