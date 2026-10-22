// pcb.scad: KiCad boards as geometry, for designing enclosures around them.
// use <../lib/pcb.scad> (path relative to the design). Needs scad-editor: the pcb_* functions read
// the .kicad_pcb file (path relative to the design) and are not in stock OpenSCAD.
//
// Coordinates: the board's outline starts at [0, 0] (X right, Y up, as seen from the top), its
// bottom face is z = 0 and its top face z = thickness. Top-side parts stand on the top face,
// bottom-side parts hang below z = 0.
//
//   pcb(file)                   board + parts, coloured, for a reference ghost (% pcb(file))
//   pcb_board(file)             the bare board, drilled
//   pcb_components(file)        a box per part (courtyard × height), placed and rotated, each a pcb_part(ref, watts)
//   pcb_edge_cutouts(file)      volumes that cut openings for parts at the board edge (connectors)
//   pcb_mount_holes(file)       function: [[x, y, d], …] of holes of at least min_d (mounting holes)
//   pcb_size(file), pcb_thickness(file), pcb_tallest(file)
//
// heights: [[ref, mm], …] overrides the part heights read from the board (a "Height" field on the
// footprint) or guessed from the footprint's name.

function pcb_size(file) = pcb_info(file)[0];
function pcb_thickness(file) = pcb_info(file)[1];
function pcb_mount_holes(file, min_d = 2.5) = pcb_holes(file, min_d);
// height of the tallest part on a side ("top" or "bottom")
function pcb_tallest(file, side = "top", heights = []) =
  max(concat([0], [for (c = pcb_components(file, heights)) if (c[2] == side) c[7]]));

module pcb_outline(file) {
  o = pcb_outline(file);
  polygon(o[0], o[1]);
}

module pcb_board(file, holes = true) {
  t = pcb_thickness(file);
  difference() {
    linear_extrude(t) pcb_outline(file);
    if (holes) for (h = pcb_holes(file)) translate([h[0], h[1], -1]) cylinder(d = h[2], h = t + 2, $fn = 24);
  }
}

module pcb_components(file, heights = [], side = "both") {
  t = pcb_thickness(file);
  for (c = pcb_components(file, heights)) if (c[7] > 0 && (side == "both" || side == c[2])) {
    // c: [ref, footprint, side, at, rot, centre, size, height, bbox, value, watts]
    pcb_part(c[0], c[10])
      translate([c[3][0], c[3][1], c[2] == "top" ? t : -c[7]])
        rotate(c[4])
          translate([c[5][0] - c[6][0] / 2, c[5][1] - c[6][1] / 2, 0])
            cube([c[6][0], c[6][1], c[7]]);
  }
}

// One board part (by reference). The editor finds parts by this call: selecting U1 in the PCB view
// selects it in 3D, and its watts (the footprint's "Power" field) seed the thermal simulation.
module pcb_part(ref, watts = 0) children();

module pcb(file, heights = []) {
  color("#2f6b3a") pcb_board(file);
  color("#3a3d42") pcb_components(file, heights);
}

// Openings for top-side parts within `near` of the board edge (USB, jacks, headers): a box over the
// part's footprint, `margin` larger all round, running `depth` outward through the wall.
module pcb_edge_cutouts(file, depth = 10, margin = 0.5, near = 1.5, heights = []) {
  s = pcb_size(file);
  t = pcb_thickness(file);
  for (c = pcb_components(file, heights)) if (c[2] == "top" && c[7] > 0) {
    b = c[8];
    h = c[7] + 2 * margin;
    wy = b[1][1] - b[0][1] + 2 * margin;
    wx = b[1][0] - b[0][0] + 2 * margin;
    if (b[0][0] < near) translate([b[0][0] - depth, b[0][1] - margin, t - margin]) cube([depth + margin, wy, h]);
    if (b[1][0] > s[0] - near) translate([b[1][0] - margin, b[0][1] - margin, t - margin]) cube([depth + margin, wy, h]);
    if (b[0][1] < near) translate([b[0][0] - margin, b[0][1] - depth, t - margin]) cube([wx, depth + margin, h]);
    if (b[1][1] > s[1] - near) translate([b[0][0] - margin, b[1][1] - margin, t - margin]) cube([wx, depth + margin, h]);
  }
}
