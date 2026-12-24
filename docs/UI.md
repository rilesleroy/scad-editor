# ui

Immediate-mode widgets in `src/ui`. Input is `core.Input`, output is `core.Draw_List`. No GPU, no globals.
`cmd/ui_gallery` renders every widget headlessly (`ui_gallery <folder> [shot]`) and measures speed (`ui_gallery bench`).

## Frame

```odin
c: ui.Ctx
ui.init(&c, {.Regular = gfx.font(.Regular), .Medium = gfx.font(.Medium), .Mono = gfx.font(.Mono)})
ui.set_host(&c, host)

frame :: proc(input: ^core.Input) -> ^core.Draw_List {
	ui.begin(&c, input)
	view := ui.viewport(&c, "model", {id = 1, camera = camera, items = items})
	if ui.capsule(&c, {at = ui.at_bottom(20)}) {
		if ui.button(&c, "Export", .Primary, .Export) { export() }
	}
	return ui.end(&c)
}
wants_frame :: proc() -> bool { return ui.animating(&c) }
```

- The returned list is valid until the next `end`. Keep drawing while `animating` is true. `wake_after` gives the seconds
  until the next needed frame if you want to sleep through toast and tooltip timers.
- The root is a column that fills the window. Widgets answer with this frame's input tested against last frame's layout.
- Text, cell and plot data passed in is copied. Not copied, so must live until the list is drawn: `Viewport.items`.
- Do not copy `Ctx` after `init`.

| Setting or query | Meaning |
|---|---|
| `c.reduced_motion`, `c.reduced_transparency` | snap everything; ask gfx for opaque glass |
| `c.callbacks` | `clipboard_get`, `clipboard_set`, `text_input(on, rect)`, `keyboard_rect() -> Vec4` for the on-screen keyboard |
| `c.theme`, `c.metrics` | colours and control sizes; metrics switch to 44 pt when `is_touch` |
| `c.cursor` | pointer shape for the platform: Arrow Hand Text Resize_X Grab Forbidden |
| `wants_mouse(c)`, `wants_keyboard(c)` | true when ui owns the pointer or a text field has focus; gate app shortcuts on the second |
| `key_pressed(c, key, mods)`, `command_pressed(c, key, shift)` | consume a shortcut, the second for Ctrl or Cmd |
| `last(c) -> Signal`, `last_rect(c)`, `c.last_id` | the widget just built |
| `committed(c) -> bool` | the last edit just finished (drag released, Enter, blur). Read it right after the widget; use it for undo steps |
| `set_focus(c, id)`, `focus_last(c)` | move focus |
| `snap_layout(c)` | skip layout motion this frame, for example while dragging a splitter |
| `c.total_collisions` | duplicate ids seen, also logged in debug builds |

## Ids

A widget's id is its key or label hashed with the enclosing container's id. Containers and labels without a key use the call site,
so inserting something before them does not disturb them. In loops wrap each item: `if ui.scope(c, i) { ... }`, or
`push_id(c, key)` and `pop_id(c)`. `"Export##2"` shows `Export` with a different id. An item that keeps its key glides when it is reordered.

## Layout

```odin
Style :: struct { w, h: Size, pad: Vec4, gap, line_gap: f32, align: Align, justify: Justify, wrap: bool,
                  bg, line: Color, border, radius: f32, glow: Color, glow_radius, fade: f32, flags: Flags, at: Attach }
px(v)  fit(min, max)  grow(weight, min, max)  pct(0..100, min, max)  FILL
all(v)  xy(x, y)                      padding is left, top, right, bottom
Align   Start Center End Stretch      cross axis
Justify Start Center End Between      main axis
at_window(anchor, offset)  at_parent(anchor, offset)  at_id(id, gap)
at_bottom(m)  at_top(m)  at_left(m)  at_right(m)      inside the safe area and above the keyboard

row column stack     (c, Style{}, key = "") -> bool    scoped: if ui.row(c, {gap = 8}) { ... }
row_begin column_begin stack_begin ... end_container
panel                (c, Style{}, key) -> bool         flat, hairline, blocks the pointer
glass                (c, Style{}, dir, key) -> bool    liquid glass; glass inside glass is drawn flat
capsule              (c, Style{}, key) -> bool         glass row with full radius
scroll               (c, key, Style, follow = false, horizontal = false) -> bool
lazy_begin(c, key) -> visible, lazy_end(c)             skip building an off-screen item, keeps its height
spacer(c, size = FILL)  separator(c)  inset(c)  box_size(c)  local_mouse(c)
```

Scoped containers may not appear in `&&` or `||`; the compiler rejects it. Nest the `if`.
Positions and sizes animate from the previous frame, new items fade in, removed items fade out. Flags `.Snap`, `.No_Enter`,
`.No_Exit` opt out, `.Snap_Children` for direct children. `follow` keeps a thread pinned to its end.

## Widgets

```odin
label(c, text, kind = .Body, col, w, align, tabular, key)      Body Strong Muted Small Label Mono Title Display
paragraph(c, text, kind, col, w, key)                          wraps
heading(c, number, title)                                      01 TITLE with a hairline
button(c, text, kind = .Flat, icon, w, disabled, on) -> bool   Flat Primary Glass Ghost Danger
button_signal(...) -> Signal
icon_button(c, key, icon, kind = .Ghost, on, tip, disabled) -> bool
toggle(c, text, &bool, w, disabled) -> bool
checkbox(c, text, &bool, w, disabled) -> bool
tabs(c, key, &int, names, w, icons) -> bool
slider(c, text, &value, lo, hi, step = 0, unit, w, disabled) -> bool      any numeric type
number(c, text, &value, step, lo, hi, unit, w, disabled) -> bool          lo == hi means unbounded
vec3(c, key, &[3]T, step, lo, hi, unit, w) -> bool
dropdown(c, key, &int, options, w, disabled) -> bool
swatch(c, name, color, selected, metal, rough) -> bool
text_field(c, key, ^Text, placeholder, w, icon, secret, disabled) -> Edit_Result
text_area(c, key, ^Text, placeholder, opt = AREA, disabled) -> Edit_Result
property(c, name) -> bool                                      scoped: name on the left, your widgets on the right
chat_row(c, key: int, from_user, text, pending, name)
log_row(c, key: int, tag, text, severity)
progress(c, fraction, w)                                       negative means unknown
meter(c, text, v, lo, hi, warn, unit, w)
sparkline(c, values, w, h, col)
plot(c, key, []Series, x_from, x_to, unit, x_unit, h, w)
voice_button(c, key, level, listening, disabled) -> bool
key_hint(c, "Ctrl K")   icon_label(c, icon, col, size)   tooltip(c, text) for the last widget
menu_item(c, text, icon, hint, selected, disabled) -> bool
popover(c, key, &open, anchor = last widget, Style) -> bool    scoped; closes on Escape or an outside press
modal(c, key, &open, title, width, dismiss) -> bool            scoped; traps focus
toast(c, text, severity, action) -> id                        toast_acted(c, id) once its button is pressed, toast_dismiss(c, id)
```

- Slider: drag anywhere, Shift for a tenth of the speed, click the value or double-click to type, arrows step, Shift+arrows step ten,
  Home and End. Number: drag sideways, click to type. Enter or Tab keeps a typed value, Escape drops it.
- `Text` is owned by you and holds the text, caret and undo history. The zero value works. `text_string`, `text_set`, `text_clear`,
  `text_insert`, `text_select_all`, `text_free`.
- `Edit_Result { changed, submitted, cancelled, focused }`. `Area_Options { min_lines, max_lines, submit_on_enter, bare, mono, w }`;
  `bare` drops the frame for use inside glass. With `submit_on_enter`, Shift+Enter makes a new line.

## Long lists

```odin
l := ui.list_begin(c, "parts", count, row_height, style, follow)
for i in ui.list_next(c, &l) {
	ui.row_item_begin(c, l.row, selected == i); ui.label(c, name[i]); ui.row_item_end(c)
}
ui.list_end(c, &l)

t := ui.table_begin(c, "bom", columns, count, style)
for i in ui.table_next(c, &t) { if ui.table_row(c, &t, {ref, name}, selected == i).clicked { ... } }
ui.table_end(c, &t)

ui.tree_row(c, key, Tree_Item{name, detail, icon, depth, branch, selected, tint, hidden, locked}, &expanded) -> Tree_Signal
```

Only visible rows are built. `list_reveal(c, &l, index)` scrolls to a row. `Column { title, w, fixed, align, mono }`, `w` is a weight unless `fixed`.
`Tree_Item.hidden` and `.locked` are `^bool`; when set the row shows eye and lock buttons and reports `changed`. `toggled` reports the branch arrow.

## Viewport and drawing

```odin
viewport(c, key, core.Viewport, Style) -> View
View { id, rect, hovered, held, clicked, double_clicked, context_menu, gesture, mouse, orbit, pan, zoom }
```

`orbit` is the left drag or one finger, `pan` is the right, middle or Shift drag or two fingers, both in points this frame. `zoom` multiplies: 1 is none,
above 1 is closer, so `distance /= view.zoom`. `mouse` is local to the slot. `clicked` never fires after a drag. The rect is filled in for you.

`canvas_begin(c, key, Style) -> Signal` and `canvas_end(c)` open a clipped drawing area. These work inside any container, in its local points:
`draw_rect draw_outline draw_gradient draw_shadow draw_glow draw_line draw_line_gradient draw_polyline draw_curve draw_link draw_ring draw_disc
draw_text draw_text_in draw_icon`. `draw_link` is the S-curve between graph nodes. A container paints its own drawing under its children.

Icons: Mic Send Plus Minus Eye Eye_Off Lock Unlock Cube Board Graph Tree Explode Undo Redo Export Play Stop Search Close Chevron_Right Chevron_Down
Warning Check Menu Settings Folder Ruler Section Target Joint Chip Chat Copy Trash.

## Motion

`spring(c, key, target, omega = OMEGA) -> value` animates an `f32`, `Vec2`, `Vec4` or `Color` by key: use it for cameras and highlights.
`Spring(T)` with `spring_step(&s, dt, omega) -> moving` is the free-standing version, exact at any frame rate, never overshoots,
within 1% after 200 ms. `ease(t)` is cubic-bezier(.215, .62, .34, 1).

## Glass

Glass goes to the Glass layer and what sits on it to Overlay. Glass boxes closer than 14 points share a merge id. A popover over other glass
is drawn as a solid panel, because Overlay text below it could not be covered. Modals are always solid.
