package platform_tests

import "core:bytes"
import "core:fmt"
import "core:math"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "z:core"
import "z:platform"

@(test)
script_plays_prompts_and_events :: proc(t: ^testing.T) {
	script: platform.Script
	defer delete(script.steps)
	line, message := platform.script_parse(&script, "prompt make a box\n\nkey ctrl+shift+z\nclick 10 20\nwait 2\nsettle\n")
	testing.expectf(t, message == "", "%d %s", line, message)
	s := fresh()
	defer platform.input_free(&s)
	typed, entered, undone, clicked := false, false, false, false
	frames := 0
	for {
		result, _ := platform.script_advance(&script, &s, frames < 14)
		if result == .Done {
			break
		}
		frames += 1
		platform.input_begin_frame(&s)
		typed |= s.input.text == "make a box"
		entered |= .Enter in s.input.keys_pressed
		undone |= .Z in s.input.keys_pressed && s.input.mods == {.Ctrl, .Shift}
		clicked |= .Left in s.input.released && s.input.mouse == {10, 20}
		platform.input_end_frame(&s)
		testing.expect(t, frames < 100)
	}
	testing.expect(t, typed && entered && undone && clicked)
	testing.expect_value(t, frames, 14)
	testing.expect_value(t, s.input.keys_down, bit_set[core.Key_Code]{})
}

@(test)
script_reports_the_bad_line :: proc(t: ^testing.T) {
	for source in ([?]string{"wait 1\nfly 3", "wait 1\nclick 3", "wait 1\nkey hyper", "wait 1\nresize 0 0"}) {
		script: platform.Script
		defer delete(script.steps)
		line, message := platform.script_parse(&script, source)
		testing.expect_value(t, line, 2)
		testing.expect(t, message != "")
	}
}

@(test)
wav_header_and_level :: proc(t: ^testing.T) {
	samples: [1600]i16
	wav := platform.wav_encode(samples[:], 16000)
	defer delete(wav)
	testing.expect_value(t, len(wav), 44 + 3200)
	testing.expect_value(t, string(wav[:4]), "RIFF")
	testing.expect_value(t, string(wav[8:16]), "WAVEfmt ")
	testing.expect_value(t, string(wav[24:28]), "\x80\x3e\x00\x00")
	testing.expect_value(t, string(wav[40:44]), "\x80\x0c\x00\x00")
	testing.expect_value(t, platform.level_from_i16(samples[:]), 0)
	for &s, i in samples {
		s = i16(math.sin(f32(i) * 0.2) * 20000)
	}
	loud := platform.level_from_i16(samples[:])
	for &s in samples {
		s /= 100
	}
	quiet := platform.level_from_i16(samples[:])
	testing.expect(t, loud > 0.9 && loud <= 1 && quiet > 0.1 && quiet < 0.5)
}

@(test)
transcription_request_and_reply :: proc(t: ^testing.T) {
	body := platform.transcribe_body(transmute([]u8)string("WAVDATA"))
	defer delete(body)
	testing.expect(t, bytes.contains(body, transmute([]u8)string("name=\"model_id\"")))
	testing.expect(t, bytes.contains(body, transmute([]u8)string("\r\n\r\nWAVDATA\r\n--")))
	testing.expect(t, bytes.has_suffix(body, transmute([]u8)string("--\r\n")))
	reply := `{"language_code":"en","text":" make a \"bracket\" ","words":[]}`
	text, error := platform.transcribe_result({status = 200, body = transmute([]u8)reply, done = true})
	defer delete(text)
	testing.expect_value(t, text, `make a "bracket"`)
	testing.expect_value(t, error, "")
	_, refused := platform.transcribe_result({status = 401, done = true})
	defer delete(refused)
	testing.expect(t, refused != "")
}

user_data: sync.Mutex

@(test)
secrets_survive_and_are_private :: proc(t: ^testing.T) {
	sync.guard(&user_data)
	when ODIN_OS == .Linux {
		folder, _ := os.make_directory_temp("", "zcad-test-*", context.temp_allocator)
		os.set_env("XDG_CONFIG_HOME", folder)
		defer os.remove_all(folder)
	}
	first := fmt.tprintf("test-one-%d", os.get_pid())
	second := fmt.tprintf("test-two-%d", os.get_pid())
	defer platform.secrets_forget()
	platform.secret_set(first, "key with spaces\nand lines")
	platform.secret_set(second, "other")
	platform.secret_set(second, "changed")
	platform.secrets_forget()
	testing.expect_value(t, platform.secret_get(first), "key with spaces\nand lines")
	testing.expect_value(t, platform.secret_get(second), "changed")
	when ODIN_OS == .Linux {
		path := strings.concatenate({folder, "/zcad/secrets"}, context.temp_allocator)
		info, err := os.stat(path, context.temp_allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, info.mode, os.Permissions{.Read_User, .Write_User})
	}
	platform.secret_set(first, "")
	platform.secret_set(second, "")
	platform.secrets_forget()
	testing.expect_value(t, platform.secret_get(first), "")
	testing.expect_value(t, platform.secret_get(second), "")
}

@(test)
headless_runs_never_see_real_secrets :: proc(t: ^testing.T) {
	sync.guard(&user_data)
	when ODIN_OS == .Linux {
		folder, _ := os.make_directory_temp("", "zcad-headless-*", context.temp_allocator)
		os.set_env("XDG_CONFIG_HOME", folder)
		defer os.remove_all(folder)
	}
	name := fmt.tprintf("test-real-%d", os.get_pid())
	platform.secrets_forget()
	platform.secret_set(name, "real key")
	testing.expect_value(t, platform.secret_get(name), "real key")
	defer {
		platform.secrets_forget()
		platform.secret_set(name, "")
		platform.secrets_forget()
		platform.store_forget()
	}

	for options in ([?]platform.Options{{script = "a"}, {screenshot = "a.png"}, {frames = 1}}) {
		testing.expect(t, platform.prepare_host(options))
		host := &platform.state.host
		testing.expect_value(t, host.secret_get(name), "")
		host.secret_set(name, "typed in a script")
		testing.expect_value(t, host.secret_get(name), "typed in a script")
		testing.expect(t, platform.store.memory_only)
		platform.secrets_forget()
		testing.expect_value(t, platform.secret_get(name), "real key")
	}

	testing.expect(t, platform.prepare_host({script = "a", frames = 3}))
	platform.state.host.secret_set(name, "")
	platform.secrets_forget()
	testing.expect_value(t, platform.secret_get(name), "real key")
	testing.expect(t, !platform.prepare_host({open_path = "a.zcad"}))
	testing.expect_value(t, platform.state.host.secret_get(name), "real key")
}

@(test)
store_keeps_files_and_headless_does_not :: proc(t: ^testing.T) {
	sync.guard(&user_data)
	folder, _ := os.make_directory_temp("", "zcad-store-*", context.temp_allocator)
	defer os.remove_all(folder)
	platform.store_forget()
	defer platform.store_forget()
	platform.store.folder = strings.clone(folder, platform.shared_allocator())

	big := make([]u8, 30_000_000)
	defer delete(big)
	for &b, i in big {
		b = u8(i * 7)
	}
	testing.expect(t, platform.store_get("current.zcad") == nil)
	testing.expect(t, platform.store_set("current.zcad", transmute([]u8)string("first")))
	started := time.tick_now()
	testing.expect(t, platform.store_set("current.zcad", big))
	fmt.eprintfln("saving 30 MB took %.1f ms", time.duration_milliseconds(time.tick_since(started)))
	back := platform.store_get("current.zcad")
	testing.expect(t, bytes.equal(back, big))
	delete(back)
	left, _ := os.read_all_directory_by_path(folder, context.temp_allocator)
	testing.expect_value(t, len(left), 2)
	for f in left {
		testing.expect(t, f.name == "current.zcad" || f.name == platform.STORE_LOCK, f.name)
	}
	for name in ([?]string{"", "../x", "a/b", "a\\b", ".hidden", "c:x"}) {
		testing.expect(t, !platform.store_set(name, big[:1]), name)
	}

	delete(platform.store.folder, platform.shared_allocator())
	platform.store.folder = strings.clone("/nonexistent/zcad", platform.shared_allocator())
	testing.expect(t, !platform.store_set("current.zcad", big[:1]))
	testing.expect(t, platform.store_failed("current.zcad"), "a failed save is remembered")
	testing.expect(t, !platform.store_failed("settings"))
	delete(platform.store.folder, platform.shared_allocator())
	platform.store.folder = strings.clone(folder, platform.shared_allocator())
	testing.expect(t, platform.store_set("current.zcad", big))
	testing.expect(t, !platform.store_failed("current.zcad"))

	other := os.write_entire_file(platform.store_path("current.zcad"), "from another window")
	testing.expect(t, other == nil)
	testing.expect(t, !platform.store_set("current.zcad", big), "another window's save is not overwritten")
	testing.expect(t, platform.store_clash("current.zcad") && platform.store_failed("current.zcad"))
	testing.expect(t, !platform.store_set("current.zcad", nil), "nor removed")
	theirs := platform.store_get("current.zcad")
	testing.expect_value(t, string(theirs), "from another window")
	delete(theirs)
	testing.expect(t, !platform.store_clash("current.zcad"))
	testing.expect(t, platform.store_set("current.zcad", big), "once read it can be replaced")

	platform.store.take = proc(file: ^os.File) -> platform.Store_Lock {return .Busy}
	began := time.tick_now()
	testing.expect(t, !platform.store_set("current.zcad", big[:9]), "a busy lock refuses the save")
	waited := time.duration_milliseconds(time.tick_since(began))
	testing.expectf(t, waited < 150, "waited %v ms", waited)
	testing.expect(t, platform.store_failed("current.zcad") && !platform.store_clash("current.zcad"), "a busy lock is not a clash")
	platform.store.take = proc(file: ^os.File) -> platform.Store_Lock {return .Unsupported}
	testing.expect(t, platform.store_set("current.zcad", big[:9]), "a drive without locks still saves")
	testing.expect(t, !platform.store_failed("current.zcad"))
	again := os.write_entire_file(platform.store_path("current.zcad"), "from another window")
	testing.expect(t, again == nil)
	testing.expect(t, !platform.store_set("current.zcad", big) && platform.store_clash("current.zcad"), "and still notices another window")
	delete(platform.store_get("current.zcad"))
	platform.store.take = nil
	testing.expect(t, platform.store_set("current.zcad", big), "a free lock saves again")
	platform.store.memory_only = true
	testing.expect(t, platform.store_get("current.zcad") == nil, "a headless run starts empty")
	testing.expect(t, platform.store_set("current.zcad", big[:3]))
	testing.expect(t, platform.store_set("current.zcad", big[:4]))
	kept := platform.store_get("current.zcad")
	testing.expect_value(t, len(kept), 4)
	delete(kept)
	testing.expect(t, platform.store_set("current.zcad", nil))
	testing.expect(t, platform.store_get("current.zcad") == nil)

	platform.store.memory_only = false
	untouched := platform.store_get("current.zcad")
	testing.expect_value(t, len(untouched), len(big))
	delete(untouched)
	testing.expect(t, platform.store_set("current.zcad", nil))
	testing.expect(t, platform.store_set("current.zcad", nil), "removing twice is fine")
	testing.expect(t, platform.store_get("current.zcad") == nil)
}

Server :: struct {
	socket: net.TCP_Socket,
	seen:   [4096]u8,
	length: int,
}

serve_once :: proc(data: rawptr) {
	server := (^Server)(data)
	client, _, err := net.accept_tcp(server.socket)
	if err != nil {
		return
	}
	defer net.close(client)
	for !strings.has_suffix(string(server.seen[:server.length]), "ping") {
		n, receive_err := net.recv_tcp(client, server.seen[server.length:])
		if receive_err != nil || n == 0 {
			break
		}
		server.length += n
	}
	reply := "HTTP/1.1 201 Created\r\nContent-Length: 4\r\nConnection: close\r\n\r\npong"
	net.send_tcp(client, transmute([]u8)reply)
}

wait_for :: proc(id: u32) -> core.Http_Response {
	for _ in 0 ..< 1000 {
		response, ok := platform.http_poll(id)
		if !ok || response.done {
			return response
		}
		time.sleep(10 * time.Millisecond)
	}
	return {error = "timed out"}
}

@(test)
http_round_trip :: proc(t: ^testing.T) {
	server: Server
	socket, err := net.listen_tcp({net.IP4_Loopback, 0})
	testing.expect(t, err == nil)
	server.socket = socket
	defer net.close(socket)
	endpoint, _ := net.bound_endpoint(socket)
	worker := thread.create_and_start_with_data(&server, serve_once)
	defer thread.destroy(worker)
	id := platform.http_start(
		{
			method = "POST",
			url = fmt.tprintf("http://127.0.0.1:%d/v1/echo?q=1", endpoint.port),
			headers = {{"X-Test", "yes"}, {"Content-Type", "text/plain"}},
			body = transmute([]u8)string("ping"),
		},
	)
	response := wait_for(id)
	testing.expect_value(t, response.error, "")
	testing.expect_value(t, response.status, 201)
	testing.expect_value(t, string(response.body), "pong")
	seen := string(server.seen[:server.length])
	testing.expect(t, strings.has_prefix(seen, "POST /v1/echo?q=1 HTTP/1.1\r\n"), seen)
	testing.expect(t, strings.contains(seen, "X-Test: yes\r\n"), seen)
	_, again := platform.http_poll(id)
	testing.expect(t, !again, "a finished response is delivered once")

	refused := wait_for(platform.http_start({url = "http://example.com/"}))
	testing.expect(t, refused.error != "", "plain http leaves this machine only as an error")
	platform.http_release_delivered()
}

@(test)
plain_http_is_only_for_this_machine :: proc(t: ^testing.T) {
	testing.expect(t, platform.http_is_local("http://localhost:8080/x"))
	testing.expect(t, platform.http_is_local("http://127.0.0.1"))
	testing.expect(t, !platform.http_is_local("http://localhost.evil.com/"))
	testing.expect(t, !platform.http_is_local("http://localhost:1@evil.com/"))
	testing.expect(t, !platform.http_is_local("https://localhost/"))
}
