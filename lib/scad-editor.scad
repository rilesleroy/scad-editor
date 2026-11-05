// Shim so files using scad-editor's extensions still render in stock OpenSCAD:
//   use <scad-editor.scad>
// scad-editor itself ignores this file (part/material/check and the queries are builtins there).
// at = [translate, rotate] places a part (modeled in print pose) in the assembly; stock OpenSCAD shows it assembled
// infill (0..1) only weighs the part in scad-editor
module part(name, color, material, at, infill)
  translate(is_undef(at) ? [0, 0, 0] : at[0]) rotate(is_undef(at) ? [0, 0, 0] : is_undef(at[1]) ? [0, 0, 0] : at[1])
    if (is_undef(color)) children(); else color(color) children();
module material(name) children();
// a bought part (BOM only in scad-editor; board = "x.kicad_pcb" makes it a board; mass = g each): here its body as a
// % ghost: shown in preview, left out of F6 and export (scad-editor draws it solid and never exports it)
module vitamin(id, source, board, mass) %children();
// cut_into(part) cutter(): scad-editor cuts the children from that part; here they are left out
module cut_into(into) {}
module check(label, ok) if (ok == false) echo(str("CHECK FAILED: ", label));
// geometric queries only exist in scad-editor; here checks that use them are skipped
function bbox(name) = undef;
function size(name) = undef;
function volume(name) = undef;
function bodies(name) = undef;
function gap(a, b) = undef;
function overlap(a, b) = undef;
// [] (not undef, which never == []) so the usual check("…", interference() == []) passes rather than fails
function interference(a, b) = [];
function mass(name) = undef;
function cog(name) = undef;
function magnets_attract(a, b) = undef;
