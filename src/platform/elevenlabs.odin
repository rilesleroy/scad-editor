package platform

import "core:encoding/json"
import "core:strings"
import "z:core"

TRANSCRIBE_URL :: #config(ZCAD_TRANSCRIBE_URL, "https://api.elevenlabs.io/v1/speech-to-text")
TRANSCRIBE_MODEL :: "scribe_v2"
TRANSCRIBE_BOUNDARY :: "zcad-7d1f0c5e9b4a48d2"

transcribe_body :: proc(wav: []u8, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "--" + TRANSCRIBE_BOUNDARY + "\r\n")
	strings.write_string(&b, "Content-Disposition: form-data; name=\"model_id\"\r\n\r\n" + TRANSCRIBE_MODEL + "\r\n")
	strings.write_string(&b, "--" + TRANSCRIBE_BOUNDARY + "\r\n")
	strings.write_string(&b, "Content-Disposition: form-data; name=\"tag_audio_events\"\r\n\r\nfalse\r\n")
	strings.write_string(&b, "--" + TRANSCRIBE_BOUNDARY + "\r\n")
	strings.write_string(&b, "Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n")
	strings.write_string(&b, "Content-Type: audio/wav\r\n\r\n")
	strings.write_bytes(&b, wav)
	strings.write_string(&b, "\r\n--" + TRANSCRIBE_BOUNDARY + "--\r\n")
	return b.buf[:]
}

transcribe_start :: proc(key: string, wav: []u8) -> u32 {
	return http_start(
		{
			method = "POST",
			url = TRANSCRIBE_URL,
			headers = {{"xi-api-key", key}, {"Content-Type", "multipart/form-data; boundary=" + TRANSCRIBE_BOUNDARY}},
			body = transcribe_body(wav, context.temp_allocator),
		},
	)
}

transcribe_result :: proc(r: core.Http_Response, allocator := context.allocator) -> (text: string, error: string) {
	if r.error != "" {
		return "", strings.clone(r.error, allocator)
	}
	switch r.status {
	case 200:
	case 401, 403:
		return "", strings.clone("The speech key was rejected", allocator)
	case 429:
		return "", strings.clone("The speech service is busy", allocator)
	case:
		return "", strings.clone("The speech service returned an error", allocator)
	}
	reply: struct {
		text: string,
	}
	if json.unmarshal(r.body, &reply, allocator = context.temp_allocator) != nil {
		return "", strings.clone("The speech service sent an unreadable reply", allocator)
	}
	return strings.clone(strings.trim_space(reply.text), allocator), ""
}
