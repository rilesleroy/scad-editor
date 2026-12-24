#+build linux, darwin
package platform

import "core:os"
import "core:sys/posix"

store_lock_take :: proc(file: ^os.File) -> bool {
	return posix.lockf(posix.FD(os.fd(file)), .TLOCK, 0) == .OK
}
