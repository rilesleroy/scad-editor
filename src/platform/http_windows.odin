package platform

import "core:fmt"
import "core:strings"
import "core:sync"
import win "core:sys/windows"
import "z:core"

foreign import winhttp "system:Winhttp.lib"

@(default_calling_convention = "system")
foreign winhttp {
	WinHttpSetTimeouts :: proc(h: win.HINTERNET, resolve, connect, send, receive: win.c_int) -> win.BOOL ---
	WinHttpSetOption :: proc(h: win.HINTERNET, option: win.DWORD, buffer: win.LPVOID, length: win.DWORD) -> win.BOOL ---
}

WINHTTP_OPTION_DECOMPRESSION :: 118
WINHTTP_DECOMPRESSION_ALL :: 3

win_session: win.HINTERNET
win_session_once: sync.Once

win_session_open :: proc() {
	win_session = win.WinHttpOpen(win.L("ZCAD"), win.WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, nil, nil, 0)
	if win_session == nil {
		return
	}
	WinHttpSetTimeouts(win_session, 20_000, 20_000, 60_000, 300_000)
	flags := win.DWORD(WINHTTP_DECOMPRESSION_ALL)
	WinHttpSetOption(win_session, WINHTTP_OPTION_DECOMPRESSION, &flags, size_of(flags))
}

http_perform :: proc(req: core.Http_Request) -> (status: int, body: []u8, error: string) {
	sync.once_do(&win_session_once, win_session_open)
	if win_session == nil {
		return 0, nil, win_error("open")
	}
	wide_url := win.utf8_to_wstring(req.url, context.temp_allocator)
	parts := win.URL_COMPONENTS {
		dwStructSize      = size_of(win.URL_COMPONENTS),
		dwHostNameLength  = max(win.DWORD),
		dwUrlPathLength   = max(win.DWORD),
		dwExtraInfoLength = max(win.DWORD),
	}
	if !win.WinHttpCrackUrl(wide_url, 0, 0, &parts) {
		return 0, nil, "The address is not valid"
	}
	host, _ := win.wstring_to_utf8(win.LPCWSTR(parts.lpszHostName), int(parts.dwHostNameLength), context.temp_allocator)
	connection := win.WinHttpConnect(win_session, win.utf8_to_wstring(host, context.temp_allocator), parts.nPort, 0)
	if connection == nil {
		return 0, nil, win_error("connect")
	}
	defer win.WinHttpCloseHandle(connection)

	secure := win.DWORD(win.WINHTTP_FLAG_SECURE) if parts.nScheme == win.INTERNET_SCHEME_HTTPS else 0
	method := win.utf8_to_wstring(req.method if req.method != "" else "GET", context.temp_allocator)
	request := win.WinHttpOpenRequest(connection, method, win.LPCWSTR(parts.lpszUrlPath), nil, nil, nil, secure)
	if request == nil {
		return 0, nil, win_error("request")
	}
	defer win.WinHttpCloseHandle(request)

	lines := strings.builder_make(context.temp_allocator)
	for h in req.headers {
		fmt.sbprintf(&lines, "%s: %s\r\n", h.name, h.value)
	}
	header_text := strings.to_string(lines)
	header_ptr: win.LPCWSTR
	header_len: win.DWORD
	if header_text != "" {
		header_ptr = win.utf8_to_wstring(header_text, context.temp_allocator)
		header_len = max(win.DWORD)
	}
	size := win.DWORD(len(req.body))
	if !win.WinHttpSendRequest(request, header_ptr, header_len, raw_data(req.body), size, size, 0) {
		return 0, nil, win_error("send")
	}
	if !win.WinHttpReceiveResponse(request, nil) {
		return 0, nil, win_error("receive")
	}
	code: win.DWORD
	code_size := win.DWORD(size_of(code))
	win.WinHttpQueryHeaders(request, win.WINHTTP_QUERY_STATUS_CODE | win.WINHTTP_QUERY_FLAG_NUMBER, nil, &code, &code_size, nil)

	bytes: [dynamic]u8
	chunk: [16384]u8
	for {
		got: win.DWORD
		if !win.WinHttpReadData(request, &chunk, len(chunk), &got) || len(bytes) + int(got) > HTTP_BODY_LIMIT {
			delete(bytes)
			return int(code), nil, win_error("read")
		}
		if got == 0 {
			return int(code), bytes[:], ""
		}
		append(&bytes, ..chunk[:got])
	}
}

win_error :: proc(step: string) -> string {
	return fmt.tprintf("Network %s failed with Windows error %d", step, win.GetLastError())
}
