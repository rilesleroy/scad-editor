#+build darwin
package platform

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import AV "vendor:darwin/AVFoundation"
import "z:core"

foreign import Speech_Framework "system:Speech.framework"

foreign Speech_Framework {
	SFSpeechErrorDomain: ^NS.String
}

SPEECH_AUTHORIZED :: 3

Speech_Phase :: enum u8 {
	Idle,
	Asking,
	Allowed,
	Running,
	Finishing,
	Failed,
}

Speech :: struct {
	mutex:      sync.Mutex,
	phase:      Speech_Phase,
	generation: uint,
	level:      f32,
	partial:    string,
	final:      string,
	message:    string,
	has_final:  bool,
	shown:      [3]string,
	engine:     ^AV.AudioEngine,
	recognizer: ^NS.Object,
	request:    ^NS.Object,
	task:       ^NS.Object,
	on_allowed: Block,
	on_mic:     Block,
	on_tap:     Block,
	on_result:  Block,
}

speech: Speech

send :: intrinsics.objc_send

speech_supported :: proc() -> bool {
	NS.scoped_autoreleasepool()
	info := NS.Bundle.mainBundle()
	for key in ([?]string{"NSSpeechRecognitionUsageDescription", "NSMicrophoneUsageDescription"}) {
		if send(rawptr, info, "objectForInfoDictionaryKey:", ns_string(key)) == nil {
			return false
		}
	}
	return intrinsics.objc_find_class("SFSpeechRecognizer") != nil
}

speech_start :: proc() {
	if !speech_supported() {
		return
	}
	if sync.guard(&speech.mutex) {
		if speech.phase != .Idle && speech.phase != .Failed {
			return
		}
		speech.phase = .Asking
		speech.has_final = false
		speech.level = 0
		speech_replace(&speech.partial, "")
		speech_replace(&speech.final, "")
	}
	speech.on_allowed = block_make(rawptr(speech_allowed))
	class := intrinsics.objc_find_class("SFSpeechRecognizer")
	send(nil, (^NS.Object)(class), "requestAuthorization:", rawptr(&speech.on_allowed))
}

speech_allowed :: proc "c" (block: ^Block, status: NS.Integer) {
	context = runtime.default_context()
	NS.scoped_autoreleasepool()
	if status != SPEECH_AUTHORIZED {
		speech_fail("Speech recognition is not allowed in Settings")
		return
	}
	speech.on_mic = block_make(rawptr(speech_mic_allowed))
	device := intrinsics.objc_find_class("AVCaptureDevice")
	send(nil, (^NS.Object)(device), "requestAccessForMediaType:completionHandler:", ns_string("soun"), rawptr(&speech.on_mic))
}

speech_mic_allowed :: proc "c" (block: ^Block, granted: bool) {
	context = runtime.default_context()
	if !granted {
		speech_fail("The microphone is not allowed in Settings")
		return
	}
	if sync.guard(&speech.mutex) {
		if speech.phase == .Asking {
			speech.phase = .Allowed
		}
	}
	wake()
}

speech_fail :: proc(message: string) {
	if sync.guard(&speech.mutex) {
		speech.phase = .Failed
		speech_replace(&speech.message, message)
	}
	wake()
}

speech_replace :: proc(slot: ^string, text: string) {
	delete(slot^)
	slot^ = strings.clone(text)
}

speech_listen :: proc() -> bool {
	NS.scoped_autoreleasepool()
	when IS_IOS {
		session := AV.AudioSession.sharedInstance()
		if ok, _ := session->setCategory(ns_string("AVAudioSessionCategoryRecord")); !ok {
			return false
		}
		if ok, _ := session->setActive(true); !ok {
			return false
		}
	}
	recognizer := send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("SFSpeechRecognizer")), "alloc")
	speech.recognizer = send(^NS.Object, recognizer, "init")
	if speech.recognizer == nil || !send(bool, speech.recognizer, "isAvailable") {
		return false
	}
	request := send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("SFSpeechAudioBufferRecognitionRequest")), "alloc")
	speech.request = send(^NS.Object, request, "init")
	send(nil, speech.request, "setShouldReportPartialResults:", bool(true))
	if send(bool, speech.recognizer, "supportsOnDeviceRecognition") {
		send(nil, speech.request, "setRequiresOnDeviceRecognition:", bool(true))
	}

	speech.engine = (^AV.AudioEngine)(AV.AudioEngine.alloc()->init())
	node := speech.engine->inputNode()
	format := node->outputFormatForBus(0)
	if format == nil || format->sampleRate() <= 0 || format->channelCount() == 0 {
		return false
	}
	speech.on_tap = block_make(rawptr(speech_tap), speech.request)
	node->installTapOnBus(0, 1024, format, (AV.AudioNodeTapBlock)(&speech.on_tap))
	speech.generation += 1
	speech.on_result = block_make(rawptr(speech_result), rawptr(uintptr(speech.generation)))
	task := send(
		^NS.Object,
		speech.recognizer,
		"recognitionTaskWithRequest:resultHandler:",
		speech.request,
		rawptr(&speech.on_result),
	)
	if task != nil {
		speech.task = send(^NS.Object, task, "retain")
	}
	speech.engine->prepare()
	started, _ := speech.engine->startAndReturnError()
	return started && task != nil
}

speech_tap :: proc "c" (block: ^Block, buffer: ^AV.AudioPCMBuffer, time: ^AV.AudioTime) {
	context = runtime.default_context()
	send(nil, (^NS.Object)(block.user), "appendAudioPCMBuffer:", buffer)
	channels := buffer->floatChannelData()
	if channels == nil {
		return
	}
	samples := ([^]f32)(channels^)[:int(buffer->frameLength())]
	level := level_from_f32(samples)
	if sync.guard(&speech.mutex) {
		speech.level = max(level, speech.level * 0.8)
	}
	wake()
}

speech_result :: proc "c" (block: ^Block, result: ^NS.Object, error: ^NS.Error) {
	context = runtime.default_context()
	NS.scoped_autoreleasepool()
	if sync.guard(&speech.mutex) {
		if uint(uintptr(block.user)) != speech.generation || (speech.phase != .Running && speech.phase != .Finishing) {
			return
		}
		if result != nil {
			best := send(^NS.Object, result, "bestTranscription")
			text := odin_string(send(^NS.String, best, "formattedString"))
			if text != "" {
				speech_replace(&speech.partial, text)
			}
		}
		if error != nil || (result != nil && send(bool, result, "isFinal")) {
			if error != nil && speech.partial == "" && speech.phase == .Running {
				speech.phase = .Failed
				speech_replace(&speech.message, odin_string(error->localizedDescription()))
			} else {
				speech_replace(&speech.final, speech.partial)
				speech.has_final = true
			}
		}
	}
	wake()
}

speech_stop :: proc() {
	sync.lock(&speech.mutex)
	phase := speech.phase
	#partial switch phase {
	case .Asking, .Allowed:
		speech.phase = .Idle
	case .Running:
		speech.phase = .Finishing
	}
	sync.unlock(&speech.mutex)
	if phase == .Running {
		speech.engine->stop()
		speech.engine->inputNode()->removeTapOnBus(0)
		send(nil, speech.request, "endAudio")
	}
}

speech_teardown :: proc() {
	if speech.engine != nil {
		speech.engine->stop()
		speech.engine->inputNode()->removeTapOnBus(0)
		speech.engine->release()
		speech.engine = nil
	}
	if speech.task != nil {
		send(nil, speech.task, "cancel")
	}
	for slot in ([?]^^NS.Object{&speech.task, &speech.request, &speech.recognizer}) {
		if slot^ != nil {
			send(nil, slot^, "release")
			slot^ = nil
		}
	}
	when IS_IOS {
		AV.AudioSession.sharedInstance()->setActive(false)
	}
}

speech_poll :: proc() -> (state: core.Speech_State, partial: string, final: string, level: f32) {
	sync.lock(&speech.mutex)
	phase := speech.phase
	finished := speech.has_final || phase == .Failed
	if phase == .Allowed {
		speech.phase = .Running
	}
	sync.unlock(&speech.mutex)

	if phase == .Allowed && !speech_listen() {
		speech_fail("Speech recognition could not start")
		finished = true
	}
	if finished {
		speech_teardown()
	}

	sync.guard(&speech.mutex)
	speech_replace(&speech.shown[0], speech.partial)
	speech_replace(&speech.shown[1], speech.final)
	speech_replace(&speech.shown[2], speech.message)
	if speech.has_final {
		speech.has_final = false
		speech.phase = .Idle
		return .Idle, "", speech.shown[1], 0
	}
	switch speech.phase {
	case .Idle:
		return .Idle if speech_supported() else .Unavailable, "", "", 0
	case .Failed:
		return .Failed, speech.shown[2], "", 0
	case .Asking, .Allowed, .Running, .Finishing:
	}
	return .Listening, speech.shown[0], "", speech.level
}
