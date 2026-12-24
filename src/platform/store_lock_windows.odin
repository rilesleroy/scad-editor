package platform

import "core:os"
import win32 "core:sys/windows"

store_lock_take :: proc(file: ^os.File) -> bool {
	at: win32.OVERLAPPED
	return bool(win32.LockFileEx(win32.HANDLE(os.fd(file)), win32.LOCKFILE_EXCLUSIVE_LOCK | win32.LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, &at))
}
