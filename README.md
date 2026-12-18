# scad-editor

A browser IDE for OpenSCAD. It has a live 3D view with hot reload, an instance tree and AST
explorer linked to the source, Customizer sliders, `part()` / `check()` extensions, and an LLM
chat agent that edits the model. Design and roadmap: [PLAN.md](PLAN.md).

```bash
npm install
npm run dev     # http://127.0.0.1:5173. Edits ../hardware (set CAD_ROOT to change it)
npm test        # language semantics, corpus vs. exported STLs, chat message formats
```

## Screenshots

Modeling workspace: OpenSCAD source beside the live 3D view of a parametric enclosure.

![Modeling workspace with OpenSCAD source and a rendered enclosure](docs/screenshots/modeling-workspace.png)

Customizer parameters: grouped sliders rewrite the model and the 3D view updates.

![Parameters panel with Customizer sliders next to the 3D view](docs/screenshots/parameters.png)

Design workspace: code, 3D view, and Parts & Checks with sizes, volumes, and passing checks.

![Design workspace showing the model, parts table, and checks](docs/screenshots/design-parts-checks.png)

Analysis workspace: per-part mass, volume, centre of mass, and print estimates.

![Analysis workspace with part properties and print estimates](docs/screenshots/analysis.png)

A board-aware enclosure: the case is built from a KiCad PCB, with the board shown as a ghost.

![Sensor enclosure modeled around a KiCad board](docs/screenshots/sensor-enclosure.png)

- Edits from any editor (Claude Code, VS Code) hot-reload. ⌘S saves; **autosave** (header) saves
  shortly after you stop typing and when you switch files.
- ⌘P opens any file by fuzzy name. ⌘-click or F12 on a module, function or variable jumps to its
  definition, following `include`/`use`.
- Click geometry to jump to the code that made it. Put the cursor on a call to see its instances.
- The viewport has solid / wire / x-ray modes, a section plane (X, Y or Z, with a slider and
  **flip**; cut faces show in red), a **measure** tool (click two points) and PNG screenshots.

### Layout, workspaces and themes

The window works like Blender: it is split into **areas**, and each area's header picks what it shows
(Code, 3D View, Files, Parameters, Inspector, Instances, AST, Parts & Checks, Console, Chat, Analysis).
The **⋮** menu splits, maximizes (Ctrl Space) or closes an area; drag the dividers to resize them
(double-click to even them out). The tabs at the top are **workspaces**: Modeling, Scripting, Quad View,
Agent and Analysis. Layouts are remembered, and the command palette can reset one.

- Keys act on the area under the pointer (click a 3D view to give it the keyboard). In a 3D view, `1` `3` `7` give front, right and top views
  (Ctrl for the opposite side), `0` gives isometric, `5` toggles orthographic, `2` `4` `6` `8` orbit,
  `.` frames the selection and Home frames everything. The top-row digits work too.
- ⌘K opens the command palette (themes, workspaces, areas, animations, navigation style, export,
  screenshots). ⌘P opens files, with recent ones first. `?` lists every shortcut.
- Themes, grouped in the picker:
  - **Editor:** Midnight, Daylight.
  - **Atmosphere:** **Aquatic**, a Cold War sonar console (phosphor green, scanlines, a sweeping sonar
    scope behind the model), and **Liquid Glass** / **Liquid Glass Dark** in the style of macOS and iOS 26
    (floating capsule bars, glass that catches the light under the pointer).
  - **CAD programs:** Blender, Fusion 360, SolidWorks, Onshape, FreeCAD, AutoCAD and KiCad, each with its
    program's viewport background and selection colour.

  The 3D view, PCB view and editor follow the theme.
- Each theme also sets the model's **look** in the 3D view; a view can pick another under **Shading ▾**:
  - **Standard:** flat facets.
  - **CAD:** smooth shading with crisp black edges and silhouettes, like "shaded with edges"; the CAD themes use it.
  - **Phosphor:** dark hulls traced in glowing vector lines; Aquatic uses it.
  - **Glass:** clear bodies whose rims catch the light; Liquid Glass uses it.
  - **Clay:** matte uniform grey, like Blender's solid mode.
  - **PBR:** each part's `material()` finish lit by a room (metals reflect it, clear parts are see-through); the Shading workspace starts in it.

  A heatmap or a colour mode other than "part" always shows its colours. The agent's renders always use Standard. With
  animations on, a new theme spreads out from the theme picker. Animations can be set to auto (follows
  the system's reduce-motion setting), full, reduced or off.
- Navigation: the default is left-drag to orbit; "Blender" navigation (command palette) uses middle-drag
  to orbit, Shift+middle to pan and Ctrl+middle to zoom.

### 3D view tools

Laid out like Blender's 3D viewport: a **toolbar** on the left (T: select, measure, section, local view,
frame) and a **sidebar** on the right (N: the selected item's location, size and source line; the view's field
of view, projection, navigation and overlays). The header has **Overlays** (grid, axes, edges, ghosts,
bounding boxes, face orientation, statistics) and **Shading** (solid / wire / x-ray, coloured by part,
material, random or clay). Click a view to give it the keyboard, then: `` ` `` view pie, `Z` shading pie,
`/` local view of the selected part, `H` / `Alt H` hide / show, `Shift Z` wireframe, `Alt Z` x-ray, `M`
measure, `Shift C` frame all. The axis gizmo in the corner snaps to a view when clicked.

The **Outliner** lists parts with visibility and local-view toggles; open one to see its instances.

### Analysis

The **Analysis** area (Analysis workspace) works on the evaluated parts:

- **Properties**: material per part, volume, mass, area, centre of mass, assembly totals, print estimates
  (filament and time), and a BOM as CSV or Markdown.
- **Printability**: overhang map (adjustable angle) and wall-thickness map.
- **Thermal**: steady-state heat conduction on a voxel grid. Add heat sources (a part, or the box around the
  selected instance), pick cooling, joints and resolution, and run: the 3D views show surface temperatures,
  and the table flags plastics past their service temperature. `%` reference geometry (e.g. a board drawn as a
  ghost) can take part as solid bodies. Simulate the model in its assembled arrangement.

### Electronics (KiCad boards, schematics, SPICE)

The **Electronics** workspace puts the PCB, Schematic, Code + Circuit, Board Checks and Calculators areas
side by side. Selecting a part or net in any of them selects it in all of them, and in the 3D view.

- **PCB** (click a `.kicad_pcb`): copper layers, pads, vias, zones, silkscreen, fab, courtyards and edge
  cuts on a canvas. Layer toggles, view from the bottom, net highlight, hover details, ratsnest for unrouted
  connections and DRC markers. Keys: F fit, B flip, arrows pan, +/− zoom, Esc clears.
- **Schematic** (click a `.kicad_sch`): the sheet drawn from its embedded symbols, with a side panel of ERC
  issues, nets and parts. Double-click a part to find it on the board.
- **Board Checks**: DRC-lite (track width, clearance and shorts, annular ring, drill, copper to edge, hole to
  hole, unrouted nets) with fab presets; BOM with CSV/Markdown export and a schematic ↔ board consistency
  check; IPC-2221 current capacity per net; a board summary.
- **Circuit**: open or create a SPICE netlist (`.cir`/`.sp`) in the editor and it simulates as you type:
  `.op`, `.dc`, `.ac` (Bode plots, −3 dB readouts) and `.tran` (min/max/avg readouts), with zoomable plots
  and CSV export. R L C, V/I sources (DC, AC, PULSE, SIN, EXP, PWL), E G F H, diodes, BJTs, MOSFETs, switches,
  `.subckt`/`.param`/`.model`, and built-in models (1N4148, 1N4007, 1N5819, LED, 2N3904, 2N3906, 2N7000,
  BSS138, BSS84, `OPAMP`, `OPAMP5` …). Errors show in the editor.
- **Calculators**: Ohm's law, dividers (with E-series pair search), LED resistor, RC/RL/LC, E-series values,
  IPC-2221 trace width and via current, linear regulator dissipation, battery life. Inputs take engineering
  notation (`4k7`, `20 mA`).
- **Thermal from parts**: a footprint `Power` field (e.g. `0.6W`) makes that part a heat source in the
  Analysis area's thermal simulation, which reports a board-side temperature per part.
- **Enclosures**: the PCB area's Enclosure button (or ⧈ on a board in the file tree) makes
  `<board>_enclosure.scad` (and `lib/pcb.scad` if missing): a case with standoffs at the mounting holes,
  openings for edge connectors, a lid, fit checks and the board as a `%` ghost. Save the board in KiCad and the
  model updates.
  - Builtins: `pcb_info`, `pcb_outline`, `pcb_holes`, `pcb_components` read the board (outline, drills,
    courtyard × height per part, top or bottom, watts). Paths are relative to the design.
  - `lib/pcb.scad`: `pcb(file)`, `pcb_board`, `pcb_components` (each part a `pcb_part(ref, watts)`),
    `pcb_edge_cutouts`, `pcb_mount_holes`, `pcb_size`, `pcb_thickness`, `pcb_tallest`.
  - Part heights come from a footprint `Height` field, else a guess from the footprint name; override with
    `heights = [["J1", 3.5]]`. These builtins are scad-editor only, not stock OpenSCAD.

KiCad files are read-only here: edit them in KiCad; the areas update when you save. The chat agent can read
boards and schematics (`board_info`, `schematic_info`) and write and simulate netlists (`simulate`).

### Analytics

The **Analytics** workspace shows where your time goes (workspaces, areas, 3D-view modes, actions, daily
activity; recorded only in this browser, only while you're active), evaluation performance, LLM spend
across saved chats, and the Rust server's request metrics.
- **Export Project Zip** downloads every source file plus the open model's print-pose STLs, BOM CSV and
  shopping list, under `exports/`. STLs are made only for that zip: nothing is ever written into the
  project. Click an `.stl` already on disk to preview it. The tree also creates, duplicates, renames/moves and deletes files and folders.
- `part("name", color, material) …;` declares an exportable part. `check("label", condition);` runs after
  geometry is built and may use `bbox()`, `size()`, `volume()`, `bodies()`, `gap()`, `overlap()`.
- `material("brass") …` (aluminium, brass, plastic, pla_black, pla_white, rubber, glass) gives geometry a render finish for the 3D
  view's **PBR** look and the **Shading** workspace's **Materials** area; Analysis starts from it.
- For stock OpenSCAD, put `lib/scad-editor.scad` on the library path and `use <scad-editor.scad>`.

### Projects and declared parts (optional)

Without manifests every folder is a plain model folder, as above. Two optional JSON files add structure
(edit them in any text editor; they reload on save, and problems show as **⚠ manifest problems** in the top bar):

- `<project>/project.json` in a top-level folder groups models and libraries:
  `{ "name": "chair", "description": "", "models": ["seat", "../chair_macropad"], "lib": ["lib/"] }`.
  Folders are relative to the project folder and may sit outside it, so existing model folders can join a
  project without moving. `models` defaults to every subfolder holding `<folder>/<folder>.scad`. A **project
  picker** appears in the top bar: picking a project narrows the file list, quick open and the agent (its file
  list, `grep` and `edit_file` listings, and the library signatures it is shown) to the project's folders.
  Includes from elsewhere (e.g. `parts/`) still resolve, and the agent can still read or grep them by path.
- `<model>/part.json` beside `<model>.scad` declares the model's parts:
  `{ "parts": [{ "name": "case", "module": "case", "export": "stl" }, { "name": "jig", "export": "none" }] }`.
  A part is its `part("case")`, or else its module (default: the part's name) evaluated on its own. Parts &
  Checks then lists the declared parts with where each comes from, its checks and its export target, and
  the project zip contains only those, as `exports/stl/<model>-<part>.stl`.

## Rust server

`server-rs/` is a standalone server with the same API, for running without Node or hosting on a box:

```bash
npm run serve   # builds the UI, then runs the server on http://127.0.0.1:8080
```

Settings come from the environment: `CAD_ROOT` (default `../hardware`), `DIST` (`dist`), `HOST`, `PORT` (8080),
`ALLOWED_HOSTS` (extra host names when serving beyond localhost), `RUST_LOG` (e.g. `scad_server=debug`),
`LOG_FORMAT=json`. It logs every request with its timing, keeps latency percentiles per route and per LLM
provider (time to first byte and total) at `GET /api/metrics`, and with `SCAD_TRACE=trace.json` writes a
trace of every request and upstream call that opens in https://ui.perfetto.dev. Keys, chats and the voice
agent are shared with the Node dev server. It has no login: keep it on localhost, or put it behind
something that authenticates.

Rust comes from `rustup` (Homebrew's `rustup` is keg-only: add `/opt/homebrew/opt/rustup/bin` to `PATH`).

## Chat agent

**Chat** (top right) opens the agent. Pick a provider and model. **🔑** in the top bar lists every API key
(each chat provider and ElevenLabs) with its own paste field. Providers: Claude, OpenAI, Grok (xAI), Gemini, OpenRouter, DeepSeek, Mistral, Groq, and Ollama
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

### Voice brainstorming

**Voice** (chat header) starts a spoken conversation with an ElevenLabs agent that knows the open
model: its source and latest evaluation, refreshed while you talk. Brainstorm out loud, then **End &
make plan**: your chat model condenses the conversation into an action plan (goal, decisions,
steps, open questions). Edit it, then **Run plan** to hand it to the CAD agent.

- Paste an ElevenLabs key when asked (or set `ELEVENLABS_API_KEY`). On first use the dev server
  creates the agent in your ElevenLabs account ("scad-editor brainstorm", talking via Claude Sonnet
  5.5) and keeps it in sync with `src/agent/voice-agent.ts`; its id lives in
  `~/.config/scad-editor/voice.json`.
- Use a normal browser at http://127.0.0.1:5173: it needs the microphone.

How keys are handled:
- Pasted keys are stored by the dev server in `~/.config/scad-editor/keys.json` (owner-only
  permissions, outside anything the dev server serves).
- Keys in the environment also work (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `XAI_API_KEY`, …).
  A pasted key overrides the environment one.
- The browser never sees a key: all model requests go through the dev server's `/llm/<provider>`
  proxy, and only this page can use it.
- `<PROVIDER>_BASE_URL` (e.g. `ANTHROPIC_BASE_URL`) redirects that provider's requests, including
  pasted keys, the same way it does for the providers' own SDKs.
