#+build linux, windows
package platform

import "core:strings"
import sdl "vendor:sdl3"
import "z:core"

SPEECH_LIMIT :: SPEECH_RATE * 120
SPEECH_SHORTEST :: SPEECH_RATE / 4

Speech :: struct {
	stream:  ^sdl.AudioStream,
	samples: [dynamic]i16,
	request: u32,
	level:   f32,
	final:   string,
	failure: string,
}

speech: Speech

speech_start :: proc() {
	if speech.stream != nil || speech.request != 0 || secret_get(SPEECH_SECRET) == "" {
		return
	}
	speech_set(&speech.failure, "")
	speech_set(&speech.final, "")
	clear(&speech.samples)
	if !sdl.InitSubSystem({.AUDIO}) {
		speech_set(&speech.failure, "No microphone was found")
		return
	}
	spec := sdl.AudioSpec{.S16, 1, SPEECH_RATE}
	speech.stream = sdl.OpenAudioDeviceStream(sdl.AUDIO_DEVICE_DEFAULT_RECORDING, &spec, nil, nil)
	if speech.stream == nil || !sdl.ResumeAudioStreamDevice(speech.stream) {
		speech_close()
		speech_set(&speech.failure, "The microphone could not be opened")
	}
}

speech_stop :: proc() {
	if speech.stream == nil {
		return
	}
	speech_drain()
	speech_close()
	if len(speech.samples) >= SPEECH_SHORTEST {
		wav := wav_encode(speech.samples[:], SPEECH_RATE, context.temp_allocator)
		speech.request = transcribe_start(secret_get(SPEECH_SECRET), wav)
	}
	clear(&speech.samples)
}

speech_poll :: proc() -> (state: core.Speech_State, partial: string, final: string, level: f32) {
	if speech.stream != nil {
		speech_drain()
		if len(speech.samples) >= SPEECH_LIMIT {
			speech_stop()
		} else {
			return .Listening, "", "", speech.level
		}
	}
	if speech.request != 0 {
		response, ok := http_poll(speech.request)
		if ok && !response.done {
			return .Listening, "", "", 0
		}
		speech.request = 0
		text, error := transcribe_result(response, context.temp_allocator)
		speech_set(&speech.failure, error)
		speech_set(&speech.final, text)
		if error == "" {
			return .Idle, "", speech.final, 0
		}
	}
	if speech.failure != "" {
		return .Failed, speech.failure, "", 0
	}
	if secret_get(SPEECH_SECRET) == "" {
		return .Unavailable, "", "", 0
	}
	return .Idle, "", "", 0
}

speech_drain :: proc() {
	chunk: [2048]i16
	for {
		got := sdl.GetAudioStreamData(speech.stream, &chunk, size_of(chunk))
		if got <= 0 {
			return
		}
		fresh := chunk[:int(got) / 2]
		append(&speech.samples, ..fresh)
		speech.level = max(level_from_i16(fresh), speech.level * 0.8)
	}
}

speech_close :: proc() {
	if speech.stream != nil {
		sdl.DestroyAudioStream(speech.stream)
		speech.stream = nil
	}
	sdl.QuitSubSystem({.AUDIO})
	speech.level = 0
}

speech_set :: proc(slot: ^string, text: string) {
	delete(slot^)
	slot^ = strings.clone(text)
}

