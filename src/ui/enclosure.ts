// Click a KiCad board in the file tree: open its enclosure, or make one. The template is a
// starting point: a box around the board with standoffs at the mounting holes, openings for
// connectors at the board edge, a lid, a fit check, and the board itself as a reference ghost.
export { default as PCB_LIB } from '../../lib/pcb.scad?raw'

export const LIB = 'lib/pcb.scad'

export function enclosurePath(board: string) {
  return board.replace(/\.kicad_pcb$/i, '_enclosure.scad')
}

export function enclosureSource(board: string) {
  const dir = board.includes('/') ? board.slice(0, board.lastIndexOf('/')) : ''
  const up = dir ? '../'.repeat(dir.split('/').length) : ''
  const file = board.split('/').pop()!
  const name = file.replace(/\.kicad_pcb$/i, '')
  return `// ${name} enclosure, built around ${file}
// Edit the board in KiCad and this updates. Parameters are in the Customizer.
use <${up}${LIB}>
use <scad-editor.scad>

/* [Board] */
board = "${file}";
// part heights the board doesn't give, e.g. [["J1", 3.5]]
heights = [];

/* [Enclosure] */
wall = 2;          // [1.2:0.2:4]
floor_t = 2;       // [1:0.2:4]
lid_t = 2;         // [1:0.2:4]
clearance = 1;     // [0.3:0.1:3] gap around the board
standoff_h = 4;    // [2:0.5:12] board bottom above the floor
top_gap = 2;       // [0.5:0.5:10] space above the tallest part
screw_d = 2.5;     // [1.5:0.1:4] pilot hole for self-tapping screws
show_board = true;

size = pcb_size(board);
t = pcb_thickness(board);
under = pcb_tallest(board, "bottom", heights);
inner = [size[0] + 2 * clearance, size[1] + 2 * clearance,
         standoff_h + t + pcb_tallest(board, "top", heights) + top_gap];
outer = [inner[0] + 2 * wall, inner[1] + 2 * wall, floor_t + inner[2]];

// board coordinates (outline from [0, 0], bottom face z = 0) to enclosure coordinates
module on_board() translate([wall + clearance, wall + clearance, floor_t + standoff_h]) children();

part("case") difference() {
  union() {
    difference() {
      cube(outer);
      translate([wall, wall, floor_t]) cube([inner[0], inner[1], inner[2] + 1]);
    }
    // standoffs under the mounting holes
    on_board() for (h = pcb_mount_holes(board))
      translate([h[0], h[1], -standoff_h]) cylinder(d = h[2] + 3.5, h = standoff_h, $fn = 32);
  }
  on_board() {
    for (h = pcb_mount_holes(board)) translate([h[0], h[1], -standoff_h - 0.01]) cylinder(d = screw_d, h = standoff_h + 1, $fn = 24);
    pcb_edge_cutouts(board, depth = wall + clearance + 2, heights = heights);
  }
}

// lid with a lip that keys into the case, printed beside it, lip up
part("lid") translate([0, outer[1] + 10, 0]) {
  cube([outer[0], outer[1], lid_t]);
  translate([wall + 0.2, wall + 0.2, lid_t]) difference() {
    cube([inner[0] - 0.4, inner[1] - 0.4, 2]);
    translate([1.2, 1.2, -1]) cube([inner[0] - 2.8, inner[1] - 2.8, 4]);
  }
}

if (show_board) %on_board() pcb(board, heights);

check("parts under the board clear the floor", under < standoff_h);
check("board fits inside", inner[0] > size[0] && inner[1] > size[1]);
`
}
