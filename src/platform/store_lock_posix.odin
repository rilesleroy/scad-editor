#+build linux, darwin
package platform

import "core:os"
import "core:sys/posix"

store_lock_take :: proc(file: ^os.File) -> Store_Lock {
	if posix.lockf(posix.FD(os.fd(file)), .TLOCK, 0) == .OK {
		return .Held
	}
	#partial switch posix.errno() {
	case .EACCES, .EAGAIN, .EINTR:
		return .Busy
	}
	return .Unsupported
}
