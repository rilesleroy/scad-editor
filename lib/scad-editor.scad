// Shim so files using scad-editor's extensions still render in stock OpenSCAD:
//   use <scad-editor.scad>
// scad-editor itself ignores this file (part/material/check and the queries are builtins there).
module part(name, color, material) if (is_undef(color)) children(); else color(color) children();
module material(name) children();
module check(label, ok) if (ok == false) echo(str("CHECK FAILED: ", label));
// geometric queries only exist in scad-editor; here checks that use them are skipped
function bbox(name) = undef;
function size(name) = undef;
function volume(name) = undef;
function bodies(name) = undef;
function gap(a, b) = undef;
function overlap(a, b) = undef;
