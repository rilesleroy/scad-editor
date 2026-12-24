# Grove

A structured editor for programs that have no source files. The codebase is one
binary file, `something.grove`, holding a tree. People edit the tree in a visual
editor, agents edit it over MCP, and the program keeps running while both do.

![The editor: outline, code, completion, the running program and its tweak sliders](docs/editor.png)

The language is Odin with a few ideas from Jai. Grove lowers the tree to Odin and
compiles it with the ordinary Odin compiler. That text goes to a cache directory
and is thrown away. The `.grove` file is the only thing you keep.

## Run the demo on a Mac

```
macos/demo.sh
```

This installs Odin with Homebrew if you don't have it, builds `bin/Grove.app` and
opens it on a copy of the demo at `~/Grove/orchard.grove`. The demo is a small
orchard with bees. Try these while it runs:

- Drag the `BEE_SPEED` slider. The value is written to the tree when you let go.
- Select any expression and press `Enter`. The bees keep their positions
  when the new code loads.
- Press `4`, then `1`. It is the same tree with different syntax.
- Press `l` on a call. The arrangement is saved in the file, and nothing is recompiled.

On Linux: `odin build src -out:bin/grove && bin/grove demo/orchard.grove`.

## Let an agent in

Claude Code:

```
claude mcp add orchard -- /path/to/grove/bin/grove mcp ~/Grove/orchard.grove
```

Claude Desktop, in `claude_desktop_config.json`:

```json
{ "mcpServers": { "orchard": { "command": "/path/to/grove/bin/grove", "args": ["mcp", "/Users/you/Grove/orchard.grove"] } } }
```

Keep the editor open. Edits by agents appear at once, glow for a few seconds, and
share your undo history. Several agents can work at the same time.

| For | Tools |
| --- | --- |
| Language models | `overview` `read` `search` `references` `define` `edit` `check` `test` `eval` `run` `history` `undo` `redo` |
| Decision models | `observe` `act` |

`observe` returns the current node, the type expected there and a numbered list of
every legal action. `act` takes one number and returns the next observation. No
action on the list can produce a malformed tree, so a model that can only pick from
a list can still write programs. The editor's `Space` menu shows the same actions.

`check`, `test`, `eval` and `run` compile and execute native code with your
permissions. Only connect agents you would let run commands on your machine.

## Keys

Everything on the bottom bar can also be clicked.

| Key | |
| --- | --- |
| arrows, `Shift+↑` `Shift+↓` | move, widen or narrow the selection |
| `Enter` | edit the selection (`Tab` takes a completion) |
| `Space` | every legal action here |
| `o` | add after |
| `r` `x` `/` `n` | rename, delete, comment, note |
| `l` | stack or flatten the selection |
| `Tab` | next hole |
| `g` `u` | go to definition, next use |
| `1` `2` `3` `4` | show as Odin, bare indentation, C, or nested nodes |
| `Cmd+F` `Cmd+Z` | find, undo |

![The same code drawn as nested nodes](docs/nodes.png)

## The language

Odin, plus:

| | |
| --- | --- |
| `???` | a hole. The tree is valid with holes in it, and each one knows its expected type |
| `TABLE :: #run make_table()` | runs at compile time and becomes a constant |
| `hp: int = 100` in a struct | default field values |
| `for &s.bees { it.pos += … }` | `it` and `it_index` without naming them |
| `@anything(args)` | notes on declarations, visible to tools |

Notes that Grove itself understands: `@state` marks the struct that survives hot
reloads, `@init` and `@frame` the procedures that run it, `@tweak(lo, hi)` gives a
constant a slider, and `@test` marks a test.

This is a subset of Odin, not all of it, and it does not read Jai source.

## Why no text

- **Names are links.** A use points at a declaration by id. A rename changes one
  node, and "find uses" is exact.
- **Formatting is a view.** Layout and syntax style never change the program.
- **Ids are stable.** Compiler errors, agents and hot reload all refer to nodes.
  State fields move across a reload by id, so renaming a field keeps its value.
- **Edits are transactions.** Each one applies completely or not at all, is checked,
  and records its author.

Git can still show readable diffs:

```
echo '*.grove diff=grove' >> .gitattributes
git config diff.grove.textconv '/path/to/grove/bin/grove print'
```

Git cannot merge two versions of a `.grove` file. Concurrent editing works through
the editor and MCP on one file, not through branches.

## Inside

| | |
| --- | --- |
| `src/node.odin` `codec.odin` | the tree and the binary format |
| `src/edit.odin` `actions.odin` | transactions, history, legal actions |
| `src/parse.odin` `print.odin` `resolve.odin` | text in, text out, names to links |
| `src/lower.odin` `build.odin` | to Odin, and compiler errors back to nodes |
| `src/player.odin` | the running program, in its own process so a crash can't take the editor down |
| `src/mcp.odin` | the MCP server |
| `src/imgui.odin` `editor.odin` | the interface, immediate mode on raylib |

```
odin test src -define:ODIN_TEST_TRACK_MEMORY=false
python3 tests/mcp_test.py bin/grove
```

## Influences

The interface follows the tools shown by Dion Systems (Allen Webster and Ryan
Fleury), presented in [The How And Why Of Reinventing The Wheel](https://www.youtube.com/watch?v=GB_oTjVVgDc):
layout and syntax as views of a stored tree, dense square cells, and motion that
follows nodes. The action palette and visible holes owe a lot to
[The evolution of a structural code editor](https://crowdhailer.me/2025-01-02/the-evolution-of-a-structural-code-editor/).
The font is JetBrains Mono (OFL, see `assets`).
