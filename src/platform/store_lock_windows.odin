package platform

import "core:os"
import win32 "core:sys/windows"

store_lock_take :: proc(file: ^os.File) -> Store_Lock {
	at: win32.OVERLAPPED
	if win32.LockFileEx(win32.HANDLE(os.fd(file)), win32.LOCKFILE_EXCLUSIVE_LOCK | win32.LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, &at) {
		return .Held
	}
	switch win32.GetLastError() {
	case win32.ERROR_LOCK_VIOLATION, win32.ERROR_IO_PENDING:
		return .Busy
	}
	return .Unsupported
}
