# scad-editor — plan

A browser IDE where a CAD model is a program, the program's AST is visible and navigable, and an LLM agent edits it in a tight **edit → evaluate → inspect → fix** loop. The same tools are exposed over MCP, so Claude Code (or any MCP client) can drive the open IDE too.

Status (2026-11-04): **Phases 0–2 and 7 built, plus a first cut of Phase 3.** Done: evaluator, Manifold kernel, IDE with hot reload, `part()` and `check()` with geometric queries, an LLM chat agent with tools, and assemblies (nested parts, `at=` poses, vitamins, the `hardware/parts/` library, BOM, mass). Next: an eval suite (Phase 5) and the MCP bridge (Phase 4).

Decisions taken while building:
- Skipped the Phase 0 bake-off and wrote the evaluator (~1k lines). The candidates didn't advertise the per-node hooks needed for the instance tree and provenance; the corpus and STL oracles passed on the first run.
- **Chat agent (Phase 3, first cut):** a chat column with a provider and model picker.
  - Providers: Claude via the official SDK, plus OpenAI, Grok, Gemini, OpenRouter, DeepSeek, Mistral, Groq and Ollama through the OpenAI-compatible API.
  - Tools: edit_file, render, inspect and status. Claude gets the Anthropic-defined text editor tool.
  - Keys: pasted in the UI and stored by the dev server in `~/.config/scad-editor/keys.json` (0600, outside the served folder), or taken from environment variables. Requests go through a `/llm/<provider>` proxy, so keys never reach the browser.
  - Verified end to end against a scripted mock of both APIs. A one-file build was tried and dropped in favor of the dev server.
- Open question 4 (saving): explicit ⌘S. Disk edits from other tools reload a clean buffer; if the buffer is dirty, a banner offers keep mine / take disk.
- **Assemblies (Phase 7):** built as §4.4 describes. Choices made along the way:
  - Files with flat top-level `part()` calls and no new arguments export byte-identical STLs; a baseline of every `hardware/` part was checked after each step.
  - `at=` is a marked transform above the part. The print pose is the world transform with every `at=` dropped, so a part without one has a single pose.
  - A part name that is a unique last segment still works in queries (`bbox("lid")` for `box/lid`). Repeated instances still merge into one exported STL.
  - `pcb()` is `vitamin(board = file)`. A board inside a `%` ghost is still bought and weighed; other ghosted vitamins are not.
  - Mass: printed parts by volume × density × infill; vitamins by `vitamin(id, mass = g)`, else catalog `mass_g`, else unweighed (left out of `mass()`/`cog()`, counted as "+N unweighed" in the BOM); boards by FR-4 area plus 0.2 g per part.
  - `fasten()` is a library module in `parts/fasteners.scad` on top of one builtin, `cut_into(part)`, which subtracts its children from a part defined anywhere. Stock OpenSCAD draws the screws and skips the cut.
  - `magnets_attract()` reads the pole from each `magnet(...)` call in the instance tree, the same way `pcb_part` is found, so the library stays plain OpenSCAD.
  - zyn_node is split into `dims.scad`, `sled.scad` (renders alone) and the assembly `zyn_node.scad`. Its only magnet is the MagSafe ring and it has no screws. The `chair_macropad/*_export.scad` stubs are deleted.

---

## 1. Decisions at a glance

| Area | Choice | Revisit when |
|---|---|---|
| Language | OpenSCAD syntax and semantics, run by **an evaluator we own** (adopted or written, decided in Phase 0), plus three small extensions (`part()`, `check()`, Customizer-style params). Files stay `.scad`. | Agent evals show the dialect itself is the main failure source (§3) |
| Geometry kernel | **Manifold** (WASM) in a Web Worker, memoized per CSG node | STEP export or real edge fillets become requirements → add OpenCascade as a second backend |
| Hot reload | Re-parse + re-evaluate on every edit and every disk change; only changed subtrees recompute geometry | Interpreter alone exceeds ~20 ms → incremental interpretation |
| AST explorer | Two linked trees: **syntax tree** (what you wrote) and **instance tree** (what it evaluated to, with resolved args and bounding boxes), linked to editor and viewport both ways | — |
| Agent harness | **One tool registry, two surfaces**: an in-app agent loop (Claude via the official SDK, other models via OpenAI-compatible APIs) and an MCP endpoint for Claude Code / Claude Desktop / any MCP client | — |
| Server | Vite dev server + **one plugin**: project files (read/write/watch), LLM key store + proxy, MCP endpoint (Phase 4) | Distributing to other people → standalone server |
| UI | TypeScript, Preact + signals, CodeMirror 6, three.js | — |
| Assemblies | Nested `part()` paths, print pose + `at=` assembled pose, `vitamin()` with a `hardware/parts/` library and a CSV catalog feeding one BOM (§4.4) | `at=` arithmetic dominates agent failures → mates/joints |
| History | git (repo initialized 2026-10-13). Files are edited in place, with no `_00N` copies; diffs and earlier versions come from git | — |

---

## 2. Starting point

- `hardware/` (then `cad/`) has ~1.3k lines of OpenSCAD: `chair_macropad.scad` (5 iterations, older ones in git history) and `scad_tutorial/`, with `print_lib.scad` now in `lib/` (calibrated tolerances and print helpers). By frequency: `translate`, `cube`, `module`, `cylinder`, `for`, `difference`, then `hull`, `linear_extrude`, `rotate_extrude`, `offset`, `polygon`, list comprehensions with `let`/`each`, `include`/`use`, `children()`, `color()`, `minkowski` (1×), `text()` (3×, tutorials only).
- Today's loop: Claude Code + the `openscad` skill (PNG renders via the OpenSCAD CLI) and the `scad-view` mod (re-exports STL on every Write/Edit; a three.js page polls for it).
- What this project fixes:
  1. **The native `openscad` binary no longer runs on this Mac.** The installed `OpenSCAD-2021.01.app` is x86_64-only and fails with `bad CPU type in executable`, and both the skill and scad-view depend on it. A WASM kernel in the browser removes the dependency.
  2. Every edit is a full CLI render plus STL round-trip. Target: **under 100 ms from edit to pixels** for macropad-sized models.
  3. The LLM only sees PNGs. It gets no numbers (bboxes, gaps, body counts) and has no way to point at "that hole".
  4. Multi-part export needs hand-written `*_export.scad` stubs.
  5. Parameters can only be changed as text.
- Free test oracles already exist: the exported STLs. For example, `chair_macropad_case.stl` has bbox `[0,0,-2.6]..[64,96,15.8]` and volume 18.65 cm³, and `chair_macropad_clip.stl` has 31.20 cm³. The evaluator must reproduce these numbers.
- Side finding from those numbers: in the current macropad the clip bosses (r 4.6 at z = 2) reach **2.6 mm below z = 0**, the face that goes on the bed. Feedback like this should surface automatically. In this design it is one `check()` line (§4.2).

---

## 3. Language decision

| | A. Stock OpenSCAD (official WASM build) | B. OpenSCAD dialect, own evaluator | C. New language |
|---|---|---|---|
| LLM priors | strong | strong (same syntax) | none; must be taught in the prompt |
| Opens existing `hardware/` files | all | core subset now, `text()` later | needs a translator |
| Geometry ↔ source links | no (black box) | yes (per-triangle provenance) | yes |
| Incremental re-eval | no; full re-render per edit | yes; memoized per node | yes |
| Checks and geometric queries | only after the fact, re-running per part | in the language (`check()`, `bbox()`, `gap()`) | first-class |
| Build cost | lowest | ~2.5k LOC plus a compatibility long tail | highest (spec, docs, prompt teaching, translator) |

**Pick B.** Every feature that sets this apart needs to own the evaluator: click-to-source, instance tree with numbers, per-node caching for real hot reload, and checks the agent can grade itself against. Keeping OpenSCAD syntax keeps the LLMs' strong priors and opens your existing files on day one. The corpus uses a modest subset, so the long tail can wait.

"Own the evaluator" doesn't have to mean writing it from scratch. Candidates to try first are in Phase 0: `@moicad/sdk` (a TS OpenSCAD parser and evaluator on manifold-3d), `openrscad-engine` (Rust → WASM), and `openscad-parser` (alufers; TS, MIT, AST with spans and scope analysis). Adopt or fork one if it passes the corpus and exposes spans and an instance tree.

**What would trigger C.** Agent evals (Phase 5) show a dominant failure the dialect can't express. The likeliest is placement arithmetic: wrong `translate()` offsets that relative placement would fix, and relative placement needs geometry as values. Cheaper steps come first: (1) allow query functions outside `check()` (lazy per-part evaluation), then (2) add anchor/attach helpers to a stdlib. If C still wins, build it as an **AST → AST translation from B**, so every existing file migrates mechanically. Owning the AST is what keeps this decision reversible.

Reference sketch of what C would add (not planned work):

```
param wall = 2.6mm in [1.2, 5];
let base = box([64, 96, 15.8]);
let boss = cyl(r=4.6, h=5).rotate(x=-90).at(base.face(FRONT), [16, 2]);
part case = (base + boss) - box(base.size - [2*wall, 2*wall, 0]).at(base.top);
check "flat on bed": case.bbox.min.z >= 0;
```

---

## 4. Language: OpenSCAD + extensions

### 4.1 Core (Phase 1): exactly what the corpus needs

- **Syntax:** the full OpenSCAD grammar: statements, expressions, list comprehensions (`for`/`let`/`each`/`if`/`else`), function literals, modifiers `* ! # %`.
- **Semantics that must match OpenSCAD exactly** (this is where naive evaluators diverge):
  - In each scope, assignments are evaluated before module instantiations. A reassigned variable keeps its first position and takes its last value (with a warning). `chair_macropad.scad` relies on this: `xiao_bay_x` is used in `case_shell()` 60 lines above its definition.
  - `$`-variables are dynamically scoped and can be passed to any call (`cylinder(…, $fn=24)`, `my_module($fn=24)`).
  - Variables, functions, and modules have separate namespaces.
  - `include` is textual. `use` imports only modules and functions, and their own file's top-level variables stay visible inside them.
  - `children()`, `children(i)`, `$children`; recursion with a depth limit; `undef` propagation; vector/matrix arithmetic; ranges.
- **Builtins:** about 50 functions (math, list, string, type tests, `echo`, `assert`). Geometry: `cube sphere cylinder polyhedron square circle polygon translate rotate scale mirror multmatrix resize color union difference intersection hull linear_extrude rotate_extrude offset render minkowski` (Manifold has native `minkowskiSum`).
- **Faceting:** port OpenSCAD's `get_fragments_from_r` and its circle/sphere point layouts exactly, so meshes match stock OpenSCAD output.
- **Deferred until a real model needs it:** `text()` (opentype.js + bundled Liberation Sans, OpenSCAD's default font; only the tutorials use it), `import()`, `surface()`, `projection()`, BOSL2.

### 4.2 Extensions

All three are written as ordinary OpenSCAD calls, so files still parse in stock OpenSCAD. `lib/scad-editor.scad` (~10 lines) defines them as no-ops/echoes for when a file is opened there with `use <scad-editor.scad>`. The IDE ignores that line.

1. **Parameters**: standard Customizer comments. No new syntax, and LLMs already know it from Thingiverse. Top-level literal assignments are params: a trailing `// [min:step:max]` gives the range, the preceding comment gives the description, and `/* [Group] */` gives the group. These drive the sliders and the agent's `set_params` tool.
   ```
   /* [Case] */
   // Side wall thickness
   wall = 2.6; // [1.2:0.1:5]
   ```
2. **Parts**: named, separately exportable bodies, colored in the viewport. They replace the `*_export.scad` stubs. A file with no `part()` calls is one part, `main`.
   ```
   part("case", "SteelBlue") top_case();
   part("clip", "Orange") compliant_clip();
   ```
3. **Checks**: design requirements that run on every evaluation, like tests. A failing check is not an error: geometry still renders, and failures are listed in the UI and in every agent tool result.
   ```
   check("walls printable",   wall >= wall_min);
   check("case flat on bed",  bbox("case")[0][2] >= 0);    // fails today: -2.6
   check("clip is one piece", bodies("clip") == 1);
   check("lid clears case",   gap("lid", "case") >= 0.2);
   ```
   The query functions `bbox`, `size`, `volume`, `bodies`, `gap`, and `overlap` are only legal inside `check()` in v1. Checks run after all parts are built, so there are no ordering or cycle problems.

Conventions (documented and taught to the agent, not enforced): units mm, Z up, front = −Y, model parts in print orientation where possible.

### 4.3 AST and instance tree

- AST nodes carry a `span` (file, start, end) and a stable `id` derived from the structural path (module + statement index path). Selection and expanded state survive edits that shift lines.
- Evaluation produces an **instance tree**: the CSG tree after modules, loops, and conditionals expand. Each instance records kind, resolved args, call-site AST id, module call chain, world bbox, eval time, and cache hit/miss.
- Refs that humans and LLMs both use: `L80` = a call site, `L80#5` = its 6th instance, `case` = a part.
- Text form returned by `inspect` (identical siblings fold, cutters are labeled). Line numbers below are real for `chair_macropad.scad`:
  ```
  part case   [0,0,-2.6]..[64,96,15.8]   1 body   18.65 cm³
  └ top_case()                        L186
    └ difference                      L187
      ├ case_shell()                  L188 → L103
      │ └ difference                  L104
      │   ├ union                     L105
      │   │ ├ cube([64,96,15.8])      L106
      │   │ └ clip_boss(…) ×2         L107-108   [11.4,0,-2.6]..[52.6,5,6.6]
      │   └ 4 cutters                 L110-116
      └ key_and_encoder_cuts()        L189 → L120   cutter
        └ translate([0,0,-1])         L121
          ├ key_grid(3.8) → choc_switch_cut(3.8) ×9   L122 → L80
          └ encoder_cut(3.8)          L123
  ```

### 4.4 Assemblies, parts library and BOM

Added 2026-11-04. Scope: organize multi-part products inside the current dialect. A Python rewrite was considered and set aside (it replaces the evaluator, kernel and click-to-source that already work).

**Today.** One file per product; `part()` calls sit at top level, so the part list is flat. Boards come in as `translate(...) pcb(file)`, a ghost, not a tracked part. Parts are modeled in print orientation, so there is no assembled view and print layout at once. Nothing is reused: `hardware/parts/` is empty and screws and magnets are remodeled per product. `chair_macropad/*_export.scad` are leftover stubs that `part()` replaced.

**Already there to build on.** The instance tree (§4.3) already has the nesting and world transforms. `bom()` / `bomCsv()` in `src/electronics/checks.ts` group a board's parts by value, footprint and MPN. `src/analysis/materials.ts` has densities. `hardware/lib/print_lib.scad` has calibrated clearances and M3-only hole helpers (`bolt_hole`, `heatset_m3`, `nut_trap_m3`, `heatset_boss_m3`).

#### Hierarchy

A `part()` inside a `part()` is a sub-assembly. Names are paths; repeated parts get an index.

```scad
part("head") {
  part("shell", "SteelBlue") shell();
  part("lens") lens();
  for (i = [0:3]) translate(screw_xy[i]) vitamin("M3x8 SHCS") shcs(3, 8);   // head/M3x8 SHCS[0..3]
}
```

Parts from a `use <>`d file are named under the calling part, so two files can both have a `"lid"`. Larger products split into one file per part plus an assembly file that places them; each part file still renders alone. Small products stay one file.

#### Print pose vs assembled pose

Model each part in print orientation (the existing convention). `at = [translate, rotate]` places it in the assembly:

```scad
part("lid", "Orange", at = [[0, 0, 15.8], [180, 0, 0]]) lid();
```

The 3D view gets a toggle: **Assembled**, **Print layout** (every part in print pose, spread over a bed) and **Exploded** (a slider pushes parts out from the assembly centre). STL export always uses print pose. Checks that compare parts (`gap`, `overlap`, `interference`) run in assembled pose; per-part printability checks (`bbox(...)[0][2] >= 0`) run in print pose.

#### Vitamins (bought parts)

`vitamin(id)` marks geometry as bought: drawn and placed like a part, never exported, counted in the BOM. `pcb()` registers as a vitamin automatically, with its components as children.

```scad
vitamin("M3x10 SHCS") shcs(3, 10);
vitamin("magnet 4x2 N52") magnet(4, 2, pole = "N");
vitamin("CA glue", source = "bulk");   // no body; listed only
```

#### Parts library: `hardware/parts/`

Every vitamin is two modules: the **body** (placed, shown) and the **cutter** (the hole or pocket in a printed part). Cutters use the `print_lib` clearances, so tolerances live in one place. Size tables are plain lists, e.g. `SHCS = [[3, 5.5, 3.0, 2.5], …]` for d, head d, head h, hex key (ISO 4762).

| File | Bodies | Cutters |
|---|---|---|
| `fasteners.scad` | `shcs(d, l)`, `button_head(d, l)`, `nut(d)`, `washer(d)`, `heatset(d)`, `standoff(d, l)`; M2, M2.5, M3, M4, M5 | `shcs_hole(d, l, head_depth)`, `nut_trap(d)`, `heatset_hole(d)` |
| `magnets.scad` | `magnet(d, h, pole)` discs, starting with 4 mm | `magnet_pocket(d, h, fit = "press" \| "glue")` |
| `bearings.scad` | 608, MR and 6xx miniature | `bearing_pocket(id)` |
| `motion.scad` | SG90 / MG90S servo with horn and tabs; N20 gearmotor | matching mounts |
| `power.scad` | 21700, 18650, D cell; Qi receiver coil | cell cradles |

Warnings the library raises: a non-stock length (`shcs(3, 9)` → "M3x9 not a stock length (8, 10)"); facing magnets that repel (`magnets_attract("lid", "base")` compares recorded poles, the classic magnetic-connector mistake).

**One position list for hole and screw.** A screw and its hole placed separately drift apart. The pattern is one list used twice, with an optional helper that does both:

```scad
screws = [[5, 5], [59, 5], [5, 91], [59, 91]];
part("case") difference() { shell(); for (p = screws) translate(p) shcs_hole(3, 10); }
for (p = screws) translate([p.x, p.y, top]) vitamin("M3x10 SHCS") shcs(3, 10);
// or: fasten(screws, d = 3, l = 10, into = "case");
```

#### Catalog: `hardware/parts/catalog.csv`

Buying data keyed by vitamin id. OpenSCAD never reads it; the BOM panel joins against it. Missing ids show blank cells, not errors.

```
id,name,supplier,url,unit_price,mass_g,on_hand
M3x10 SHCS,ISO 4762 M3x10 A2,…,0.06,1.1,200
```

`hardware/` is public at `/cad/`: prices and links are fine there, account numbers and private supplier notes are not.

#### BOM panel

Built from the assembly tree; quantities multiply through repeats (4 legs × 2 screws = 8).

| Section | Columns |
|---|---|
| Printed | part path, material, qty, volume, mass, filament g |
| Bought | vitamin id, qty, where used (paths), unit price, total, on hand → short by N |
| Boards | one fab line per board, expanding to that board's existing `bom()` |

Totals: cost, mass, parts to print, distinct parts to buy. Clicking a row highlights every instance in the viewport (reuses click-to-highlight). Exports: full CSV, a shopping list of shortages grouped by supplier, and print-pose STLs for every printed part. The agent gets a `bom` tool.

#### Mass and centre of gravity

Printed parts: volume × density × an infill factor (`part("leg", material = "petg", infill = 0.3)`; walls are not modeled separately, good to about 10 %). Vitamins: `mass_g` from the catalog. Boards: area × FR-4 density plus a component allowance. The viewport shows a CoG marker; `mass()` and `cog()` work in checks (`check("under 500 g", mass() < 500)`).

#### Outliner

The flat Parts panel becomes a Blender-style outliner: the tree, eye (hide), solo, isolate, colour swatch, check badges (✓/✗) per part, and a filter for printed / vitamins / boards. Click a name to highlight, double-click to frame.

#### Compatibility

`at=`, `infill=`, `vitamin()` and the new queries get no-op shims in `lib/scad-editor.scad`, so files still open in stock OpenSCAD. Files with flat top-level `part()` calls behave as now. `/cad/<path>` and `/editor/#<path>` URLs do not change.

#### Not planned yet

Mates and joints (snap a part to a named face of another): add when `at=` arithmetic turns out to be the pain point in agent evals. Live supplier prices and stock sync: add if hand-editing the catalog gets tedious.

---

## 5. Architecture

```
 browser tab
┌────────────────────────────────────────────────────────────────────┐
│ UI: editor (CM6) · viewport (three.js) · AST/instance trees ·      │
│     params · parts/checks · agent chat                             │
│                 ▲ meshes, trees, diagnostics, checks               │
│ project store (files, selection, last eval) + tool registry        │
│        │ source                     ▲ results                      │
│ kernel worker: parse → evaluate → Manifold (WASM), memoized        │
└────────┬───────────────────────────────────────────────────────────┘
         │ HTTP + Vite's WebSocket (127.0.0.1 only)
┌────────▼───────────────────────────────────────────────────────────┐
│ Vite dev server + one plugin                                       │
│   /fs     list · read · write; change events from Vite's watcher   │
│   /llm/*  key-injecting proxy (keys in .env, never in the browser) │
│   /mcp    MCP endpoint; tool calls forwarded to the open tab       │
└────────▲──────────────────────────────▲────────────────────────────┘
         │ edits .scad on disk          │ MCP over HTTP
    any editor / Claude Code ───────────┘
```

### 5.1 Evaluation pipeline (the hot-reload path)

1. **Trigger:** an editor change (debounced ~80 ms), a disk change pushed by the server, a param slider, or an agent edit.
2. **Parse** (<2 ms). On syntax errors, show them inline, keep the last good geometry, and stop.
3. **Worker:** interpret to an instance tree. Geometry per node comes from Manifold, memoized by `hash(op, resolved args, $fn/$fa/$fs, child hashes)`. Only changed nodes and their ancestors recompute, and Manifold booleans are fast enough that ancestor recompute is fine.
4. **Worker returns** per-part meshes (positions, indices, per-triangle provenance) as transferables, plus the instance tree, diagnostics, `echo` output, check results, and timings.
5. **UI** swaps meshes, keeps the camera and selection, and updates panels.

- **Memory:** Manifold objects live in the WASM heap. After each eval, `.delete()` cache entries unused for 2 evals.
- **Runaway code:** an interpreter step budget and recursion limit give a deterministic error instead of a hung worker. Slow kernel ops (hull, Minkowski) are cancellable via Manifold's `ExecutionContext.cancel()`. Edits that arrive mid-eval coalesce (latest wins). Restarting the worker is a last resort, because it drops the cache.
- **Provenance:** this is built into Manifold. Every primitive gets a fresh original ID, and IDs survive booleans. `getMesh()` returns `runIndex`, `runOriginalID`, and `runTransform`, so a triangle maps to a run, the run to (primitive ID, transform), and that pair to a unique instance and its call site. Copies share an ID, but each run carries its own transform, so instances stay distinguishable. Don't call `asOriginal()` on primitives: they already have IDs, and it merges coplanar faces.
- The manifold-3d build is single-threaded, so it needs no SharedArrayBuffer and no COOP/COEP headers. It also runs in Node, which the headless evals rely on.

### 5.2 Files and hot reload from disk

- Project root is a directory, defaulting to `../hardware` (env `CAD_ROOT`). The plugin exposes list/read/write and pushes change events using Vite's own file watcher and WebSocket, so no new dependencies.
- An edit from any editor (Claude Code, VS Code, vim) to a `.scad` under the root runs the same pipeline. Includes are tracked: saving `print_lib.scad` re-evaluates every open file that includes it.
- Conflicts: if the IDE buffer is clean, disk wins silently. If it is dirty, a banner offers "keep mine / take disk".

---

## 6. Agent harness

### 6.1 Tools: one registry, two surfaces

```ts
type Tool = {
  name: string
  description: string
  input: JSONSchema                 // reused for Claude, OpenAI-style function tools, and MCP
  surfaces: ('agent' | 'mcp')[]
  run(input: unknown, ctx: Ctx): Promise<Block[]>   // text + image blocks
}
```

| Tool | Surfaces | What it does |
|---|---|---|
| file editor: `view` / `create` / `str_replace` / `insert` | agent | Edits `.scad` files. For Claude, use the Anthropic-defined `text_editor_20250728` (`str_replace_based_edit_tool`), which Claude is trained on. Other models get the same handler under a JSON schema. Paths are confined to the project root. `create` over a file is refused if the buffer changed since the agent last viewed it (a human may be typing). |
| `status` | agent, mcp | Eval report: errors, warnings, checks, per-part summary. **Appended automatically to every edit result**, so the agent never edits blind. |
| `render` | agent, mcp | 2×2 labeled views (iso/front/top/right, orthographic except iso), edges drawn, axis triad and scale bar, ~1024² (≈1.4k image tokens). Options: part filter, highlight an instance (cutters drawn as ghosts), section plane (a true cross-section via Manifold slicing, drawn filled, with loop bboxes listed as text). |
| `inspect` | agent, mcp | Instance-tree outline (§4.3) for a part, line, or instance ref, with resolved args and bboxes. Folded and capped for tokens. |
| `measure` | agent, mcp | Gap (Manifold `minGap`), overlap volume (intersection `volume()`), and per-axis distances between two parts or instances. |
| `set_params` | agent, mcp | Rewrites param literals by name, using the same code path as the sliders. |
| `export` | agent, mcp | Writes a part to STL in the project dir. |
| `open` | mcp | Focuses a file in the IDE (scad-view's `view`, reborn). |

Eval report shape, which is the agent's main feedback signal and is text-only so models without vision still work:

```
ok · 41 ms (36/41 nodes cached)
parts   case  [0,0,-2.6]..[64,96,15.8]     1 body  18.65 cm³
        clip  [0,-8,-41.62]..[64,32,4]     1 body  31.20 cm³
checks  ✗ case flat on bed: bbox("case")[0][2] = -2.6, want >= 0
        ✓ walls printable
warn    L177 xiao_bay_x assigned after first use (hoisted, OK)
```

Why numbers and images together: in CADSmith (arXiv 2603.26512, 2026), feedback combining kernel metrics (bbox, volume, validity) with 3-view renders cut mean Chamfer distance from 28.37 to 0.74, and dropping the images made the hardest tier 35× worse. P3D-Bench and BenchCAD (arXiv 2606.11152, 2605.10865) found models get the overall shape right but miss exact dimensions, with multi-part assemblies (part count, placement) the weakest case. That is why the design has per-part bboxes in every report, checks with exact dimensions, and `render` on demand.

### 6.2 Loop

- The history is provider-neutral: `{role, blocks: text | image | tool_call | tool_result}`. Adapters translate per request.
- The loop runs until there are no tool calls, a step cap is hit (~30), or the user presses stop (AbortController). Parallel tool calls run and their results return together in one message.
- **Append-only history, all tools declared from the first request.** Claude's preserved-thinking rules reject edited history (enforced by default on accounts created since 2026-08-31), and append-only also keeps the prompt cache warm. Old renders are dropped with **server-side context editing** (`clear_tool_uses_20250919`), never by rewriting history on the client.
- Changes the agent didn't make (the human edited the file, a slider moved) go in as an appended note in the next user turn. The system prompt is never edited mid-session.
- Each agent turn is one undo group in CodeMirror's history, plus a "revert turn" button.

### 6.3 Prompt

The stable, cached prefix is the tool list, then a system prompt with role, workflow, language reference, conventions, and the **project library API, auto-extracted from the AST** (module signatures and doc comments of included files such as `print_lib.scad`). Volatile state lives in messages. Workflow taught:

1. Turn the request into params and `check()`s first (test-first CAD). Ask when a critical dimension is missing.
2. Build in named modules. Declare outputs with `part()`.
3. Read the eval report after every edit. Use `inspect` for numbers. Use `render` only when shape or orientation is the question, because images cost tokens.
4. Iterate until checks pass and the renders look right, then summarize what changed.

House style comes from `print_lib.scad`: `wall_min`, fit clearances, EPS overshoot on cutters, teardrops for horizontal holes.

### 6.4 Providers

- **Claude**: the official `@anthropic-ai/sdk` in the browser, with `baseURL` pointed at the local proxy. Default `claude-opus-5-5`, adaptive thinking (always on for this model), `effort` set explicitly (default `high` in our UI; the model's own default is `medium`), streaming, prompt caching, context editing (beta `context-management-2025-06-27`), and refusal fallback (`fallbacks: "default"`, beta `server-side-fallback-2026-07-01`). A model picker offers other Claude models.
- **Everything else**: the `openai` SDK against any OpenAI-compatible endpoint (OpenAI, OpenRouter, Ollama, LM Studio, vLLM, Gemini's compatible endpoint). Chat Completions `tool` messages are text-only, so the adapter appends render images as a user message right after the tool results. OpenAI's Responses API does accept images in `function_call_output`, if native OpenAI support is ever worth a third adapter.
- Keys live in `~/.config/scad-editor/keys.json` (or `*_API_KEY` env vars) and are read only by the proxy. The browser never sees them.

### 6.5 MCP: driving the IDE from Claude Code

- `/mcp` on the local server uses Streamable HTTP via the official MCP TypeScript SDK. Tool calls are forwarded over Vite's WebSocket to the open IDE tab, which owns the kernel and renderer. With no tab open, calls fail with a clear error.
- Setup: `claude mcp add --transport http scad-editor http://localhost:5173/mcp`
- In this mode Claude Code edits files with its own tools, hot reload picks the changes up, and the MCP tools give it eyes and numbers. Tools re-read the file before answering, so there is no race with the watcher. The server's MCP `instructions` carry the same language reference as the in-app prompt. MCP tool calls are also logged in the IDE's agent panel.
- A `scad-editor` entry in `.claude/launch.json` opens the IDE in the Claude desktop app's Browser pane, next to the chat.
- This replaces the scad-view mod and the render step of the `openscad` skill.

---

## 7. IDE layout

```
┌ files ─┬───────── editor ─────────┬──────── viewport ────────┬─ agent ─┐
│ tree   │ CodeMirror 6             │ three.js, parts colored  │ chat    │
│        │ inline diagnostics       │ click → source           │ tool    │
│        │ hover → evaluated value  │ ghost cutters, section   │ cards   │
├────────┴───────────┬──────────────┴───────────┬──────────────┤ stop    │
│ AST │ instances    │ params (sliders)         │ parts·checks │ revert  │
│ linked trees       │ from Customizer comments │ console/echo │ cost    │
└────────────────────┴──────────────────────────┴──────────────┴─────────┘
```

- Cursor in the editor selects the AST node, which highlights its instances in the viewport. A click in the viewport selects the instance and reveals its line.
- Hovering an instance shows its resolved args and a ghost overlay. Cutters, which are invisible in the result, become visible this way.
- `#` and `%` modifiers render like OpenSCAD's preview.
- Parts can be shown, hidden, isolated, or exported. Clicking a failed check highlights the parts involved.
- **Ask about the selection:** the current selection (instance ref + source span) is attached to the next chat message, so "make this thicker" has a target. Zoo's Text-to-CAD scopes prompts to source ranges the same way.
- The syntax tree can show every node, including expressions (to debug the language itself), and copy as JSON.
- Stretch: pop out the viewport into its own window (BroadcastChannel) for a second monitor.

---

## 8. Stack

| Concern | Choice | Not chosen, and why |
|---|---|---|
| Build + server | Vite + one plugin | Express/Next: no need for a second server |
| UI | Preact + signals | React is heavier; vanilla gets messy once selection syncs across 6 panels |
| Editor | CodeMirror 6: C-like legacy mode for highlighting, `@codemirror/lint` for diagnostics | Monaco is heavy. A Lezer or tree-sitter grammar is unnecessary because our parser already gives the AST |
| Viewport | three.js + OrbitControls, starting from scad-view's viewer (Z-up camera, fit, camera kept across reloads) | — |
| Kernel | `manifold-3d` 3.5.x (Apache-2.0, ~540 KB wasm) | OpenCascade/replicad: B-rep, heavy, slower; only if STEP/fillets needed. JSCAD: slower, less robust booleans |
| Parser + evaluator | Whatever wins the Phase 0 bake-off; fallback is our own TS recursive descent (precise spans, good errors) | Official tree-sitter-openscad grammar (has a prebuilt wasm): gives a CST but no evaluator, so it saves little |
| LLM | `@anthropic-ai/sdk`, `openai` | A unified multi-provider SDK would hide Claude features we use: the text editor tool, context editing, fallbacks |
| MCP | `@modelcontextprotocol/sdk` | Hand-rolled JSON-RPC |
| Tests | vitest | — |
| Export | STL via three.js `STLExporter` | 3MF later (multi-part plates, colors) |

---

## 9. Repo layout

```
scad-editor/
  PLAN.md
  package.json  vite.config.ts  index.html
  server/plugin.ts        fs + watch, key store, LLM proxy (MCP bridge in Phase 4)
  src/lang/               lexer, parser, ast, evaluator, builtins
  src/kernel/             worker, Manifold mapping, cache
  src/ui/                 shell, editor, viewport, trees, params, chat
  src/agent/              tools, loop, providers, prompt
  lib/scad-editor.scad    shim for stock OpenSCAD
  test/                   language tests, corpus test, agent evals
```

---

## 10. Phases

Each phase ends in something usable. Sizes are rough lines of TypeScript.

**Phase 0: spike + engine bake-off (~300 LOC).** Vite app; `manifold-3d` in a worker; three.js viewport; a hard-coded cube-minus-cylinder → mesh → screen. Measure WASM init, boolean time on a ~100k-triangle union, and mesh transfer. Bake-off: run `@moicad/sdk`, `openrscad-engine`, and `openscad-parser` against the corpus and the STL oracles. Score each on pass rate, source spans, access to the instance tree, license, and how hackable it is.
*Exit:* geometry on screen, timings recorded here, and a decision: adopt or fork a candidate, or build Phase 1 from scratch.

**Phase 1: language core (~2.5k LOC from scratch; much less if a candidate is adopted).** Lexer, parser, AST with spans and stable ids, statement-level error recovery; evaluator with the §4.1 semantics; builtins; Manifold mapping with exact faceting; instance tree, diagnostics, `echo`; `part()` and scalar `check()`.
*Exit:* every `hardware/**/*.scad` except the three `text()` tutorials evaluates; the macropad case, lid, and clip match the exported STLs' bbox and volume within 0.1%; a one-param edit on `chair_macropad.scad` re-evaluates in under 100 ms.

**Phase 2: IDE + hot reload (~1.5k LOC).** The layout in §7; hot reload from the editor and from disk; selection sync in all directions; params panel (slider drags rewrite the literal, undoable); parts panel with STL export; `launch.json` entry.
*Exit:* open `chair_macropad.scad`, drag `wall`, and watch it update live; click a key hole and the editor jumps to `choc_switch_cut`; an outside edit to the file shows up without a reload.

**Phase 3: in-app agent, Claude first (~1k LOC).** Tool registry and tools; geometric query functions inside `check()`; eval report on every edit; Claude adapter through the proxy; chat panel with streamed text, tool cards (diffs, render thumbnails), stop, revert turn, and a cost meter.
*Exit:* five scripted tasks on your files finish with their checks passing. Examples: "add M3 heat-set bosses in the lid corners", "move the encoder 5 mm back and keep ≥ 2 mm to the key grid", "fix the bosses so the case sits flat".

**Phase 4: MCP + other providers (~400 LOC).** `/mcp` bridge; OpenAI-compatible adapter.
*Exit:* a Claude Code session edits a file and calls `render` via MCP; a non-Claude model (e.g. a local Ollama model) completes a scripted task. Retire the scad-view mod.

**Phase 5: evals (~500 LOC + task files).** 15–20 tasks, each a starting file, a prompt, and grading `check()`s (some hidden from the agent). They run headless in Node, since the evaluator and Manifold both run there and renders are skipped. Report pass rate, turns, tokens, and $ per model.
*Exit:* a baseline table for at least two models.

**Phase 6: language v2 decision.** Categorize failure traces (placement, orientation, syntax, semantics). Apply the §3 ladder (queries everywhere → stdlib anchors → new language via AST translation) only as far as the data pushes.

**Phase 7: assemblies, parts library and BOM (§4.4). Built 2026-11-04.** In order, each step usable on its own:
1. Outliner with nested part paths (UI only; the instance tree already has the data).
2. `at=` and the Assembled / Print layout / Exploded toggle; export follows print pose.
3. `parts/fasteners.scad` and `parts/magnets.scad` (bodies + cutters), `vitamin()` and its shim.
4. BOM panel: Printed and Bought sections, row → highlight, CSV export.
5. `catalog.csv` join: price, mass, on hand, shortages.
6. Mass, CoG marker, `mass()` / `cog()` in checks.
7. Boards section via the existing `bom()`; `pcb()` as a vitamin; `interference()`.
8. `magnets_attract()`, `fasten()`, and the bearings, motion and power libraries.
*Exit:* zyn_node split into part files plus an assembly file; its BOM lists every screw, magnet and board with totals; Print layout exports the same STLs as today; deleting `chair_macropad/*_export.scad` changes nothing.

---

## 11. Testing

- **Language:** one test file each for the parser (round-trip, error recovery) and evaluator semantics (scoping, `$`-vars, hoisting, comprehensions, `use` vs `include`), written from the OpenSCAD manual.
- **Corpus:** the oracles already in the repo (the exported STLs). If future features outgrow them, add the official OpenSCAD nightly WASM build (`node` flavor, runs headless) as a second oracle. It is GPL, so tests only, never bundled.
- **Agent:** the Phase 5 evals. Each harness change is judged by pass rate and cost per completed task, not by feel.

---

## 12. Risks

| Risk | Mitigation |
|---|---|
| OpenSCAD semantic edge cases (hoisting, `$` scope, `use` visibility) | Semantics table from the manual; corpus and STL oracles |
| Meshes differ from stock OpenSCAD | Exact faceting port; compare volume/bbox, not bytes |
| WASM heap leaks | Generation sweep; heap gauge in the console panel |
| Long evals stall typing | Worker, step budget, coalescing |
| LLM placement errors | Bboxes in every report, `inspect`, `measure`, checks, labeled orthographic renders, then the §3 ladder |
| Any website can call a localhost server | Bind 127.0.0.1; check `Origin`/`Host` on every route (blocks CSRF and DNS rebinding); confine all paths to the project root; keys only server-side |
| Agent damages a file | No shell tool; edits only through the confined editor tool; per-turn undo; git history |
| Scope creep into B-rep CAD | Out of scope. If STEP or fillets become required, add OpenCascade (replicad) as a second backend that consumes the same instance tree |

---

## 13. Out of scope for v1

New language · B-rep/STEP/arbitrary fillets · `text()`, `import()`, BOSL2 · 3MF · AST-level edit tools (add if evals show `str_replace` failing) · multi-agent setups · MCP without an open tab (headless rendering) · hosted/multi-user deployment.

---

## 14. Open questions

1. **Project root:** default to `../cad`, or the whole repo? *(Resolved: one CAD folder, now `../hardware`.)*
2. **Other models:** which come first after Claude: local (Ollama), OpenAI, Gemini?
3. **Printer:** bed size and default material, for built-in checks (bed envelope, minimum wall)?
4. **Saving:** autosave human edits (~1 s idle) or explicit save? Agent edits always write through.
