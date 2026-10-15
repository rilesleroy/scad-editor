# scad-editor

A browser IDE for OpenSCAD. It has a live 3D view with hot reload, an instance tree and AST
explorer linked to the source, Customizer sliders, `part()` / `check()` extensions, and an LLM
chat agent that edits the model. Design and roadmap: [PLAN.md](PLAN.md).

```bash
npm install
npm run dev     # http://127.0.0.1:5173. Edits ../cad (set CAD_ROOT to change it)
npm test        # language semantics, corpus vs. exported STLs, chat message formats
```

- Edits from any editor (Claude Code, VS Code) hot-reload. ⌘S saves; **autosave** (header) saves
  shortly after you stop typing and when you switch files.
- ⌘P opens any file by fuzzy name. ⌘-click or F12 on a module, function or variable jumps to its
  definition, following `include`/`use`.
- Click geometry to jump to the code that made it. Put the cursor on a call to see its instances.
- The viewport has solid / wire / x-ray modes and a section plane (X, Y or Z, with a slider and
  **flip**); cut faces show in red.
- **Export STL** writes every part next to the `.scad` file. Click an `.stl` in the file tree to
  preview it. The tree also creates, duplicates, renames/moves and deletes files and folders.
- `part("name", color) …;` declares an exportable part. `check("label", condition);` runs after
  geometry is built and may use `bbox()`, `size()`, `volume()`, `bodies()`, `gap()`, `overlap()`.
- For stock OpenSCAD, put `lib/scad-editor.scad` on the library path and `use <scad-editor.scad>`.

## Chat agent

**Chat** (top right) opens the agent. Pick a provider and model, then click **Keys** to paste an API
key. Providers: Claude, OpenAI, Grok (xAI), Gemini, OpenRouter, DeepSeek, Mistral, Groq, and Ollama
(local, no key).

- The agent views and edits `.scad` files. Every edit is saved, appears in the editor as an
  undoable change, re-runs the model, and comes back to the agent with a report: errors, part
  sizes, and check results.
- It can also render the model (iso, front, top, right) and inspect the instance tree.
- Select geometry before asking ("make this thicker") to point at it.
- After a run that changed files, **Undo** puts them all back; the agent is told on your next message.
- Conversations save automatically per project (in `~/.config/scad-editor/chats/`); pick an old one
  from the history menu to continue it. The footer shows tokens used and, for Claude models, the
  estimated cost.

How keys are handled:
- Pasted keys are stored by the dev server in `~/.config/scad-editor/keys.json` (owner-only
  permissions, outside anything the dev server serves).
- Keys in the environment also work (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `XAI_API_KEY`, …).
  A pasted key overrides the environment one.
- The browser never sees a key: all model requests go through the dev server's `/llm/<provider>`
  proxy, and only this page can use it.
- `<PROVIDER>_BASE_URL` (e.g. `ANTHROPIC_BASE_URL`) redirects that provider's requests, including
  pasted keys, the same way it does for the providers' own SDKs.
