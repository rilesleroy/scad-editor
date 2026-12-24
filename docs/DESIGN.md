# ZCAD design

A chat-first robot CAD program in Odin. One AST describes solids, materials, joints, circuit boards and circuits.
The chat edits that AST through typed tools. Everything on screen is an immediate-mode UI drawn with WebGPU.

## Rules

- Odin, WGSL and the smallest possible JavaScript host shim. No TypeScript. No OpenSCAD or KiCad.
- No comments in code (`.odin`, `.wgsl`, `.js`, `.html`, `.sh`, `.yml`). Names carry the meaning. `scripts/gates.sh` enforces it.
- Millimetres, degrees in the language, radians inside packages, z up, right handed.
- Data oriented: flat arrays and indices. No per-node heap objects. Allocators are passed or come from `context`.
- Never crash on user input. Bad input becomes a `core.Diag`.
- Packages import only what the table allows.

| Package | Job | May import |
|---|---|---|
| `src/core` | shared types, schema | core library |
| `src/lang` | parse, print, evaluate to `Scene` | core |
| `src/sdf` | tape evaluation, meshing, queries, STL/3MF | core |
| `src/ecad` | footprints, board geometry, DRC/ERC, Gerber, BOM, simulation | core, sdf |
| `src/zcad` | binary project file | core |
| `src/tools` | tool registry, undo, MCP | core, lang, sdf, ecad, zcad |
| `src/brain` | prompt to tool calls | core, tools |
| `src/gfx` | WebGPU renderer, fonts, glass, glow | core, vendor:wgpu |
| `src/ui` | immediate-mode widgets and springs | core |
| `src/platform` | windows, input, audio, HTTP per OS | core, gfx |
| `src/app` | chat, viewers, AST explorer | everything |

Import through the collection: `import "z:core"`, built with `-collection:z=src`.

## Language

One grammar for everything: `kind [name] [(args)] [{ children }]`. Args are positional in schema order or `key=value`.
Whitespace separates statements; `;` is optional whitespace. `src/core/schema.odin` is the only list of kinds and fields.

```
param wall(2.4, min=1, max=6, step=0.1)
let inner(80 - 2*wall)
material shell_mat(pla_black, rough=0.6)

def boss(){ param r(3) subtract { cylinder(r=r, h=10) cylinder(r=1.25, h=12) } }

part case(mat=shell_mat) {
  subtract(k=0.4) {
    box([80, 40, 20], r=3)
    box([inner, 40 - 2*wall, 20], at=[0, 0, wall])
  }
  grid(n=[2, 2, 1], step=[68, 28, 0]) { use boss(r=3.5) }
}

part arm(mat=alu_6061, at=[0, 0, 20]) { capsule(a=[0,0,0], b=[60,0,0], r=6) }
joint shoulder(revolute, a=case, b=arm, axis=[0,0,1], at=[0,0,20], min=-90, max=90, value=30)

board main([60, 30], r=2, at=[0, 0, 4]) {
  comp U1("qfn32", value="RP2040", at=[10, 0])
  comp R1("0402", value=10k, type=r, at=[-8, 4], rot=90)
  net V33([U1.1, R1.1], w=0.3)
  trace(V33, [[-8, 4.5], [0, 4.5], [7.5, 1.75]], w=0.3, layer=top)
  via(GND, at=[2, 2])
  zone(GND, layer=bottom)
  hole(3.2, at=[-26, -11])
}

check fits(gap(case, main) > 0.3)
```

- Numbers accept engineering suffixes `p n u m k M G` directly after digits: `4.7u`, `10k`.
- `rot` takes a number (about z) or `[x, y, z]`, applied x then y then z. `at` takes 2 or 3 values.
- `scale`, then `rot`, then `at`. Universal fields work on every geometry kind.
- Expressions: `+ - * / % ^`, comparisons, `&& || !`, `cond ? a : b`, `v[i]`, `v.x`, vectors, and
  `sin cos tan asin acos atan2 sqrt abs min max floor ceil round clamp lerp len pi` (degrees).
- Query calls allowed only in `check`: `gap overlap volume mass size_x size_y size_z area drc_errors voltage`.
- A `.Pin` expression is `Ident.Ident` or `Ident.Number`: `U1.1`, `J1.GND`. `str` is the component and `a` is a `.Str` holding the pin.
- Primitives are centred on the origin. A 2D shape outside `extrude`, `revolve` or `board` is an error.
- Geometry outside a `part` goes to an implicit part named `model`. Children of a part are a union.
- `subtract` is first child minus the rest. `k` is the blend radius.
- Free text belongs in the `note` field so it survives in the tree. The language has no comment syntax.

## Tape

A `Tape` is straight-line code over point registers and distance registers, produced by `lang` and `ecad`, consumed by `sdf`.
Point register 0 is the input point. The result is in distance register `instrs[len-1].out`.

| Op | Inputs | Params |
|---|---|---|
| Point_Rigid | a: point | 12 floats: inverse rotation row major (9), then translation applied after rotation (3): `q = R*p + t` |
| Point_Scale | a: point | 1/s |
| Point_Extrude | a: point | twist rad per mm, half height, top scale |
| Point_Revolve | a: point | radial offset; `q = (length(p.xy) - d, p.z, atan2)` |
| Point_Twist | a: point | rad per mm |
| Point_Mirror | a: point | unit normal (3): reflect to the positive side |
| Box | a: point | half x, half y, half z, radius |
| Sphere | a | r |
| Ellipsoid | a | half axes (3) |
| Cylinder | a | r, half height, edge radius |
| Cone | a | r1, r2, half height |
| Capsule | a | a (3), b (3), r |
| Torus | a | r1, r2 |
| Prism | a | inscribed radius, half height; `count` sides |
| Wedge | a | half sizes (3); solid where z/hz <= -x/hx |
| Plane | a | unit normal (3), d |
| Rect2 | a | half x, half y, radius |
| Circle2 | a | r |
| Polygon2 | a | radius, then x,y pairs; `count` points |
| Slot2 | a | half length, half width |
| Star2 | a | r1, r2; `count` points |
| Extrude_Cap | a: distance, b: point (before Point_Extrude) | half height |
| Union Subtract Intersect | a, b: distances | k |
| Offset | a: distance | r (subtracts r) |
| Shell | a: distance | thickness, inward: `max(d, -(d + t))` |
| Rescale | a: distance | s (multiplies) |

Smooth operators are the quadratic polynomial from Inigo Quilez, normalised so `k` is the blend thickness.
`material` and `node` on primitive instructions label the surface. Union takes the nearer child's label; subtract keeps the
label of whichever operand forms the surface. Every op must keep the field a lower bound on true distance;
`lipschitz` records the largest gradient when twist or taper breaks that.

## Meshing

Sparse 8x8x8 bricks, hash indexed, following the reference SDF engine document with one deliberate change: a brick keeps
the sign of each corner and the exact crossings and vertices on its surface, not an int8 distance and an 8-bit material.
Rounded distances would move walls and blunt edges. Octree descent evaluates the tape at a cell centre and drops branches that cannot matter inside the
cell (distance bound), so each brick runs a short pruned tape. Surface cells get a dual-contouring vertex so CAD edges stay
sharp. Edits remesh only bricks whose pruned tape changed.

A mesh never holds more than `max_triangles` (500,000 when it is 0; exports pass 4,000,000):

- When the first mesh passes the cap, the cell grows by the square root of two until the mesh fits, and `stats.capped` is set.
- When walls are thinner than the cell, up to three finer levels are tried. A finer mesh that passes the cap is dropped, the
  coarser one is kept and `stats.capped` is set. `no_refine` turns these finer levels off.
- When only scraps or nothing would be left of a part that has volume, the part is swollen by about one cell, meshed, and
  every vertex is moved back onto the true walls. `stats.sheet` and `stats.capped` are set, with `no_refine` too. Such a mesh
  is for showing: slots narrower than about two cells are filled in.

Never weigh a capped mesh with `mass_props`. `mesher_props` and `measure` integrate the tape itself along rays when the mesh
is capped and use the mesh otherwise. `gap` and `overlap` only read tapes.

## Package APIs

```odin
package lang
parse        :: proc(d: ^core.Document, src: string, diags: ^[dynamic]core.Diag) -> bool
parse_into   :: proc(d: ^core.Document, parent: core.Node_Id, src: string, diags: ^[dynamic]core.Diag) -> (first: core.Node_Id, ok: bool)
parse_expr   :: proc(d: ^core.Document, src: string) -> (core.Expr_Id, bool)
print        :: proc(d: ^core.Document, allocator := context.allocator) -> string
print_node   :: proc(d: ^core.Document, id: core.Node_Id, allocator := context.allocator) -> string
print_expr   :: proc(d: ^core.Document, e: core.Expr_Id, allocator := context.allocator) -> string
evaluate     :: proc(d: ^core.Document, allocator := context.allocator) -> ^core.Scene
scene_free   :: proc(s: ^core.Scene)
eval_number  :: proc(d: ^core.Document, e: core.Expr_Id) -> (f64, bool)

package sdf
eval         :: proc(t: ^core.Tape, p: core.Vec3) -> f32
eval_label   :: proc(t: ^core.Tape, p: core.Vec3) -> (d: f32, material: core.Material_Id, node: core.Node_Id)
eval_grid    :: proc(t: ^core.Tape, origin: core.Vec3, step: f32, n: [3]int, out: []f32)
eval_points  :: proc(t: ^core.Tape, points: []core.Vec3, out: []f32)
normal       :: proc(t: ^core.Tape, p: core.Vec3) -> core.Vec3
Settings     :: struct { cell: f32, max_cells: int, threads: int, max_triangles: int, no_refine: bool }
Mesh_Stats   :: struct { ..., vertices, triangles, thin, inward, refined: int, cell: f32, capped, sheet: bool }
Mesher       :: struct { ..., stats: Mesh_Stats }
mesher_init  :: proc(m: ^Mesher, allocator := context.allocator)
mesher_free  :: proc(m: ^Mesher)
mesh_begin   :: proc(m: ^Mesher, t: ^core.Tape, s: Settings)
mesh_step    :: proc(m: ^Mesher, budget_ms: f64) -> (done: bool)
mesh_result  :: proc(m: ^Mesher) -> ^core.Mesh
mesh_now     :: proc(t: ^core.Tape, s: Settings, allocator := context.allocator) -> core.Mesh
auto_cell    :: proc(b: core.Aabb, target := 96) -> f32
raycast      :: proc(t: ^core.Tape, origin, dir: core.Vec3, tmax: f32) -> (hit: bool, dist: f32)
mass_props   :: proc(m: ^core.Mesh, density: f32) -> core.Mass_Props
mesher_props :: proc(m: ^Mesher, density: f32) -> core.Mass_Props
measure      :: proc(t: ^core.Tape, s: Settings, density: f32) -> (r: core.Mass_Props, bounds: core.Aabb)
gap          :: proc(a, b: ^core.Tape, ma, mb: core.Mat4) -> f32
overlap      :: proc(a, b: ^core.Tape, ma, mb: core.Mat4) -> f64
write_stl    :: proc(m: ^core.Mesh, allocator := context.allocator) -> []u8
write_3mf    :: proc(parts: []Export_Part, allocator := context.allocator) -> []u8
Export_Part  :: struct { name: string, mesh: ^core.Mesh, xform: core.Mat4, color: core.Vec3 }

package ecad
resolve      :: proc(s: ^core.Scene)
board_mesh   :: proc(b: ^core.Board_Out, highlight_net: int, allocator := context.allocator) -> core.Mesh
comp_tape    :: proc(c: ^core.Comp_Out, allocator := context.allocator) -> core.Tape
comp_xform   :: proc(b: ^core.Board_Out, c: ^core.Comp_Out) -> core.Mat4
Violation    :: struct { rule: string, message: string, at: core.Vec2, layer: int, node_a, node_b: core.Node_Id }
drc          :: proc(b: ^core.Board_Out, allocator := context.allocator) -> []Violation
erc          :: proc(b: ^core.Board_Out, allocator := context.allocator) -> []Violation
ratsnest     :: proc(b: ^core.Board_Out, allocator := context.allocator) -> [][2]core.Vec2
bom_csv      :: proc(s: ^core.Scene, allocator := context.allocator) -> string
gerber       :: proc(b: ^core.Board_Out, layer: string, allocator := context.allocator) -> string
drill        :: proc(b: ^core.Board_Out, allocator := context.allocator) -> string
Sim_Result   :: struct { ok: bool, error: string, names: []string, time: []f64, values: [][]f64 }
simulate_dc  :: proc(b: ^core.Board_Out, allocator := context.allocator) -> Sim_Result
simulate_tran:: proc(b: ^core.Board_Out, stop, step: f64, allocator := context.allocator) -> Sim_Result
footprint_names :: proc() -> []string

package zcad
Project      :: struct { doc: core.Document, meshes: [dynamic]Cached_Mesh, chat: [dynamic]Chat_Line, camera: core.Camera, name: string, backing: []u8 }
Cached_Mesh  :: struct { hash: u64, mesh: core.Mesh }
Chat_Line    :: struct { from_user: bool, text: string }
encode       :: proc(p: ^Project, allocator := context.allocator) -> []u8
decode       :: proc(data: []u8, allocator := context.allocator) -> (Project, Error)

package tools
registry     :: proc() -> []core.Tool
find         :: proc(name: string) -> (^core.Tool, bool)
call         :: proc(s: ^core.Session, name: string, args: []core.Arg) -> core.Tool_Result
call_json    :: proc(s: ^core.Session, name: string, json_args: string) -> core.Tool_Result
session_init :: proc(s: ^core.Session)
session_free :: proc(s: ^core.Session)
refresh      :: proc(s: ^core.Session)
undo, redo   :: proc(s: ^core.Session) -> bool
schema_json  :: proc(allocator := context.allocator) -> string
mcp_handle   :: proc(s: ^core.Session, line: string, allocator := context.allocator) -> (reply: string, has_reply: bool)

package brain
Brain        :: struct { ... }
Phase        :: enum { Idle, Routing, Filling, Asking_Jev, Asking_Llm, Need_Choice, Done, Failed }
Step         :: struct { tool: string, args: []core.Arg, result: core.Tool_Result, confidence: f32, source: Source }
init         :: proc(b: ^Brain, host: ^core.Host)
submit       :: proc(b: ^Brain, s: ^core.Session, prompt: string)
tick         :: proc(b: ^Brain, s: ^core.Session) -> (changed: bool)
status       :: proc(b: ^Brain) -> (Phase, string)
steps        :: proc(b: ^Brain) -> []Step
choices      :: proc(b: ^Brain) -> []string
choose       :: proc(b: ^Brain, s: ^core.Session, index: int)

package gfx
Renderer     :: struct { ... }
init         :: proc(r: ^Renderer, instance: wgpu.Instance, surface: wgpu.Surface, size: [2]int, ready: proc(r: ^Renderer))
init_headless:: proc(r: ^Renderer, size: [2]int) -> bool
resize       :: proc(r: ^Renderer, size: [2]int)
mesh_put     :: proc(r: ^Renderer, id: u64, m: ^core.Mesh)
mesh_drop    :: proc(r: ^Renderer, id: u64)
materials_put:: proc(r: ^Renderer, m: []core.Material)
frame        :: proc(r: ^Renderer, list: ^core.Draw_List)
capture      :: proc(r: ^Renderer, allocator := context.allocator) -> []u8
font         :: proc(id: core.Font_Id) -> ^core.Font
view_matrix, proj_matrix :: camera helpers shared with picking

package ui
Ctx          :: struct { ... }
init         :: proc(c: ^Ctx, fonts: [core.Font_Id]^core.Font)
begin        :: proc(c: ^Ctx, input: ^core.Input)
end          :: proc(c: ^Ctx) -> ^core.Draw_List
animating    :: proc(c: ^Ctx) -> bool
```

`ecad.resolve` fills pads, footprint bounds and net indices after `lang.evaluate`, which leaves `Comp_Out` with its raw
fields, `pads` empty and trace/via/zone `net` set by name lookup.
It also appends each component to `Scene.parts` with `kind = .Component`.

## Draw list

Logical points, origin top left. Rects, clips and `Viewport.rect` are x, y, w, h. `clips[0]` is the whole window.
`Draw_List.pointer` is the pointer position, off screen when there is none.

| Kind | Fields |
|---|---|
| Rect | `color` fill. `border > 0`: `color2` is the border colour, drawn inside the rect. `border == 0` and `color2.a > 0`: vertical gradient from `color` to `color2`. `softness` is edge blur |
| Ring | `rect` bounds, `border` thickness, `color` stroke, `uv.x` start and `uv.y` sweep in radians, clockwise from +x; sweep 0 is a full ring |
| Segment | `rect` = ax, ay, bx, by. `border` width, round caps, gradient `color` to `color2`, both always set |
| Bezier | `rect` = p0, p3. `uv` = p1, p2. Otherwise as Segment |
| Glyph | `rect` quad, `uv` copied from `Glyph.uv`, `color` text colour |
| Glass | `rect`, `radius`, `press` 0..1, `color` tint, `uv.x` opacity 0..1 scaling refraction, blur, rim and shadow together; prims sharing a non-zero `merge` fuse |

`glow.a > 0` with `glow_radius > 0` draws an outer glow on any kind.
Font metrics are in em. `ascent` and `descent` are positive. `Glyph.offset` runs from the pen on the baseline to the quad's
top left, y down. `glyphs[r - first]` is rune `r`; a zero-advance entry is missing and falls back to `?`.

## Input

- `wheel` is in points; positive y scrolls towards the end of the content, as in browsers. SDL reports the opposite sign.
- `pinch` is the relative magnification change this frame: 0 is none, 0.1 is ten percent larger.
- `safe` is left, top, right, bottom insets in points.
- `keys_pressed` includes operating system key repeats.
- `touches` lists fingers currently down. The first finger also drives `mouse` and `Left`; when a second finger lands `Left` is
  released, so a pinch never drags. `is_touch` stays true until a real mouse moves.
- `mouse` is `{-1e6, -1e6}` when no pointer is present.

## Look

- Background `#010101`, white text, `#565654` hairlines, `#B0B0A9` secondary text. `#DFF140` marks only the active or
  primary thing. `#FF3535` marks errors. Colours come from `core.DARK`.
- Content surfaces are flat, square, hairline separated, with two-digit section numbers and uppercase 12 px labels.
- Controls that float over the model (chat bar, tool palette, popovers) are glass: a squircle bezel profile
  `y = (1-(1-x)^4)^(1/4)`, Snell refraction with n = 1.5, blurred backdrop, rim highlight, adaptive tint and shadow.
  Nearby glass merges with a smooth minimum. No glass on glass.
- Motion is critically damped and settles in about 200 ms without overshoot. Reduced motion snaps.
- The model fills the window. A command bar floats at the bottom and grows into the thread. Panels appear when needed.
- Views: 3D, PCB, AST. The AST view has three tabs: Graph, Outline, Exploded.
