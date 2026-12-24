import io
import re
import subprocess
import sys
import tokenize
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BANNED_SUFFIXES = {".ts", ".tsx", ".mts", ".cts", ".scad", ".csg"}
BANNED_NAMES = re.compile(r"\.kicad_|\.pretty(/|$)|(^|/)fp-lib-table$|(^|/)sym-lib-table$")
MODEL_NAME = re.compile("claude" + r"-[a-z0-9]", re.IGNORECASE)
REGEX_BEFORE = set("(,=:[!&|?{};+-*%~^<>")
REGEX_WORDS = {"return", "typeof", "case", "in", "of", "delete", "void", "throw", "new", "else", "do"}


def quoted(text, i, quote, escapes=True):
    i += 1
    while i < len(text):
        if escapes and text[i] == "\\":
            i += 2
            continue
        if text[i] == quote:
            return i + 1
        i += 1
    return i


def line_of(text, i):
    return text.count("\n", 0, i) + 1


def slash_comments(text, raw="", single=True):
    found = []
    i = 0
    while i < len(text):
        pair = text[i:i + 2]
        if pair in ("//", "/*"):
            found.append(line_of(text, i))
            if pair == "//":
                end = text.find("\n", i)
            else:
                end = text.find("*/", i + 2)
            i = len(text) if end < 0 else end + (0 if pair == "//" else 2)
        elif text[i] == '"' or (single and text[i] == "'"):
            i = quoted(text, i, text[i])
        elif raw and text[i] == raw:
            i = quoted(text, i, raw, False)
        else:
            i += 1
    return found


def regex_end(text, i):
    inside = False
    i += 1
    while i < len(text) and text[i] != "\n":
        if text[i] == "\\":
            i += 1
        elif text[i] == "[":
            inside = True
        elif text[i] == "]":
            inside = False
        elif text[i] == "/" and not inside:
            return i + 1
        i += 1
    return i


def regex_allowed(text, i):
    before = text[:i].rstrip()
    if not before or before[-1] in REGEX_BEFORE:
        return True
    word = re.search(r"[A-Za-z_$][\w$]*$", before)
    return bool(word) and word.group() in REGEX_WORDS


def js_comments(text):
    found = []

    def code(i, closing):
        depth = 0
        while i < len(text):
            pair = text[i:i + 2]
            c = text[i]
            if pair == "//" or pair == "/*":
                found.append(line_of(text, i))
                end = text.find("\n" if pair == "//" else "*/", i + 2)
                i = len(text) if end < 0 else end + (0 if pair == "//" else 2)
            elif c in "\"'":
                i = quoted(text, i, c)
            elif c == "`":
                i = template(i + 1)
            elif c == "/" and regex_allowed(text, i):
                i = regex_end(text, i)
            elif c == "{":
                depth += 1
                i += 1
            elif c == "}":
                if closing and depth == 0:
                    return i + 1
                depth -= 1
                i += 1
            else:
                i += 1
        return i

    def template(i):
        while i < len(text):
            if text[i] == "\\":
                i += 2
            elif text[i] == "`":
                return i + 1
            elif text[i:i + 2] == "${":
                i = code(i + 2, True)
            else:
                i += 1
        return i

    code(0, False)
    return found


def html_comments(text):
    found = []
    i = 0
    while i < len(text):
        if text.startswith("<!--", i):
            found.append(line_of(text, i))
            end = text.find("-->", i)
            i = len(text) if end < 0 else end + 3
            continue
        block = re.compile(r"<(script|style)\b[^>]*>", re.IGNORECASE).match(text, i)
        if not block:
            i += 1
            continue
        end = text.lower().find("</" + block.group(1).lower(), block.end())
        end = len(text) if end < 0 else end
        body = text[block.end():end]
        inner = js_comments(body) if block.group(1).lower() == "script" else css_comments(body)
        found += [line + line_of(text, block.end()) - 1 for line in inner]
        i = end
    return found


def css_comments(text):
    return [line_of(text, m.start()) for m in re.finditer(r"/\*", re.sub(r'"[^"\n]*"', lambda m: "_" * len(m.group()), text))]


def shell_comments(text, shebang=True):
    found = []
    i = 0
    heredocs = []
    if shebang and text.startswith("#!"):
        i = text.find("\n") if "\n" in text else len(text)

    def double(i):
        i += 1
        while i < len(text):
            if text[i] == "\\":
                i += 2
            elif text[i] == '"':
                return i + 1
            elif text[i:i + 2] == "$(":
                i = code(i + 2, ")")
            elif text[i:i + 2] == "${":
                i = brace(i + 2)
            else:
                i += 1
        return i

    def brace(i):
        while i < len(text):
            if text[i] == "\\":
                i += 2
            elif text[i] == "}":
                return i + 1
            elif text[i] == '"':
                i = double(i)
            elif text[i] == "'":
                i = quoted(text, i, "'", False)
            elif text[i:i + 2] == "${":
                i = brace(i + 2)
            elif text[i:i + 2] == "$(":
                i = code(i + 2, ")")
            else:
                i += 1
        return i

    def skip_heredocs(i):
        while heredocs:
            marker, strip = heredocs.pop(0)
            while i < len(text):
                end = text.find("\n", i)
                end = len(text) if end < 0 else end
                line = text[i:end]
                i = end + 1
                if (line.lstrip("\t") if strip else line) == marker:
                    break
        return i

    def code(i, closing):
        depth = 0
        while i < len(text):
            c = text[i]
            before = text[i - 1] if i else "\n"
            if c == "\\":
                i += 2
            elif c == "'":
                i = quoted(text, i, "'", before == "$")
            elif c == '"':
                i = double(i)
            elif text[i:i + 2] == "${":
                i = brace(i + 2)
            elif c == "#" and before in " \t\n;&|()":
                found.append(line_of(text, i))
                end = text.find("\n", i)
                i = len(text) if end < 0 else end
            elif c == "(":
                depth += 1
                i += 1
            elif c == ")":
                if closing and depth == 0:
                    return i + 1
                depth = max(depth - 1, 0)
                i += 1
            elif text[i:i + 3] == "<<<":
                i += 3
            elif text[i:i + 2] == "<<":
                here = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_]\w*)\2").match(text, i)
                if here:
                    heredocs.append((here.group(3), here.group(1) == "-"))
                    i = here.end()
                else:
                    i += 2
            elif c == "\n":
                i = skip_heredocs(i + 1)
            else:
                i += 1
        return i

    code(i, None)
    return found


def yaml_comments(text):
    found = []
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        j = 0
        block = None
        while j < len(line):
            c = line[j]
            before = line[j - 1] if j else " "
            if c in "\"'" and before in " \t[{,:":
                j = quoted(line, j, c, c == '"')
            elif c == "#" and before in " \t":
                found.append(i + 1)
                break
            else:
                j += 1
        else:
            block = re.search(r"(?:^|[:\-]\s+|\s)[|>][+-]?\d?[+-]?\s*$", line)
        i += 1
        if not block:
            continue
        indent = len(line) - len(line.lstrip(" "))
        first = i
        while i < len(lines) and (not lines[i].strip() or len(lines[i]) - len(lines[i].lstrip(" ")) > indent):
            i += 1
        body = lines[first:i]
        margin = min((len(l) - len(l.lstrip(" ")) for l in body if l.strip()), default=0)
        found += [n + first for n in shell_comments("\n".join(l[margin:] for l in body))]
    return found


def python_comments(text):
    tokens = tokenize.generate_tokens(io.StringIO(text).readline)
    return [t.start[0] for t in tokens if t.type == tokenize.COMMENT and not (t.start[0] == 1 and t.string.startswith("#!"))]


def markup_comments(text):
    return [line_of(text, m.start()) for m in re.finditer("<!--", text)]


LEXERS = {
    ".odin": lambda text: slash_comments(text, raw="`"),
    ".wgsl": lambda text: slash_comments(text, single=False),
    ".js": js_comments,
    ".mjs": js_comments,
    ".css": css_comments,
    ".html": html_comments,
    ".sh": shell_comments,
    ".yml": yaml_comments,
    ".yaml": yaml_comments,
    ".py": python_comments,
    ".plist": markup_comments,
}


def problems(name, data):
    path = Path(name)
    if path.suffix.lower() in BANNED_SUFFIXES:
        yield 0, "this kind of file is not allowed"
        return
    if BANNED_NAMES.search(name):
        yield 0, "KiCad files are not allowed"
        return
    if b"\0" in data:
        return
    text = data.decode("utf-8", "replace").replace("\r\n", "\n")
    for match in MODEL_NAME.finditer(text):
        yield line_of(text, match.start()), "a model identifier is not allowed"
    lexer = LEXERS.get(path.suffix.lower())
    if lexer:
        for line in lexer(text):
            yield line, "a comment is not allowed"


def self_test():
    model = "claude" + "-x"
    cases = [
        ("a.odin", 'x := "https://a.b" // no\n', [1]),
        ("a.odin", 'x := "https://a.b"\ny := `/* " //`\nz := \'"\'\nw := a / b\n', []),
        ("a.odin", 'x := "\\\\" // no', [1]),
        ("a.odin", "a /* b\n /* c */ */", [1]),
        ("a.odin", "#+build linux\n#partial switch x {}\n", []),
        ("a.wgsl", "let a = 1 / 2;\nlet b = a; // no", [2]),
        ("a.js", 'const a = "http://x"; const b = `//${1 /* no */}//`;', [1]),
        ("a.js", "const r = /[/]\\/\\/'/g; const s = a / b / c;", []),
        ("a.js", "x = y\n  // no\n", [2]),
        ("a.html", "<p>// yes</p>\n<!-- no -->\n<script>\n// no\n</script><style>a{} /* no */</style>", [2, 4, 5]),
        ("a.html", '<a href="https://x.y/#z">#</a>', []),
        ("a.sh", "#!/bin/sh\necho a#b ${a#b} $# '# x' \"# $(echo '#')\"\n", []),
        ("a.sh", "#!/bin/sh\necho a # no\n# no\n", [2, 3]),
        ("a.sh", "cat <<'E'\n# kept\nE\n# no\n", [4]),
        ("a.sh", 'x="$(cat a # no\n)"', [1]),
        ("a.yml", "a: 'x # y'\nb: c#d # no\n# no\nr: |\n  echo ${a#b} '#'\n  # no\nz: \"#\"\n", [2, 3, 6]),
        ("a.py", "x = '# yes'\ny = 1 " + "# no\n", [2]),
        ("a.md", "use " + model + " now", [1]),
        ("a.ts", "", [0]),
        ("a/b.kicad_pcb", "", [0]),
        ("a.scad", "", [0]),
    ]
    failed = 0
    for name, text, want in cases:
        got = [line for line, _ in problems(name, text.encode())]
        if got != want:
            failed += 1
            print(f"self test: {name} {text!r} gave {got}, wanted {want}")
    print(f"gate self test: {len(cases) - failed} of {len(cases)} passed")
    return failed == 0


def main():
    if not self_test():
        return 1
    listed = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT, check=True, capture_output=True
    ).stdout
    count = 0
    failures = 0
    for name in sorted(set(listed.decode().split("\0"))):
        path = ROOT / name
        if not name or not path.is_file():
            continue
        count += 1
        for line, message in problems(name, path.read_bytes()):
            failures += 1
            print(f"{name}:{line}: {message}")
    print(f"gates: {count} files, {failures} problems")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
