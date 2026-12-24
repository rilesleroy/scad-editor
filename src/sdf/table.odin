package sdf

@(private)
Table :: struct {
	keys:   []u64,
	values: []i32,
	count:  int,
}

@(private)
EMPTY_KEY :: u64(0)

@(private)
table_free :: proc(t: ^Table) {
	delete(t.keys)
	delete(t.values)
	t^ = {}
}

@(private)
table_clear :: proc(t: ^Table) {
	for &k in t.keys {
		k = EMPTY_KEY
	}
	t.count = 0
}

@(private)
table_home :: #force_inline proc "contextless" (t: ^Table, key: u64) -> int {
	h := key * 0x9E3779B97F4A7C15
	return int((h >> 32) & u64(len(t.keys) - 1))
}

@(private)
table_find :: #force_inline proc "contextless" (t: ^Table, key: u64) -> i32 {
	if len(t.keys) == 0 {
		return -1
	}
	i := table_home(t, key)
	#no_bounds_check for t.keys[i] != EMPTY_KEY {
		if t.keys[i] == key {
			return t.values[i]
		}
		i = (i + 1) & (len(t.keys) - 1)
	}
	return -1
}

@(private)
table_put :: proc(t: ^Table, key: u64, value: i32) {
	if (t.count + 1) * 2 > len(t.keys) {
		keys, values := t.keys, t.values
		size := max(256, len(keys) * 2)
		t.keys = make([]u64, size)
		t.values = make([]i32, size)
		t.count = 0
		for k, i in keys {
			if k != EMPTY_KEY {
				table_put(t, k, values[i])
			}
		}
		delete(keys)
		delete(values)
	}
	i := table_home(t, key)
	for t.keys[i] != EMPTY_KEY {
		if t.keys[i] == key {
			t.values[i] = value
			return
		}
		i = (i + 1) & (len(t.keys) - 1)
	}
	t.keys[i] = key
	t.values[i] = value
	t.count += 1
}

@(private)
table_drop :: proc(t: ^Table, key: u64) {
	if len(t.keys) == 0 {
		return
	}
	mask := len(t.keys) - 1
	i := table_home(t, key)
	for t.keys[i] != key {
		if t.keys[i] == EMPTY_KEY {
			return
		}
		i = (i + 1) & mask
	}
	t.count -= 1
	hole := i
	for {
		i = (i + 1) & mask
		if t.keys[i] == EMPTY_KEY {
			break
		}
		home := table_home(t, t.keys[i])
		if (i - home) & mask >= (i - hole) & mask {
			t.keys[hole] = t.keys[i]
			t.values[hole] = t.values[i]
			hole = i
		}
	}
	t.keys[hole] = EMPTY_KEY
}

@(private)
place_key :: #force_inline proc "contextless" (level: int, c: [3]i32) -> u64 {
	bias :: i32(1 << 19)
	mask :: u64(1 << 20 - 1)
	return u64(level + 1) << 60 | (u64(c.x + bias) & mask) << 40 | (u64(c.y + bias) & mask) << 20 | (u64(c.z + bias) & mask)
}
