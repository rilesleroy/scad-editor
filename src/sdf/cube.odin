package sdf

@(private)
Cube_Case :: struct {
	parts:     u8,
	ambiguous: u8,
	doubtful:  u8,
	part:      [12]u8,
	partner:   [3][12]u8,
}

@(private)
cube_cases: [256]Cube_Case

@(private)
NO_EDGE :: u8(255)

@(private)
edge_ends :: proc "contextless" (e: int) -> (c0, c1: int) {
	i := e & 3
	switch e >> 2 {
	case 0:
		c0 = (i & 1) << 1 | (i >> 1) << 2
		c1 = c0 | 1
	case 1:
		c0 = (i & 1) | (i >> 1) << 2
		c1 = c0 | 2
	case:
		c0 = (i & 1) | (i >> 1) << 1
		c1 = c0 | 4
	}
	return
}

@(init, private)
cube_cases_init :: proc "contextless" () {
	for config in 0 ..< 256 {
		cube_case_make(&cube_cases[config], config, 0)
	}
}

@(private)
cube_case_make :: proc "contextless" (cc: ^Cube_Case, config: int, bridged: u8) {
	{
		cc^ = {}
		group: [12]int
		crossed: [12]bool
		for e in 0 ..< 12 {
			c0, c1 := edge_ends(e)
			crossed[e] = (config >> uint(c0)) & 1 != (config >> uint(c1)) & 1
			group[e] = e
			cc.part[e] = NO_EDGE
		}
		for axis in 0 ..< 3 {
			for e in 0 ..< 12 {
				cc.partner[axis][e] = NO_EDGE
			}
			for side in 0 ..< 2 {
				on_face: [4]int
				count := 0
				for e in 0 ..< 12 {
					c0, c1 := edge_ends(e)
					if crossed[e] && (c0 >> uint(axis)) & 1 == side && (c1 >> uint(axis)) & 1 == side {
						on_face[count] = e
						count += 1
					}
				}
				if count == 2 {
					join(&group, on_face[0], on_face[1])
				}
				if count != 4 {
					continue
				}
				face := u8(1) << uint(axis * 2 + side)
				cc.doubtful |= face
				if side == 0 {
					cc.ambiguous |= 1 << uint(axis)
				}
				keyed := config if bridged & face == 0 else ~config
				for i in 0 ..< 4 {
					for j in i + 1 ..< 4 {
						if inner_corner(keyed, on_face[i]) == inner_corner(keyed, on_face[j]) {
							join(&group, on_face[i], on_face[j])
							if side == 0 {
								cc.partner[axis][on_face[i]] = u8(on_face[j])
								cc.partner[axis][on_face[j]] = u8(on_face[i])
							}
						}
					}
				}
			}
		}
		for e in 0 ..< 12 {
			if !crossed[e] {
				continue
			}
			for f in 0 ..< e {
				if crossed[f] && group[f] == group[e] {
					cc.part[e] = cc.part[f]
					break
				}
			}
			if cc.part[e] == NO_EDGE {
				cc.part[e] = cc.parts
				cc.parts += 1
			}
		}
	}
}

@(private)
join :: proc "contextless" (group: ^[12]int, a, b: int) {
	from, to := group[a], group[b]
	for i in 0 ..< 12 {
		if group[i] == from {
			group[i] = to
		}
	}
}

@(private)
inner_corner :: proc "contextless" (config, e: int) -> int {
	c0, c1 := edge_ends(e)
	return c0 if (config >> uint(c0)) & 1 != 0 else c1
}
