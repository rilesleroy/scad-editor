#!/usr/bin/env python3
"""End-to-end test of the MCP server: real process, real compiler, real files.

usage: python3 tests/mcp_test.py [path to grove binary]
"""
import base64, json, os, re, subprocess, sys, tempfile, threading, time

GROVE = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "../bin/grove"))
TMP = tempfile.mkdtemp(prefix="grove-test-")
ENV = {**os.environ, "GROVE_CACHE": os.path.join(TMP, "cache")}


class Client:
    def __init__(self, path, name="tester"):
        self.p = subprocess.Popen([GROVE, "mcp", path], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=ENV)
        self.n = 0
        self.image = None
        self.info = self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": name, "version": "1"}})["result"]
        self.send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def send(self, m):
        self.p.stdin.write(json.dumps(m) + "\n")
        self.p.stdin.flush()

    def rpc(self, method, params):
        self.n += 1
        self.send({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params})
        line = self.p.stdout.readline()
        assert line, f"server exited with {self.p.wait()}"
        r = json.loads(line)
        assert r["id"] == self.n
        return r

    def raw(self, tool, **args):
        r = self.rpc("tools/call", {"name": tool, "arguments": args})["result"]
        self.image = next((base64.b64decode(c["data"]) for c in r["content"] if c["type"] == "image"), None)
        return r["content"][0]["text"], r.get("isError", False)

    def ok(self, tool, **args):
        text, bad = self.raw(tool, **args)
        assert not bad, f"{tool} failed: {text}"
        return text

    def bad(self, tool, **args):
        text, bad = self.raw(tool, **args)
        assert bad, f"{tool} should have failed: {text}"
        return text

    def close(self):
        self.p.stdin.close()
        assert self.p.wait(10) == 0


def project(name, source=None):
    path = os.path.join(TMP, name + ".grove")
    subprocess.check_call([GROVE, "new", path], env=ENV)
    c = Client(path)
    if source:
        out = c.ok("define", source=source)
        assert "compiles cleanly" in out, out
    return path, c


COUNTER = """
import "gfx"
Point :: struct { x: f32, y: f32 = 5 }
@state
State :: struct { frames: int, points: [3]Point, label: string, speed: f32 = 2 }
@init
start :: proc(s: ^State) { s.label = "hello" }
@frame
step :: proc(s: ^State) {
    s.frames += 1
    for &s.points { it.x += s.speed }
    gfx.clear(gfx.rgb(10, 20, 30))
    gfx.text({10, 10}, 20, gfx.WHITE, "%s %d", s.label, s.frames)
}
"""


def node_id(c, query, kind):
    for line in c.ok("search", query=query).splitlines():
        m = re.match(r"#(\d+) (\w+)", line)
        if m and m[2] == kind:
            return int(m[1])
    raise AssertionError(f"no {kind} named {query}")


def test_protocol():
    _, c = project("protocol")
    assert c.info["serverInfo"]["name"] == "grove" and c.info["protocolVersion"] == "2025-06-18"
    tools = c.rpc("tools/list", {})["result"]["tools"]
    assert {"overview", "define", "edit", "run", "observe", "act"} <= {t["name"] for t in tools}
    for t in tools:
        assert t["inputSchema"]["type"] == "object" and t["description"]
    assert c.rpc("nope", {})["error"]["code"] == -32601
    assert c.rpc("tools/call", {"name": "nope", "arguments": {}})["error"]["code"] == -32602
    for junk in ["{", "[]", "3", '{"id":1}', '{"jsonrpc":"2.0","id":"x","method":"tools/call","params":7}']:
        c.p.stdin.write(junk + "\n")
        c.p.stdin.flush()
        if junk != '{"id":1}':
            assert "error" in json.loads(c.p.stdout.readline())
    assert c.rpc("ping", {})["result"] == {}
    c.close()


def test_errors_point_at_nodes():
    _, c = project("errors")
    out = c.ok("define", source='f :: proc() -> int {\n    x := 1\n    return "no"\n}')
    m = re.search(r"Error #(\d+) in f: Cannot convert.*`(.*)`", out)
    assert m and m[2] == '"no"', out
    fixed = c.ok("edit", ops=[{"op": "replace", "id": int(m[1]), "source": "x + 1"}])
    assert "compiles cleanly" in fixed, fixed
    assert c.ok("eval", expr="f() * 21").strip() == "42"
    out = c.ok("define", source="g :: proc() -> int { return ??? }")
    assert "Hole" in out and "missing value" in out
    out = c.ok("define", source="h :: proc() { nothing_here() }")
    assert "nothing is named 'nothing_here'" in out
    c.close()


def test_compile_time():
    _, c = project("comptime", """
square :: proc(n: int) -> int { return n * n }
SIZE :: #run square(4)
make :: proc() -> [SIZE]f32 { out: [SIZE]f32; for &out { it = f32(it_index) / 2 }; return out }
""".replace("make ::", "make_table ::"))
    c.ok("define", source="TABLE :: #run make_table()\nHALF :: #run f32(3)")
    assert c.ok("eval", expr="TABLE[3]").strip() == "f32(1.5)"
    assert c.ok("eval", expr="HALF / 2").strip() == "f32(1.5)"  # not integer division
    assert "depends on its own result" in c.ok("define", source="A :: #run B + 1\nB :: #run A + 1")
    c.close()


def test_hot_reload_keeps_state():
    _, c = project("reload", COUNTER)
    assert "frames = 10" in c.ok("run", frames=10)
    assert c.image.startswith(b"\x89PNG")
    # rename a field, reorder, add one with a default, change nested struct
    c.ok("edit", ops=[{"op": "rename", "id": node_id(c, "frames", "Field"), "name": "ticks"}])
    out = c.ok("define", source="Point :: struct { z: f32 = 9, y: f32 = 5, x: f32 }\n"
                                "@state\nState :: struct { extra: int = 3, speed: f32 = 2, ticks: int, points: [4]Point, label: string }")
    assert "compiles cleanly" in out, out
    out = c.ok("run", frames=1)
    assert "hot reloaded" in out, out
    state = re.sub(r"\s+", "", out.split("\nstate\n")[1]).replace(",}", "}")
    assert "extra=3" in state and "ticks=11" in state and 'label="hello"' in state, state
    assert "Point{z=9,y=5,x=22}" in state, state       # old element: x kept, z defaulted
    assert "Point{z=9,y=5,x=2}" in state, state        # the new fourth element
    assert "ticks = 1," in c.ok("run", frames=1, reset=True)
    c.close()


def test_crash_is_contained():
    _, c = project("crash", COUNTER)
    c.ok("run", frames=5)
    body = "bad :: proc(i: int) -> int { a := [3]int{1, 2, 3}; return a[i] }"
    c.ok("define", source=body)
    fn = node_id(c, "step", "Const")
    c.ok("define", source="@frame\nstep :: proc(s: ^State) { s.frames += bad(s.frames) }")
    out = c.bad("run", frames=5)
    assert "crashed" in out and "in bad" in out and "out of range" in out, out
    c.ok("undo")
    assert "drew" in c.ok("run", frames=5)
    c.ok("define", source="@frame\nstep :: proc(s: ^State) { for { } }")
    assert "stopped responding" in c.bad("run", frames=1)
    assert fn == node_id(c, "step", "Const")
    c.close()


def test_transactions_and_history():
    path, c = project("history", COUNTER)
    before = c.ok("read")
    size = os.path.getsize(path)
    c.bad("edit", ops=[{"op": "rename", "id": "step", "name": "other"}, {"op": "delete", "id": 99999}])
    assert c.ok("read") == before and os.path.getsize(path) == size
    c.bad("define", source="x :: (", base_revision=0)
    c.ok("edit", ops=[{"op": "rename", "id": "step", "name": "advance"}], label="better name")
    assert "by tester, 1 node(s): better name" in c.ok("history", limit=1)
    assert "moved on" in c.bad("define", source="Z :: 1", base_revision=1)
    c.ok("undo")
    assert c.ok("read") == before
    c.ok("redo")
    assert "advance ::" in c.ok("read")
    c.close()


def test_two_agents_at_once():
    path, a = project("race")
    b = Client(path, "other")
    failures = []

    def work(c, tag):
        for i in range(25):
            text, bad = c.raw("define", source=f"{tag}_{i} :: {i}", compile=False)
            if bad:
                failures.append(text)

    threads = [threading.Thread(target=work, args=x) for x in [(a, "A"), (b, "B")]]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert not failures, failures
    text = a.ok("overview")
    assert sum(1 for i in range(25) for t in "AB" if f" {t}_{i} :: {i}\n" in text) == 50
    a.close(), b.close()


def test_decision_model_loop():
    """A policy that only ever picks numbers from a list writes a working function."""
    _, c = project("policy", "limit :: proc(value: int, top: int) -> int { return ??? }".replace("???", "0"))
    c.ok("define", source="limit :: proc(value: int, top: int) -> int { return ??? }", compile=False)
    obs = json.loads(c.ok("observe"))
    assert obs["kind"] == "Hole" and obs["expects"] == "int" and obs["holes"] == 1
    for want in ["wrap: … if ??? else ???", "fill: value"][::-1]:
        obs = json.loads(c.ok("act", id=obs["id"], action=obs["actions"].index(want), revision=obs["revision"]))
    plan = {"bool": "fill: ??? < ???"}
    for _ in range(10):
        if not obs["open"]:
            break
        obs = json.loads(c.ok("observe", id=obs["open"][0]))
        acts = obs["actions"]
        filled = [a for a in ("fill: value", "fill: top")]
        s = obs["statement"]
        want = plan.get(obs["expects"]) or (filled[1] if s.count("value") >= 2 or "else ???" in s and "value < ???" in s else filled[0])
        obs = json.loads(c.ok("act", id=obs["id"], action=acts.index(want), revision=obs["revision"], compile=True))
    assert obs["compiles"] and obs["holes"] == 0, obs
    assert "return value if value < top else top" in c.ok("read", id="limit"), c.ok("read", id="limit")
    assert c.ok("eval", expr="limit(3, 10)").strip() == "3" and c.ok("eval", expr="limit(30, 10)").strip() == "10"
    stale = c.bad("act", id=obs["id"], action=0, revision=1)
    assert "moved on" in stale
    c.close()


def test_failing_tests_are_reported():
    _, c = project("tests")
    c.ok("define", source="@test\ngood :: proc() { assert(1 + 1 == 2) }\n@test\nwrong :: proc() { assert(1 + 1 == 3, \"sums\") }")
    out = c.bad("test")
    assert "pass" in out and "FAIL" in out and "sums" in out and "1 of 2 passed" in out, out
    c.close()


def test_layout_is_data():
    """An agent can rearrange a subtree; the program it means stays the same."""
    path, c = project("layout")
    c.ok("define", source="add :: proc(a: int, b: int) -> int { return a + b }")
    params = int(re.search(r"#(\d+) params: Params", c.ok("read", id="add", format="tree"))[1])
    before = c.ok("read", id="add")
    out = c.ok("edit", ops=[{"op": "toggle", "id": params, "source": "stack"}])
    assert re.search(r"proc\(\n[^\n]*a: int,\n[^\n]*b: int,\n", out), out
    c.ok("undo")
    assert c.ok("read", id="add") == before
    c.close()


if __name__ == "__main__":
    tests = [(n, f) for n, f in list(globals().items()) if n.startswith("test_")]
    results = {}

    def run(name, fn):
        t = time.time()
        try:
            fn()
            results[name] = f"ok    {name}  {time.time() - t:.1f}s"
        except BaseException as e:
            import traceback
            results[name] = f"FAIL  {name}\n{traceback.format_exc()}"

    threads = [threading.Thread(target=run, args=t) for t in tests]
    [t.start() for t in threads]
    [t.join() for t in threads]
    for n, _ in tests:
        print(results[n])
    sys.exit(any(r.startswith("FAIL") for r in results.values()))
