package platform

import "base:runtime"
import "core:strings"
import "core:sync"
import "z:core"

HTTP_BODY_LIMIT :: 256 << 20

Http_Job :: struct {
	response:  core.Http_Response,
	delivered: bool,
}

Http_Table :: struct {
	mutex: sync.Mutex,
	next:  u32,
	jobs:  [dynamic]^Http_Job,
}

http_table: Http_Table

shared_allocator :: proc() -> runtime.Allocator {
	return runtime.default_context().allocator
}

http_start :: proc(req: core.Http_Request) -> u32 {
	context.allocator = shared_allocator()
	job := new(Http_Job)
	if sync.guard(&http_table.mutex) {
		http_table.next += 1
		job.response.id = http_table.next
		append(&http_table.jobs, job)
	}
	if !strings.has_prefix(req.url, "https://") && !http_is_local(req.url) {
		http_finish(job, 0, nil, "Only https addresses are allowed")
		return job.response.id
	}
	http_send(job, req)
	return job.response.id
}

http_is_local :: proc(url: string) -> bool {
	rest := strings.trim_prefix(url, "http://")
	if len(rest) == len(url) {
		return false
	}
	end := strings.index_any(rest, "/?#")
	host := rest if end < 0 else rest[:end]
	if strings.contains_rune(host, '@') {
		return false
	}
	if colon := strings.last_index_byte(host, ':'); colon >= 0 {
		host = host[:colon]
	}
	return host == "127.0.0.1" || host == "localhost"
}

http_finish :: proc(job: ^Http_Job, status: int, body: []u8, error: string) {
	context.allocator = shared_allocator()
	if sync.guard(&http_table.mutex) {
		job.response.status = status
		job.response.body = body
		job.response.error = strings.clone(error)
		job.response.done = true
	}
	wake()
}

http_poll :: proc(id: u32) -> (core.Http_Response, bool) {
	sync.guard(&http_table.mutex)
	for job in http_table.jobs {
		if job.response.id != id || job.delivered {
			continue
		}
		if job.response.done {
			job.delivered = true
			return job.response, true
		}
		return {id = id}, true
	}
	return {}, false
}

http_release_delivered :: proc() {
	context.allocator = shared_allocator()
	sync.guard(&http_table.mutex)
	for i := 0; i < len(http_table.jobs); {
		job := http_table.jobs[i]
		if !job.delivered {
			i += 1
			continue
		}
		delete(job.response.body)
		delete(job.response.error)
		free(job)
		unordered_remove(&http_table.jobs, i)
	}
}
