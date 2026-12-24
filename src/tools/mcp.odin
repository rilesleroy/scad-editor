package tools

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "z:core"
import "z:ecad"
import "z:lang"

SERVER_NAME :: "zcad"
SERVER_VERSION :: "1.0.0"
MODERN_VERSION :: "2026-07-28"
LEGACY_VERSIONS := []string{"2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"}

META_VERSION :: "io.modelcontextprotocol/protocolVersion"
META_CAPABILITIES :: "io.modelcontextprotocol/clientCapabilities"
META_SERVER :: "io.modelcontextprotocol/serverInfo"

PARSE_ERROR :: -32700
INVALID_REQUEST :: -32600
METHOD_NOT_FOUND :: -32601
INVALID_PARAMS :: -32602
INTERNAL_ERROR :: -32603
UNSUPPORTED_VERSION :: -32022

INSTRUCTIONS :: "ZCAD edits a robot CAD model: solid parts, joints, circuit boards and checks. Lengths are millimetres and angles are degrees; z is up. Start with describe_model or get_source. Name items by name, by kind such as \"the box\", or by # id. Every change is checked and is undone automatically if it breaks the model. Use insert_source for anything the other tools cannot express."

schema_type :: proc(j: ^Json, p: ^core.Tool_Param) {
	limits :: proc(j: ^Json, p: ^core.Tool_Param) {
		if has_range(p) {
			json_num(j, "minimum", p.min)
			json_num(j, "maximum", p.max)
		}
	}
	number_or_text :: proc(j: ^Json) {
		json_raw(j, "type", "[\"number\",\"string\"]")
	}
	switch p.type {
	case .Number, .Length, .Angle:
		number_or_text(j)
		limits(j, p)
	case .Count:
		json_raw(j, "type", "[\"integer\",\"string\"]")
		limits(j, p)
	case .Bool:
		json_str(j, "type", "boolean")
	case .Text, .Name:
		json_str(j, "type", "string")
	case .Enum:
		json_str(j, "type", "string")
		json_open(j, '[', "enum")
		for w in strings.fields(p.options, context.temp_allocator) {
			json_str(j, "", w)
		}
		json_close(j, ']')
	case .Vec2, .Vec3:
		json_raw(j, "type", "[\"array\",\"string\"]" if p.name == "axis" else "\"array\"")
		json_open(j, '{', "items")
		number_or_text(j)
		limits(j, p)
		json_close(j, '}')
		json_num(j, "minItems", 2 if p.type == .Vec2 || p.name != "axis" && p.name != "rot" else 3)
		json_num(j, "maxItems", 2 if p.type == .Vec2 else 3)
	case .Color:
		json_raw(j, "type", "[\"string\",\"array\"]")
		json_raw(j, "items", "{\"type\":\"number\"}")
	case .Points2:
		json_str(j, "type", "array")
		json_raw(j, "items", "{\"type\":\"array\",\"items\":{\"type\":\"number\"},\"minItems\":2,\"maxItems\":2}")
		json_num(j, "minItems", 2)
	case .Pin_List:
		json_str(j, "type", "array")
		json_raw(j, "items", "{\"type\":\"string\"}")
		json_num(j, "minItems", 1)
	case .Any:
		json_raw(j, "type", "[\"number\",\"string\",\"boolean\",\"array\"]")
		json_raw(j, "items", "{\"type\":[\"number\",\"string\"]}")
	}
}

schema_doc :: proc(p: ^core.Tool_Param) -> string {
	doc := p.doc
	#partial switch p.type {
	case .Length:
		if !strings.contains(doc, "mm") {
			doc = fmt.tprintf("%s, in mm", doc)
		}
	case .Vec2, .Vec3:
		if p.name == "size" {
			doc = fmt.tprintf("%s, in mm", doc)
		}
	case .Name:
		if p.options != "" {
			doc = fmt.tprintf("%s. Known: %s", doc, strings.join(strings.fields(p.options, context.temp_allocator), ", ", context.temp_allocator))
		}
	case .Text:
		if p.options != "" {
			doc = fmt.tprintf("%s. Known: %s", doc, strings.join(strings.fields(p.options, context.temp_allocator), ", ", context.temp_allocator))
		}
	}
	return doc
}

tools_json :: proc(j: ^Json) {
	json_open(j, '[', "tools")
	for &t in registry() {
		json_open(j, '{')
		json_str(j, "name", t.name)
		json_str(j, "description", t.doc)
		json_open(j, '{', "inputSchema")
		json_str(j, "type", "object")
		json_open(j, '{', "properties")
		for &p in t.params {
			json_open(j, '{', p.name)
			schema_type(j, &p)
			json_str(j, "description", schema_doc(&p))
			json_close(j, '}')
		}
		json_close(j, '}')
		needed := false
		for p in t.params {
			needed |= p.req
		}
		if needed {
			json_open(j, '[', "required")
			for p in t.params {
				if p.req {
					json_str(j, "", p.name)
				}
			}
			json_close(j, ']')
		}
		json_bool(j, "additionalProperties", false)
		json_close(j, '}')
		json_open(j, '{', "annotations")
		json_bool(j, "readOnlyHint", !t.mutates && t.name != "export" && t.name != "select")
		json_bool(j, "destructiveHint", t.name == "delete" || t.name == "clear_model" || t.name == "replace_source")
		json_bool(j, "openWorldHint", false)
		json_close(j, '}')
		json_close(j, '}')
	}
	json_close(j, ']')
}

schema_json :: proc(allocator := context.allocator) -> string {
	j := json_make()
	json_open(&j, '{')
	tools_json(&j)
	json_close(&j, '}')
	return strings.clone(json_text(&j), allocator)
}

Mcp_Request :: struct {
	id:     string,
	modern: bool,
}

mcp_open :: proc(r: ^Mcp_Request) -> (j: Json) {
	j = json_make()
	json_open(&j, '{')
	json_str(&j, "jsonrpc", "2.0")
	json_raw(&j, "id", r.id)
	json_open(&j, '{', "result")
	if r.modern {
		json_str(&j, "resultType", "complete")
		json_open(&j, '{', "_meta")
		json_open(&j, '{', META_SERVER)
		json_str(&j, "name", SERVER_NAME)
		json_str(&j, "version", SERVER_VERSION)
		json_close(&j, '}')
		json_close(&j, '}')
	}
	return
}

mcp_close :: proc(j: ^Json) -> string {
	json_close(j, '}')
	json_close(j, '}')
	return json_text(j)
}

mcp_error :: proc(id: string, code: int, message: string, data := "") -> string {
	j := json_make()
	json_open(&j, '{')
	json_str(&j, "jsonrpc", "2.0")
	json_raw(&j, "id", id)
	json_open(&j, '{', "error")
	json_num(&j, "code", f64(code))
	json_str(&j, "message", message)
	if data != "" {
		json_raw(&j, "data", data)
	}
	json_close(&j, '}')
	json_close(&j, '}')
	return json_text(&j)
}

cacheable :: proc(j: ^Json, r: ^Mcp_Request, ttl: f64) {
	if r.modern {
		json_num(j, "ttlMs", ttl)
		json_str(j, "cacheScope", "private")
	}
}

capabilities_json :: proc(j: ^Json) {
	json_raw(j, "capabilities", "{\"tools\":{},\"resources\":{}}")
}

mcp_id :: proc(value: json.Value) -> (string, bool) {
	#partial switch v in value {
	case json.String:
		b := strings.builder_make(context.temp_allocator)
		write_json_string(&b, string(v))
		return strings.to_string(b), true
	case json.Float:
		if finite(f64(v)) {
			return number_text(f64(v)), true
		}
	case json.Integer:
		return fmt.tprintf("%d", i64(v)), true
	}
	return "null", false
}

mcp_handle :: proc(s: ^core.Session, line: string, allocator := context.allocator) -> (reply: string, has_reply: bool) {
	text := mcp_answer(s, line)
	if text == "" {
		return "", false
	}
	return strings.clone(text, allocator), true
}

mcp_refuse :: proc(line, reason: string, touching_model := true, allocator := context.allocator) -> (reply: string, has_reply: bool) {
	value, err := json.parse_string(strings.trim_space(line), .JSON, true, context.temp_allocator)
	if err != nil {
		return "", false
	}
	message, is_object := value.(json.Object)
	id, id_ok := mcp_id(message["id"])
	if !is_object || !id_ok {
		return "", false
	}
	method, _ := message["method"].(json.String)
	if touching_model && method != "tools/call" && method != "resources/read" {
		return "", false
	}
	return strings.clone(mcp_error(id, INTERNAL_ERROR, reason), allocator), true
}

mcp_answer :: proc(s: ^core.Session, line: string) -> string {
	text := strings.trim_space(line)
	if text == "" {
		return ""
	}
	if len(text) > MAX_JSON {
		return mcp_error("null", INVALID_REQUEST, "The message is too large")
	}
	value, err := json.parse_string(text, .JSON, true, context.temp_allocator)
	if err != nil {
		return mcp_error("null", PARSE_ERROR, "Parse error")
	}
	if _, batch := value.(json.Array); batch {
		return mcp_error("null", INVALID_REQUEST, "Batches are not supported. Send one message per line")
	}
	message, is_object := value.(json.Object)
	if !is_object {
		return mcp_error("null", INVALID_REQUEST, "Invalid request")
	}
	raw_id, id_given := message["id"]
	id, id_ok := mcp_id(raw_id)
	if version, ok := message["jsonrpc"].(json.String); !ok || version != "2.0" {
		return mcp_error(id, INVALID_REQUEST, "jsonrpc must be \"2.0\"")
	}
	method, has_method := message["method"].(json.String)
	if !has_method {
		_, result := message["result"]
		_, failure := message["error"]
		if result || failure {
			return ""
		}
		return mcp_error(id, INVALID_REQUEST, "method is missing")
	}
	if !id_given {
		return ""
	}
	if !id_ok {
		return mcp_error("null", INVALID_REQUEST, "id must be a string or a number")
	}
	r := Mcp_Request {
		id = id,
	}
	raw_params, params_given := message["params"]
	params, params_ok := raw_params.(json.Object)
	if params_given && !params_ok {
		return mcp_error(id, INVALID_PARAMS, "params must be an object")
	}
	if meta, ok := params["_meta"].(json.Object); ok {
		if claim, claimed := meta[META_VERSION]; claimed {
			requested, is_text := claim.(json.String)
			if !is_text {
				return mcp_error(id, INVALID_PARAMS, META_VERSION + " must be a string")
			}
			if requested == MODERN_VERSION {
				if _, has_caps := meta[META_CAPABILITIES].(json.Object); !has_caps {
					return mcp_error(id, INVALID_PARAMS, META_CAPABILITIES + " is missing from _meta")
				}
				r.modern = true
			} else {
				d := json_make()
				json_open(&d, '{')
				versions_json(&d, "supported")
				json_str(&d, "requested", string(requested))
				json_close(&d, '}')
				return mcp_error(id, UNSUPPORTED_VERSION, "Unsupported protocol version", json_text(&d))
			}
		}
	}
	switch string(method) {
	case "initialize":
		return mcp_initialize(&r, params)
	case "server/discover":
		j := mcp_open(&r)
		versions_json(&j, "supportedVersions")
		capabilities_json(&j)
		json_str(&j, "instructions", INSTRUCTIONS)
		cacheable(&j, &r, 3600000)
		return mcp_close(&j)
	case "ping":
		j := mcp_open(&r)
		return mcp_close(&j)
	case "tools/list":
		if problem := bad_cursor(params); problem {
			return mcp_error(id, INVALID_PARAMS, "Unknown cursor")
		}
		j := mcp_open(&r)
		tools_json(&j)
		cacheable(&j, &r, 3600000)
		return mcp_close(&j)
	case "tools/call":
		return mcp_call(s, &r, params)
	case "resources/list":
		if problem := bad_cursor(params); problem {
			return mcp_error(id, INVALID_PARAMS, "Unknown cursor")
		}
		j := mcp_open(&r)
		json_open(&j, '[', "resources")
		for x in RESOURCES {
			json_open(&j, '{')
			json_str(&j, "uri", x.uri)
			json_str(&j, "name", x.name)
			json_str(&j, "description", x.doc)
			json_str(&j, "mimeType", x.mime)
			json_close(&j, '}')
		}
		json_close(&j, ']')
		cacheable(&j, &r, 3600000)
		return mcp_close(&j)
	case "resources/templates/list":
		j := mcp_open(&r)
		json_raw(&j, "resourceTemplates", "[]")
		cacheable(&j, &r, 3600000)
		return mcp_close(&j)
	case "resources/read":
		return mcp_read(s, &r, params)
	}
	return mcp_error(id, METHOD_NOT_FOUND, fmt.tprintf("Method not found: %s", string(method)))
}

versions_json :: proc(j: ^Json, key: string) {
	json_open(j, '[', key)
	json_str(j, "", MODERN_VERSION)
	json_close(j, ']')
}

bad_cursor :: proc(params: json.Object) -> bool {
	cursor, given := params["cursor"]
	if !given {
		return false
	}
	_, empty := cursor.(json.Null)
	return !empty
}

mcp_initialize :: proc(r: ^Mcp_Request, params: json.Object) -> string {
	requested, ok := params["protocolVersion"].(json.String)
	if !ok {
		return mcp_error(r.id, INVALID_PARAMS, "protocolVersion is missing")
	}
	version := LEGACY_VERSIONS[0]
	for v in LEGACY_VERSIONS {
		if v == string(requested) {
			version = v
		}
	}
	j := mcp_open(r)
	json_str(&j, "protocolVersion", version)
	capabilities_json(&j)
	json_open(&j, '{', "serverInfo")
	json_str(&j, "name", SERVER_NAME)
	json_str(&j, "title", "ZCAD")
	json_str(&j, "version", SERVER_VERSION)
	json_close(&j, '}')
	json_str(&j, "instructions", INSTRUCTIONS)
	return mcp_close(&j)
}

mcp_call :: proc(s: ^core.Session, r: ^Mcp_Request, params: json.Object) -> string {
	name, ok := params["name"].(json.String)
	if !ok {
		return mcp_error(r.id, INVALID_PARAMS, "name is missing")
	}
	if _, known := find(string(name)); !known {
		return mcp_error(r.id, INVALID_PARAMS, fmt.tprintf("Unknown tool: %s", string(name)))
	}
	raw, given := params["arguments"]
	args: []core.Arg
	problem := ""
	if given {
		args, problem = json_args_of(raw)
	}
	result: core.Tool_Result
	if problem != "" {
		result = own_result(fail(problem))
	} else {
		result = call(s, string(name), args)
	}
	defer result_free(result)
	j := mcp_open(r)
	json_open(&j, '[', "content")
	json_open(&j, '{')
	json_str(&j, "type", "text")
	json_str(&j, "text", result.message)
	json_close(&j, '}')
	if result.json != "" {
		json_open(&j, '{')
		json_str(&j, "type", "text")
		json_str(&j, "text", result.json)
		json_close(&j, '}')
	}
	json_close(&j, ']')
	if len(result.json) > 0 && result.json[0] == '{' {
		json_raw(&j, "structuredContent", result.json)
	}
	json_bool(&j, "isError", !result.ok)
	return mcp_close(&j)
}

Resource :: struct {
	uri:  string,
	name: string,
	doc:  string,
	mime: string,
}

RESOURCES := []Resource {
	{"zcad://model/source", "source", "The model as ZCAD source", "text/plain"},
	{"zcad://model/tree", "tree", "The model as a tree of items with ids and fields", "application/json"},
	{"zcad://model/bom", "bom", "The parts list as CSV", "text/csv"},
}

mcp_read :: proc(s: ^core.Session, r: ^Mcp_Request, params: json.Object) -> string {
	uri, ok := params["uri"].(json.String)
	if !ok {
		return mcp_error(r.id, INVALID_PARAMS, "uri is missing")
	}
	ensure_state(s)
	ensure_scene(s)
	text: string
	mime: string
	switch string(uri) {
	case RESOURCES[0].uri:
		text, mime = lang.print(&s.doc, context.temp_allocator), RESOURCES[0].mime
	case RESOURCES[1].uri:
		j := json_make()
		left := 100000
		tree_json(&j, &s.doc, core.ROOT, 64, &left)
		text, mime = json_text(&j), RESOURCES[1].mime
	case RESOURCES[2].uri:
		text, mime = ecad.bom_csv(s.scene, context.temp_allocator), RESOURCES[2].mime
	case:
		d := json_make()
		json_open(&d, '{')
		json_str(&d, "uri", string(uri))
		json_close(&d, '}')
		return mcp_error(r.id, INVALID_PARAMS, "Resource not found", json_text(&d))
	}
	j := mcp_open(r)
	json_open(&j, '[', "contents")
	json_open(&j, '{')
	json_str(&j, "uri", string(uri))
	json_str(&j, "mimeType", mime)
	json_str(&j, "text", text)
	json_close(&j, '}')
	json_close(&j, ']')
	cacheable(&j, r, 0)
	return mcp_close(&j)
}
