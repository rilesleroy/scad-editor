package platform

import "core:math"

SPEECH_RATE :: 16_000

wav_encode :: proc(samples: []i16, rate: int, allocator := context.allocator) -> []u8 {
	data_size := len(samples) * 2
	out := make([]u8, 44 + data_size, allocator)
	copy(out[0:], "RIFF")
	put_u32(out[4:], u32(36 + data_size))
	copy(out[8:], "WAVEfmt ")
	put_u32(out[16:], 16)
	put_u16(out[20:], 1)
	put_u16(out[22:], 1)
	put_u32(out[24:], u32(rate))
	put_u32(out[28:], u32(rate * 2))
	put_u16(out[32:], 2)
	put_u16(out[34:], 16)
	copy(out[36:], "data")
	put_u32(out[40:], u32(data_size))
	for s, i in samples {
		put_u16(out[44 + i * 2:], u16(s))
	}
	return out
}

put_u16 :: proc(out: []u8, v: u16) {
	out[0] = u8(v)
	out[1] = u8(v >> 8)
}

put_u32 :: proc(out: []u8, v: u32) {
	put_u16(out, u16(v))
	put_u16(out[2:], u16(v >> 16))
}

level_from_i16 :: proc(samples: []i16) -> f32 {
	sum: f64
	for s in samples {
		v := f64(s) / 32768
		sum += v * v
	}
	return level_from_power(sum, len(samples))
}

level_from_f32 :: proc(samples: []f32) -> f32 {
	sum: f64
	for s in samples {
		sum += f64(s) * f64(s)
	}
	return level_from_power(sum, len(samples))
}

level_from_power :: proc(sum: f64, count: int) -> f32 {
	if count == 0 || sum <= 0 {
		return 0
	}
	decibels := 10 * math.log10(sum / f64(count))
	return f32(clamp((decibels + 60) / 50, 0, 1))
}
