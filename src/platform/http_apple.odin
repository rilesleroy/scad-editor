#+build darwin
package platform

import "base:runtime"
import NS "core:sys/darwin/Foundation"
import "z:core"

http_send :: proc(job: ^Http_Job, req: core.Http_Request) {
	NS.scoped_autoreleasepool()
	url := NS.URL.URLWithString(ns_string(req.url))
	if url == nil {
		http_finish(job, 0, nil, "The address is not valid")
		return
	}
	message := (^NS.MutableURLRequest)(NS.MutableURLRequest.alloc()->initWithURL(url))
	defer message->release()
	message->setTimeoutInterval(300)
	message->setHTTPMethod(ns_string(req.method if req.method != "" else "GET"))
	for h in req.headers {
		message->setValue(ns_string(h.value), ns_string(h.name))
	}
	if len(req.body) > 0 {
		message->setHTTPBody(NS.Data.dataWithBytes(raw_data(req.body), NS.UInteger(len(req.body))))
	}
	block := new(Block)
	block^ = block_make(rawptr(http_done), job)
	handler := (^Objc_Block(proc "c" (data: ^NS.Data, response: ^NS.URLResponse, error: ^NS.Error)))(block)
	task := NS.URLSession.sharedSession()->dataTaskWithRequest_completionHandler(message, handler)
	task->resume()
}

http_done :: proc "c" (block: ^Block, data: ^NS.Data, response: ^NS.URLResponse, error: ^NS.Error) {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	NS.scoped_autoreleasepool()
	job := (^Http_Job)(block.user)
	if error != nil {
		http_finish(job, 0, nil, odin_string(error->localizedDescription()))
		return
	}
	status := int((^NS.HTTPURLResponse)(response)->statusCode())
	length := int(data->length()) if data != nil else 0
	if length > HTTP_BODY_LIMIT {
		http_finish(job, status, nil, "The response is too large")
		return
	}
	body := make([]u8, length)
	if length > 0 {
		copy(body, ([^]u8)(data->bytes())[:length])
	}
	http_finish(job, status, body, "")
}
