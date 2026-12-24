package platform

import "z:core"

Speech :: struct {
	state:     core.Speech_State,
	level:     f32,
	partial:   string,
	final:     string,
	has_final: bool,
}

speech: Speech

speech_start :: proc() {
	if speech.state == .Listening || !page_speech_supported() {
		return
	}
	speech_replace(&speech.partial, "")
	speech_replace(&speech.final, "")
	speech.has_final = false
	speech.level = 0
	speech.state = .Listening
	page_speech_start()
}

speech_stop :: proc() {
	if speech.state == .Listening {
		page_speech_stop()
	}
}

speech_poll :: proc() -> (state: core.Speech_State, partial: string, final: string, level: f32) {
	if speech.has_final {
		speech.has_final = false
		return .Idle, "", speech.final, 0
	}
	#partial switch speech.state {
	case .Listening:
		return .Listening, speech.partial, "", speech.level
	case .Failed:
		return .Failed, speech.partial, "", 0
	}
	return .Idle if page_speech_supported() else .Unavailable, "", "", 0
}

speech_replace :: proc(slot: ^string, text: string) {
	delete(slot^)
	slot^ = text
}

@(export)
zcad_speech :: proc "c" (outcome: core.Speech_State, text: [^]u8, length: int) {
	context = win.ctx
	words := string(text[:length])
	speech.state = outcome
	if outcome == .Idle {
		speech_replace(&speech.final, words)
		speech.has_final = length > 0
		return
	}
	speech_replace(&speech.partial, words)
}

@(export)
zcad_speech_level :: proc "c" (level: f32) {
	speech.level = max(level, speech.level * 0.8)
}
