#+build !linux
package test_views

import "core:time"

cpu_ms :: proc() -> f64 {
	return time.duration_milliseconds(time.tick_since({}))
}
