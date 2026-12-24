package test_views

import "core:sys/linux"

cpu_ms :: proc() -> f64 {
	t, _ := linux.clock_gettime(.THREAD_CPUTIME_ID)
	return f64(t.time_sec) * 1e3 + f64(t.time_nsec) * 1e-6
}
