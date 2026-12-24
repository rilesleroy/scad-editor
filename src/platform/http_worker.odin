#+build linux, windows
package platform

import "base:runtime"
import "core:strings"
import "core:thread"
import "z:core"

Http_Work :: struct {
	job: ^Http_Job,
	req: core.Http_Request,
}

http_send :: proc(job: ^Http_Job, req: core.Http_Request) {
	work := new(Http_Work)
	work.job = job
	work.req = http_request_clone(req)
	worker := thread.create_and_start_with_data(work, http_work, self_cleanup = true)
	if worker == nil {
		http_finish(job, 0, nil, "Could not start a network thread")
		http_request_free(work.req)
		free(work)
	}
}

http_work :: proc(data: rawptr) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	work := (^Http_Work)(data)
	status, body, error := http_perform(work.req)
	http_finish(work.job, status, body, error)
	http_request_free(work.req)
	free(work)
}

http_request_clone :: proc(req: core.Http_Request) -> core.Http_Request {
	headers := make([]core.Http_Header, len(req.headers))
	for h, i in req.headers {
		headers[i] = {strings.clone(h.name), strings.clone(h.value)}
	}
	body := make([]u8, len(req.body))
	copy(body, req.body)
	return {strings.clone(req.method), strings.clone(req.url), headers, body}
}

http_request_free :: proc(req: core.Http_Request) {
	for h in req.headers {
		delete(h.name)
		delete(h.value)
	}
	delete(req.headers)
	delete(req.body)
	delete(req.method)
	delete(req.url)
}
