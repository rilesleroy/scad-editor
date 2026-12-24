package main

Phrase_Set :: struct {
	class: string,
	lines: string,
}

SLOTS := [?]Phrase_Set {
	{"polite", "can you |could you |please |would you |i want to |i'd like to |lets |let's |now |ok |go ahead and |next |just |i need to |we should |try to |help me "},
	{"part", "lid|case|arm|base|wheel|bracket|plate|body|frame|chassis|tower|mast|bumper|handle|knob|cover|housing|foot|leg|finger|hinge|axle|hub|spacer|tray|shelf|hook|clip|flange|rib|beam|motor|servo|battery|camera|sensor|gripper|elbow|shoulder|wrist|jaw|tail|wing|rail|carriage|gantry|spool|pulley|roller|fork|cage|door|drawer|left_arm|top plate|side panel|front wheel|back plate|upper arm|forearm|thing|part|piece|object|model"},
	{"ref", "the {part}|the {part}|{part}|the {shape}|my {part}|that {part}"},
	{"it", "it|it|that|this|the {part}|the {part}|{part}|the {shape}|this one|the selected part|this part|everything|the whole thing|them"},
	{"one", "it|it|that|this|the {part}|the {part}|{part}|the {shape}|this one|the selected part|this part|them|those"},
	{"thing", "the {part}|{part}|the {shape}|my {part}"},
	{"shape", "box|box|cube|block|plate|slab|bar|sphere|ball|cylinder|cylinder|rod|tube|disc|disk|cone|capsule|torus|donut|prism|hexagon|wedge|ramp|egg|post|pillar|boss|ellipsoid|panel|dowel|peg|ring"},
	{"mat", "black pla|white pla|pla|petg|abs|nylon|polycarbonate|tpu|rubber|carbon fiber|carbon fibre|aluminium|aluminum|stainless steel|steel|titanium|brass|copper|gold|glass|wood|ceramic|black aluminium|metal|plastic"},
	{"colour", "red|green|blue|yellow|orange|purple|pink|grey|black|white|teal|brown|silver"},
	{"comp", "resistor|capacitor|cap|inductor|diode|led|transistor|mosfet|crystal|button|switch|header|connector|jst connector|usb-c connector|usb c port|microcontroller|chip|regulator|voltage regulator|esp32|rp2040|stm32|atmega328|drv8833|imu|opamp|555 timer|schottky diode|decoupling cap|pull up resistor|status led|push button|pin header|screw terminal"},
	{"val", "10k|4.7k|1k|220 ohm|330 ohm|100k|1M|100nF|10uF|1uF|22pF|100 nF|10 uF|ten k|12 MHz|16MHz|3.3V|10uH|47 microfarad|one hundred ohm"},
	{"foot", "0402|0603|0805|1206|sot23|soic8|qfn32|lqfp48|sod123|tssop16"},
	{"net", "GND|ground|VCC|VDD|3V3|5V|VBUS|SDA|SCL|MOSI|MISO|TX|RX|VIN|VOUT|the gnd net|the vcc net"},
	{"refdes", "U1|U2|U3|R1|R2|R3|R7|C1|C2|C4|J1|J2|D1|D2|Q1|SW1|LED1|L1|Y1"},
	{"pin", "U1.1|U1.3|R1.2|C1.1|J1.GND|J1.4|{refdes} pin {n}|pin {n} of {refdes}|{refdes}|{refdes}.{n}|the {comp}|D1.A|{net}"},
	{"num", "1|2|3|4|5|6|7|8|9|10|12|15|16|18|20|22|24|25|30|32|35|40|45|50|60|64|70|75|80|90|100|110|120|150|180|200|250|300|1.5|2.5|0.5|0.8|1.2|3.2|6.35|7.5|12.5"},
	{"n", "2|3|4|5|6|7|8|9|10|12|16"},
	{"cnt", "2|3|4|5|6|8|10|12|two|three|four|five|six|eight|ten|a couple of|a few"},
	{"say", "one|two|three|four|five|six|seven|eight|nine|ten|twelve|fifteen|twenty|twenty five|thirty|forty|fifty|sixty|one hundred|one point five|two point five|half|a quarter|eighty|ninety|seventy five|one hundred and twenty"},
	{"len", "{num}mm|{num}mm|{num} mm|{num}|{num} millimeters|{num}cm|{num} cm|{num} inches|{say} millimeters|{say}|{say} mm|{say} inches|half an inch|quarter inch|1/4 inch|a centimeter|{num} mil"},
	{"dim2", "{num}x{num}|{num} by {num}|{num}x{num}mm|{num} x {num}|{num}mm by {num}mm|{say} by {say}|{num} by {num} mm"},
	{"dim3", "{num}x{num}x{num}|{num} by {num} by {num}|{num}x{num}x{num}mm|{num} x {num} x {num}|{num}mm by {num}mm by {num}mm|{say} by {say} by {say}|{num},{num},{num}"},
	{"deg", "{num} degrees|{num} deg|{say} degrees|90 degrees|45 degrees|180|90|45|30|minus {num} degrees|-{num}|a quarter turn|half a turn"},
	{"pct", "10%|20%|5 percent|50 percent|twenty percent|{num}%"},
	{"at", "at {num}, {num}|at {num},{num},{num}|in the middle|in the center|on the left|on the right side|at the origin|on top|near the edge|in the corner|next to {ref}|on top of {ref}|at the back|{len} from the edge|above {ref}|below it|to the left of {ref}"},
	{"dir", "up|down|left|right|forward|back|backwards|to the left|to the right|along x|along y|in z|higher|over"},
	{"dimname", "height|width|length|depth|radius|diameter|thickness|size|corner radius|wall thickness|spacing|count|clearance|angle|position"},
	{"er", "taller|wider|longer|thicker|thinner|shorter|narrower|deeper|higher|fatter|slimmer|rounder"},
	{"param", "wall|width|height|gap|clearance|radius|spacing|teeth|length|thickness|tolerance|depth|reach|wall_thickness|arm_length|pitch"},
	{"name", "bracket|lid|gripper|left arm|chassis|base plate|cover|main|finger|holder|top|widget|turret|bob|hand|side_panel|mount|leg"},
	{"add", "add|add|make|create|put in|insert|place|drop in|give me|i need|i want|new|put|let's have|stick in|throw in|draw|model|generate|"},
	{"a", "a|a|an|the|another|one||"},
}

PHRASES := [?]Phrase_Set {
	{"add_shape", `{add} {a} {shape} thats {dim2} and {len} (thick|tall|high)
{add} {a} {part} {shape} {dim3}
{add} {a} base plate {dim2} [and] {len} thick
{add} {a} {shape} {len} thick {dim2}
{add} {a} {shape} for the {part}
{add} {a} {shape}
{add} {a} {shape} {dim3}
{add} {a} {dim3} {shape}
{add} {a} {dim3} {shape} {at}
{add} {a} {dim2} {shape} {len} thick
{add} {a} {shape} of radius {len}
{add} {a} {shape} with radius {len} and height {len}
{add} {a} {shape} radius {len} height {len}
{add} {a} {shape} {len} in diameter and {len} tall
{add} {a} {len} {shape}
{add} {a} {len} wide {shape}
{add} {a} {shape} {at}
{add} {a} {mat} {shape} {dim3}
{add} {a} {mat} {shape}
{add} {a} {colour} {shape} {at}
{add} {a} {mat} {shape} {len} long and {len} across
{shape} {dim3}
{shape} radius {len}
{shape} {len} diameter {len} tall
{shape} {len} high {len} wide
{add} {a} (small|big|tiny|large|little|long|flat|thin|tall) {shape}
{add} {a} (small|big|tiny|large|thin|tall|flat) {shape} {at}
{add} {a} {shape} [that is|thats] {len} (tall|high|long|wide|across)
{add} {a} rounded {shape} {dim3} with {len} corners
{add} {a} {shape} {dim3} (with|and) rounded edges
{add} {a} hexagonal prism {len} tall
{add} {a} hex {shape} radius {len}
{add} {a} {shape} {at} that is {dim3}
{add} {cnt} {shape}s {at}
{add} {a} {shape} shape
(have|start with|begin with) a {dim3} {shape}
{add} {a} {shape} measuring {dim3}
{add} {a} {shape} sized {dim3} in {mat}
{add} {a} flat {shape} {dim3}
{add} {a} {shape} r {len} h {len}
{add} {a} {shape} between {num},{num},{num} and {num},{num},{num}
{add} {a} {shape} with base radius {len} and top radius {len}
{add} {a} primitive
{add} {a} (cylinder|tube|ring|pipe|disc) with [an|] (outer|outside) diameter [of] {len} and [an|] (inner|inside) diameter [of] {len} [and {len} (tall|long|thick)]
{add} {a} (cylinder|tube|ring|pipe|box) {len} (wide|across|in diameter) with {len} walls [and {len} (tall|long)]
{add} {a} (cube|box|square plate) (of|with) side {len}
{add} {a} (cube|box) with {len} sides
{add} {a} (mounting|base|flat|square|round|cover|back|front|adapter) (plate|panel) [{dim2}|{dim3}|{len} thick|{dim2} and {len} thick]
{add} {a} ({dim2}|{dim3}) (mounting|base|flat|cover|adapter|back) (plate|panel)
(cube|box|square plate|block) (of|with) side [length] {len}
{shape} {dim2} [and|] {len} thick
{add} {a} ({dim2}|{dim3}) {shape} with rounded (corners|edges)`},
	{"cut_hole", `(drill|cut|make|add|punch|bore|put|poke|create) a {len} hole
(drill|cut|make|add|punch|bore|put|poke|create) a {len} hole {at}
(drill|cut|make|add|punch|bore|put|poke) {cnt} {len} holes
(drill|cut|make|add|punch|bore|put) {cnt} {len} holes in the corners
(drill|cut|make|add|punch|bore|put) {cnt} holes {len} (wide|in diameter|across|each) {at}
(drill|cut|make|add|punch|bore|put) a hole (in|through|into) {it}
(drill|cut|make|add|punch|bore|put) a {len} hole (in|through|into) {it}
(drill|cut|make|add|punch|bore|put) a hole (in|through|into) {it} {len} (wide|across|deep|diameter)
(drill|cut|make|add) holes in (each|every|all|the) (corner|corners|side|end)
{cnt} holes in {it}
{cnt} {len} holes
hole {len}
{len} hole
{len} hole {at}
hole {at} {len}
hole through {it}
through hole {len} in {it}
(drill|bore) {it}
(drill|bore) {it} {len}
drill through {it} with a {len} bit
drill it out to {len}
(add|make|cut|drill) (a|an) (m3|m4|m5|m2|m2.5|m6) (hole|clearance hole|screw hole) [in {it}]
(add|make|cut|drill) {cnt} (m3|m4|m5|m2) holes in {it}
hole for (an|a) (m3|m4|m5) (bolt|screw)
(add|cut|make) (a|some) screw hole(s|) in {it}
i need a hole {at}
(add|cut) a (counterbore|countersink|countersunk hole|blind hole) {len}
(add|cut) a {len} deep hole {len} wide in {it}
cut a slot in {it} {len} wide
cut a circular opening in {it}
bore out the (middle|center) of {it} to {len}
(cut|make|add) an opening (for|in) {it}
perforate {it}
(make|drill) a hole {len} from the edge
(make|drill) holes {len} from (each|the) edge
put bolt holes in {it}
{cnt} evenly spaced holes in {it}
drill {cnt} holes for m{n} (screws|bolts) in the corners of (the {part}|{ref})`},
	{"add_pattern", `(make|create|add) a (ring|circle) of {cnt} {part}s [with radius {len}|{len} across]
(ring|circle) of {cnt} {part}s (around|with radius|at radius) {len}
(put|place|space) {cnt} {part}s (in a circle|in a ring|around a circle) [of radius {len}]
repeat {it} {cnt} times
repeat {it} {cnt} times along (x|y|z)
repeat {it} {cnt} times every {len}
(make|create|add) a (row|line|column) of {cnt} (of them|{shape}s|{part}s|)
(make|create|add) a row of {cnt} spaced {len} [apart]
(make|create) a grid of {dim2} {it}
pattern {it} {cnt} times
pattern {it} {dim2} with {len} spacing
array {it} {cnt} times
array {it} {dim2}
(linear|rectangular) pattern of {it} {cnt} copies
(circular|polar|radial) pattern [of {it}] [with {cnt} copies]
(circular|polar|radial) pattern {cnt}
arrange {cnt} [of them] (in a circle|around the center|in a ring|radially|evenly around z)
(copy|repeat|place|space) {it} around (in a circle|the center|the axis|z) {cnt} times
{cnt} copies of {it} (in a row|in a grid|in a circle|along x|spaced {len})
{cnt} of {it} around a {len} (circle|radius)
mirror {it}
mirror {it} (across|about|over|along) (x|y|z|the x axis|the y axis|the middle|the center)
reflect {it} [across x]
make {it} symmetric
put a mirrored copy on the other side
{dim2} grid of {shape}s
a grid of {it} {len} apart
tile {it} {dim2}
space {cnt} of them {len} apart
distribute {cnt} {part}s evenly
bolt circle of {cnt} holes`},
	{"boolean", `[keep] [the] (overlap|intersection) (of|between) [the] {shape} and [the] {shape}
the (overlap|intersection|union|difference) (of|between) {ref} and {ref}
(keep|only|just) the overlap (of|between) {ref} and {ref}
{ref} minus {ref}
{ref} plus {ref}
subtract {ref} from {ref}
subtract {ref}
(union|merge|fuse|combine|join|unite|weld) {ref} (and|with) {ref} [together]
(union|merge|fuse|combine|join|unite) (them|these|those|everything|the selected parts|both|the two)
(union|merge|fuse|combine|join) {ref} {ref}
intersect {ref} (and|with) {ref}
(intersection|union|difference) of {ref} and {ref}
cut {ref} (out of|from) {ref}
cut {ref} with {ref}
remove {ref} from {ref} (as a cut|shape|volume|)
carve {ref} out of {ref}
use {ref} as a cutter on {ref}
(keep|leave) only the overlap (of|between) {ref} and {ref}
(keep|leave) only (the common|the shared|the overlapping) (part|volume|bit)
boolean (union|subtract|difference|intersect|intersection|cut) [{ref} {ref}]
(difference|subtract) {ref} {ref}
make {ref} and {ref} one (piece|body|part|solid)
blend {ref} into {ref}
blend {ref} and {ref} with a {len} radius
smooth union {ref} and {ref}
take {ref} away from {ref}
(knock|punch) {ref} out of {ref}
glue {ref} and {ref} together
(join|merge|combine|fuse|weld|union|put) (everything|all of it|all the parts|all of them|the whole lot|the pieces) [together|into one [part|piece|solid|body]]
(make|turn) (everything|them|these|those|both|the parts|the pieces) [into] (one|a single) (solid|piece|body|part)
use {ref} to (carve|cut|bite|hollow) [out|into|away] {ref}
(keep|leave) only where (they|these|both|the two) (overlap|meet|intersect|cross)
(union|merge|join|fuse|combine) (these|those|the) (two|three|parts|shapes|pieces|bodies|solids)`},
	{"round_edges", `(radius|round over|ease) the (edges|corners) [at|by|to|with] {len}
round [off] the edges
round [off] the edges (of|on) {it} [by {len}]
round the edges {len}
round {it} (by|to|with) {len}
round [off] the corners [{len}]
fillet {it} [{len}]
fillet the (edges|corners|top edges) [of {it}] [with|by|to] {len}
fillet {len}
{len} fillet
(add|put|apply) (a|an) {len} fillet (to|on) {it}
(add|put|apply) (fillets|a fillet|rounding|rounded edges|rounded corners|a radius) [to {it}]
chamfer the edges [{len}]
chamfer {it} [{len}]
(add|put) a {len} chamfer (to|on) {it}
bevel {it} [{len}]
bevel the edges
smooth [out] the (edges|corners) [of {it}]
soften (the edges|the corners|{it})
(give|make) {it} rounded (edges|corners) [of {len}]
make the (corners|edges) (round|rounder|rounded|smooth|softer|less sharp) [{len}]
{len} radius on (all|the) (edges|corners)
rounded (edges|corners) {len}
(the|those) edges are too sharp
break the sharp edges
(edge|corner) radius {len} on {it}
make the (edges|corners) [of {it}] (rounder|softer|smoother|less sharp|rounded)
(soften|smooth) the (edges|corners) [of {it}] [by {len}]`},
	{"hollow", `hollow [out] {it}
hollow [out] {it} with {len} walls
hollow [out] {it} (to|leaving) (a|) {len} wall[s]
hollow {it} {len}
make {it} hollow [with {len} walls]
shell {it} [{len}]
shell {it} (to|with) {len} [walls|thickness]
turn {it} into a shell [{len} thick]
{len} shell
{len} walls hollow
(empty|scoop|gut|core) [out] {it}
(empty|scoop|core) out the inside [of {it}]
remove the inside of {it}
make {it} a (hollow|thin) (shell|box|container) with {len} walls
leave a {len} (wall|shell) and hollow the rest
it should be hollow [inside]
{it} should be hollow [inside] [{len} walls]
dont make {it} solid
make {it} thin walled {len}
hollow inside`},
	{"set_field", `set the (elbow|shoulder|wrist|hinge|{part}) [joint] limits to {num} and {num}
(limit|restrict) the (elbow|shoulder|wrist|hinge) to {num} (to|and) {num} [degrees]
set the (elbow|shoulder|wrist|hinge) (minimum|maximum|min|max) to {deg}
make the {part} {dimname} {len}
make the {shape} {dimname} {len}
{it} {dimname} (to|=|should be|needs to be) {len}
(stretch|lengthen|extend) it out to {len} [long|wide|tall]
{er} by {len}
make {it} {len} {er}
make {it} {er}
make {it} a bit {er}
make {it} {pct} {er}
make {it} (twice|three times|half) as (tall|wide|thick|long|deep|high)
make {it} {len} (tall|wide|thick|long|deep|high|across)
set the {dimname} to {len}
set the {dimname} of {it} to {len}
set {it} {dimname} to {len}
change the {dimname} to {len}
change the {dimname} (of|on) {it} to {len}
change {it} {dimname} to {len}
(increase|decrease|reduce|raise|bump|drop|lower|cut) the {dimname} (to|by) {len}
(increase|decrease|reduce) the {dimname} of {it} (to|by) {len}
{it} should be {len} (tall|wide|thick|long|deep|high)
{it} (needs to|has to|must) be {len} (tall|wide|thick|long|deep|{er})
the {dimname} should be {len}
the {dimname} should be {len} (instead of|not) {len}
{dimname} {len}
{len} {er}
(slightly|a little|much|way) {er}
(widen|lengthen|thicken|shorten|extend|deepen|narrow|heighten|elongate) {it} [by|to] {len}
(widen|lengthen|thicken|shorten|extend) {it}
make the (hole|holes) (bigger|smaller|wider|{len}|{len} wide|{len} in diameter)
the (hole|holes) should be {len}
change {refdes} to {val}
change {refdes} value to {val}
set the value of {refdes} to {val}
make {refdes} {val}
(resize|change) the (board|pcb) to {dim2}
make the (board|pcb) (bigger|smaller|{len} wide|{len} {er}|{dim2})
edit the {dimname}
use {n} (sides|copies|teeth|layers) instead
{it} is too (tall|wide|thin|thick|short|long), make it {len}
resize {it} to {dim3}
make {it} {dim3}
(shrink|grow|bring|take|drop|raise|reduce|increase) {ref} {dimname} (down|up|) to {len}
(shrink|grow|bring|reduce|increase) the {dimname} of {ref} (down|up|) to {len}
(change|take|bring|move) the {dimname} from {len} to {len}
{ref} should be (twice|half|three times) as (tall|wide|thick|long|deep|high)
the wall should be (twice|half|three times|{len}) [as] thick
(limit|restrict|clamp) the (elbow|shoulder|wrist|hinge|{part}) [joint] (between|to between|from) {num} (and|to) {num} [degrees]`},
	{"set_param", `make the {param} (parameter|param|variable|slider) {num}
make {param} {num}
{param} to {num}
{param} (equals|is|should be) {num}
set {param} to {num}
set the {param} (parameter|param|variable|slider|value) to {len}
change (parameter|param|variable|slider) {param} to {num}
{param} = {num}
{param}={num}
change {param} to {num}
(update|adjust|tweak|bump|put|drag|turn) the {param} (parameter|param|variable|slider|knob) [up|down] (to|at) {len}
let {param} be {num}
(increase|decrease|lower|raise) the {param} (param|parameter|slider|variable) (to|by) {num}
(parameter|param) {param} {num}
slide {param} to {num}
use {num} for the {param} parameter`},
	{"add_param", `add a (parameter|param|variable|slider|knob|dial|control) [called|named] {param}
add a (parameter|param|variable|slider) [called|named] {param} (set to|with value|equal to|=|at|of) {num}
(create|make|define|new) [a] (parameter|param|variable|slider) [called|named] {param} {num}
(create|make|define) a (parameter|variable|slider) for the {dimname} [of {it}]
(create|make|define|add) a slider [called|named] {param} (from|between) {num} (to|and) {num}
(create|make|add) a (parameter|variable) {param} (from|between) {num} (to|and) {num} (starting at|default) {num}
(new|another) (param|parameter|variable|slider) {param}
make the {dimname} (adjustable|a parameter|parametric|configurable)
i want (a slider|a knob|to be able to adjust) (for|to change|to control) the {dimname}
turn the {dimname} into a (parameter|variable|slider)
expose the {dimname} as a (parameter|slider)
define {param} as {num}
parameterize the {dimname}`},
	{"move", `move {it} {dir}
move {it} {dir} [by] {len}
move {it} {len} {dir}
move {it} by {num}, {num}, {num}
move {it} to {num}, {num}, {num}
move {it} to {num},{num}
move {it} to the (origin|center|left|right|top|corner|edge|middle)
(shift|slide|nudge|push|bring|shove|drag|scoot|bump) {it} {dir} [by] {len}
(shift|slide|nudge|push|bring|shove|drag|scoot|bump) {it} {len} {dir}
(shift|slide|nudge|push|bring|shove|drag) {it} {dir}
(raise|lower|lift|drop) {it} [by] {len}
(raise|lower|lift) {it}
(center|centre) {it}
center {it} on {ref}
(put|place|position|set) {it} at {num}, {num}, {num}
(put|place|position) {it} (at the origin|on top of {ref}|next to {ref}|under {ref}|above {ref}|below {ref}|behind {ref}|in the middle)
{dir} {len}
a bit (more|further) (left|right|up|down)
{len} (more|further|) (left|right|up|down|higher|lower)
translate {it} [by] {num} {num} {num}
relocate {it} to {num}, {num}
align {it} with {ref}
move {it} so it sits on {ref}
move {refdes} to {num}, {num}
move {it} along (x|y|z) by {len}
offset {it} {len} in (x|y|z)
(scoot|nudge|shift|slide|budge) {ref} (a little|a bit|a touch|slightly) [to the] (left|right|up|down|back|forward)
(put|place|set) {ref} at (the origin|the center|zero|{num}, {num}|{num},{num},{num})
(move|send|bring|take|shift) {ref} to {num} {num} {num}
(move|send|bring|take|shift) {ref} to {num}, {num}, {num}
(drop|bring|lower|raise|lift) {ref} (down|up) [by] {len}
(put|set|rest|place|stack) {ref} on [top of] {ref}`},
	{"rotate", `rotate {it}
rotate {it} [by] {deg}
rotate {it} {deg} (around|about|on|in) (x|y|z|the x axis|the y axis|the z axis|the vertical axis)
rotate {it} (clockwise|counterclockwise|ccw|cw) [{deg}]
(turn|spin|swivel|twist|pivot|roll) {it} [by] {deg}
(turn|spin|swivel) {it} {deg} (around|about) (x|y|z)
(tilt|lean|angle|pitch|tip) {it} [forward|back|down|up|left|right] [by] {deg}
(tilt|lean|tip) {it} (forward|back|down|up|left|right)
flip {it} [over|upside down|around]
turn {it} (around|upside down|over|sideways|on its side|the other way|to face the front)
stand {it} (up|on end|upright)
lay {it} (down|flat|on its side)
{deg} (clockwise|around x|around z|about y)
rotation {deg}
set the rotation [of {it}] to {deg}
make {it} face (left|right|up|down|the other way)
rotate {refdes} {deg}
{it} is upside down, fix it
orient {it} vertically`},
	{"scale", `scale {it} [by] (2|1.5|0.5|two|half|three|{num})
scale {it} (up|down) [by {pct}]
scale {it} to {pct}
make {it} (bigger|smaller|larger|huge|tiny)
make {it} (a bit|a little|slightly|much|way) (bigger|smaller|larger)
make {it} (twice|three times|2x|3x|half|1.5 times|ten times) (as big|the size|as large|bigger|as small|larger)
make {it} {pct} (bigger|smaller|larger)
{pct} (bigger|smaller|larger)
(twice|half) the size
(double|triple|halve) {it}
(double|triple|halve) the size [of {it}]
(enlarge|shrink|grow|magnify) {it} [by {pct}]
(enlarge|shrink|grow) {it} by a factor of (2|3|1.5)
(increase|reduce|decrease) the [overall] size [of {it}] by {pct}
(increase|reduce) {it} by {pct}
(bigger|smaller|larger)
its too (big|small)
{it} is too (big|small)
scale everything (up|down) (2x|by half|by {pct})
resize {it} by {pct}`},
	{"set_material", `make {it} {mat}
make {it} out of {mat}
make {it} (from|in) {mat}
(change|set|switch) {it} to {mat}
(change|set|switch) the material [of {it}] to {mat}
use {mat} [for {it}]
use {mat} instead
{it} should be {mat}
{it} should be (made of|made from|printed in|in) {mat}
(print|machine|cast|build) {it} (in|from|out of) {mat}
{mat} [please]
{mat} (for|on) {it}
(paint|color|colour|tint|dye) {it} {colour}
(paint|color|colour) {it} {mat}
make {it} {colour}
i want {it} (in|to be) ({mat}|{colour})
{it} in {mat}
(assign|apply|give) {mat} to {it}
material {mat}
change the (color|colour) [of {it}] to {colour}
(swap|replace) the material [of {it}] (with|for) {mat}
(try|what about|how about) {mat} [for {it}]
{it} needs to be {mat}
turn {it} {colour}`},
	{"rename", `rename {it} [to] {name}
rename {it} as {name}
call {it} {name}
name {it} {name}
name {it} the {name}
change the name [of {it}] to {name}
give {it} the name {name}
(set|change) its name to {name}
{it} is called {name} [now]
{it} should be called {name}
{it} should be named {name}
label {it} {name}
lets call {it} {name}
relabel {it} as {name}
rename to {name}
give {it} a (better|new|different) name`},
	{"duplicate", `duplicate {it}
duplicate {it} [and put it] {len} {dir}
(copy|clone|dupe|replicate) {it}
(copy|clone) {it} {len} (to the left|to the right|up|over)
make (a|another) copy [of {it}]
make {cnt} copies of {it}
copy and paste {it}
(another|a second|a third|one more) one [of those|of these|like it|please]
(another|a second|a third|one more) {part} [like that|please]
(add|make|give me|i want|i need|we need) (another|a second|one more|an extra|an identical) {part}
(add|make|give me|i want) (another|a second|one more) one [just like it|the same]
same (thing|again|part) [on the other side]
make two of {it}
two of those
do {it} again {len} over`},
	{"delete", `(scrap|bin|trash|ditch|nuke|kill|toss|chuck) (the {part}|{ref}|{shape}|it)
get {one} out of (here|there|the scene|the model|the way)
take {one} out of (here|the model)
delete {one}
(remove|erase|trash|scrap|drop|kill|discard|destroy|ditch|lose|nuke|bin) {one}
get rid of {one}
take (away|out) {one}
take {one} (away|out|off)
throw {one} away
delete the (selected|selection|last one|last thing|second {part}|first {part}|other {part}|hole|holes|pattern|fillet|joint|trace|via|zone|net)
(remove|delete) {refdes}
(remove|delete) the {comp}
i dont (want|need) {one} (anymore|any more|)
we dont need {one}
{one} (has to|should|can|needs to) go
(delete|remove) all the {part}s
(delete|remove) the {net} trace
delete that part
(remove|delete) the board`},
	{"set_visibility", `hide {it}
show {it}
unhide {it}
show {it} again
hide (everything|all|the others|the rest|everything except {ref}|the board|the components)
show (everything|all|all the parts|the board|the hidden parts|hidden parts) [again]
make {it} (invisible|visible|transparent)
make {it} (invisible|visible) again
turn (on|off) {it} [visibility]
turn {it} (on|off)
toggle {it} [visibility]
(isolate|solo) {it}
only show {it}
bring {it} back into view
i cant see {ref}, show it
stop showing {it}
dont show {it}
let me see {ref} again
see inside, hide {ref}
conceal {it}`},
	{"select", `select {ref}
select (everything|all|nothing|the last one|all the {part}s|{refdes})
pick {ref}
(choose|grab|focus|focus on|highlight|click|click on|activate) {ref}
(highlight|select|choose|focus on) {refdes}
switch to {ref}
deselect
deselect everything
clear the selection
work on {ref}
go to {ref}
i want to edit {ref}
which one is {ref}, highlight it
lets work on {ref} (now|next)
(highlight|select|pick|focus on) ({refdes}|{ref}) [for me|please|now]
(show me|point out) where {ref} is
(highlight|pick out) the {comp}
(grab|pick|choose|take) {ref}`},
	{"add_part", `add a [new] part
add a [new] part (called|named) {name}
(create|make|start|begin) a [new|separate] part (called|named|for) [the] {name}
(create|make|start) a [new|separate|empty] part
new part {name}
new part (called|named) {name}
new part
part {name}
(add|create) an empty (part|body|component) [called {name}]
(add|create|start) a new body [called {name}]
(add|create) a part named {name} in {mat}
begin another part
i want to start a (new|separate) (part|body)
split this into a separate part
(add|make) a bought part [called] {name}`},
	{"add_joint", `add a (joint|hinge|pivot|servo joint|revolute joint|slider joint|prismatic joint|fixed joint|ball joint|linear joint|rotating joint|hinge joint) [between {ref} and {ref}]
(add|put|make|create) a (joint|hinge|pivot|servo|revolute joint|slider|prismatic joint) between {ref} and {ref}
(connect|attach|join|link) {ref} (to|and|with) {ref} (with|using|by) a (joint|hinge|pivot|servo|revolute joint|slider|motor|prismatic joint)
(hinge|pivot) {ref} (on|to|onto) {ref}
(revolute|prismatic|fixed|continuous) joint [from {ref} to {ref}]
(revolute|prismatic|fixed|continuous) joint {ref} {ref}
let {ref} (rotate|pivot|swing|spin|slide|turn|move) (on|around|along|relative to|about) {ref}
make {ref} (rotate|pivot|swing|spin|turn) (on|around|about|relative to) {ref}
make {ref} slide (on|along|in) {ref}
{ref} should (rotate|pivot|slide|spin|hinge|swing) (on|around|along) {ref}
{ref} (rotates|pivots|slides|spins|hinges|swings) (on|around|along) {ref}
(attach|fix|mount|fasten|bolt|screw|lock) {ref} (to|onto) {ref}
(attach|mount|fasten|bolt) {ref} (to|onto) {ref} (rigidly|firmly|so it doesnt move)
(joint|hinge) (from|between) {ref} (to|and) {ref} (min|from|limits) {num} (max|to) {num}
add an axle joint for {ref}
make {ref} a child of {ref}
new joint [called {name}]`},
	{"pose_joint", `(bend|flex) {ref} [to|by] {deg}
(bend|flex) the (elbow|shoulder|wrist|knee|hip|arm|hinge) [to] {deg}
(set|move|turn|rotate|swing|drive|pose|put) the (elbow|shoulder|wrist|base|hinge|knee|gripper|jaw) (joint|angle|servo) to {deg}
(set|move|pose|put) the (elbow|shoulder|wrist|hinge|knee|hip) (to|at) {deg}
pose the (arm|elbow|shoulder|wrist|robot|joint) [at|to] {deg}
(open|close) the (gripper|hinge|lid|door|jaw) [to|by] {deg}
(open|close) the (gripper|hinge|lid|door|jaw) (joint|fully|halfway|all the way)
(set|move) joint {name} to {num}
joint {name} {deg}
{name} joint to {deg}
(shoulder|elbow|wrist) (to|at) {deg}
(straighten|extend|raise|swing) the (elbow|arm|knee) joint
actuate the (servo|joint|hinge) to {deg}
put the joint back to zero
(reset|zero|home) the (joints|pose|arm joint|elbow)`},
	{"add_board", `add a (pcb|board|circuit board|printed circuit board)
(add|create|make|start|new|design|i need) a {dim2} (pcb|board|circuit board)
(add|create|make|start|new) a (pcb|board|circuit board) {dim2}
(add|create|make|start) a (pcb|board|circuit board) (called|named) {name} [{dim2}]
new (pcb|board|circuit board) [{dim2}]
(pcb|circuit board) {dim2}
(create|make|add) a {n} layer (pcb|board)
(create|make|add) a {n} layer {dim2} (pcb|board)
(add|create|make|new) a (pcb|board) {dim2} with {len} (rounded corners|corner radius|corners)
(add|make) a blank (pcb|board)
start a (pcb|circuit|new board|schematic)
(add|create) a round pcb {len} across
i want to (make|design) a (pcb|circuit board)
put a {dim2} pcb in the {part}`},
	{"add_component", `(add|place|put|drop|insert|stick|i need|give me|solder) (a|an|another) {comp}
(add|place|put|drop|insert|stick|i need|solder) (a|an|another) {comp} {at}
(add|place|put|drop|insert|i need) (a|an) {val} {comp}
(add|place|put|drop|insert) (a|an) {val} {comp} {at}
(add|place|put|drop|insert) (a|an) {foot} {comp} [{val}]
(add|place|put) (a|an) {comp} {foot}
(add|place|put) (a|an) {comp} (called|named) {refdes}
(add|place|put) {refdes} {foot} {val} [at {num}, {num}]
(add|place|put) {cnt} {comp}s
(add|place|put) {cnt} {val} {comp}s
(add|place|put) (a|an) {comp} (near|next to|beside|close to) {refdes}
(add|place|put) (a|an) {comp} on the (top|bottom|left|right|back) [side|edge] [of the board]
{val} {comp}
{comp}
{comp} {foot}
{val} {foot} {comp} {at}
(add|place) a {n} pin (header|connector)
{n} pin (header|connector|jst)
(add|put) the (microcontroller|mcu|processor|esp32|chip) (on|onto) the board
(add|place) (some|a few) decoupling caps
the board needs (a|an) {comp}
i want (a|an) {comp} on the (board|pcb)
(add|place) a (battery connector|motor connector|power jack|antenna|fuse|buzzer|relay|optocoupler|potentiometer)
populate the board with a {comp}`},
	{"connect_pins", `connect {pin} (to|and|with) {pin}
connect {pin} to {net}
(wire|hook|tie|link) [up] {pin} (to|and|with) {pin}
(wire|hook|tie) [up] {pin} to {net}
connect {pin}, {pin} and {pin}
join {pin} (to|and|with) {pin}
{pin} (goes to|to|should go to) {pin}
(create|add|make) a net [called|named] {net} (with|between|for|joining) {pin} and {pin}
(create|add|make) a net between {pin} and {pin}
net {net} {pin} {pin}
(ground|power) {refdes}
connect {refdes} to (power|ground|the {comp})
connect the {comp} to the {comp}
connect them [together|up]
wire (them|it|everything) up
connect all the (ground|power|gnd|vcc) pins
put {pin} on {net}
short {pin} to {pin}
attach {pin} to {net}
run {pin} to {net} electrically
wire the {comp} (to|between) {refdes} and {net}
connect {comp} anode to {pin}`},
	{"route_trace", `route {net}
route the {net} (net|trace|line|signal)
route {pin} to {pin}
route (it|them|the board|everything|all the nets|the traces|the remaining nets)
(draw|add|run|lay|make|put) a (trace|track|copper track) [for {net}]
(draw|add|run|lay|make|put) a (trace|track) (from|between) {pin} (to|and) {pin}
(draw|add|run|lay|make|put) a {len} (trace|track) (from|between) {pin} (to|and) {pin}
(draw|add|run|lay) a {len} [wide] (trace|track) for {net}
(trace|track) (from|between) {pin} (to|and) {pin} [{len} wide]
trace {net} on the (top|bottom) [layer]
route {net} on the (top|bottom) [layer] [{len} wide]
autoroute [the board|{net}]
(add|draw) a (trace|track) on the (top|bottom) layer
run copper from {pin} to {pin}
run {net} from {pin} to {pin} {len} wide
finish routing the board`},
	{"add_via", `(add|place|put|drop|insert|i need) (a|an|another) via
(add|place|put|drop|insert) a via (at|on) {num}, {num}
(add|place|put|drop|insert) a via (on|for|to) {net}
(add|place|put|drop|insert) a {net} via [at {num}, {num}]
(add|place|put|drop|insert) a via (near|next to|under) {refdes}
(add|place|put) {cnt} vias [for {net}]
via {num} {num}
via (at|on) {net}
via
(add|place) (stitching|thermal|ground) vias [under {refdes}]
(add|place) a {len} via
stitch the (ground|planes) with vias
switch layers here with a via`},
	{"pour_zone", `(add|make|create|pour|draw) a (ground|gnd|copper|power|vcc) (pour|plane|zone|fill)
(add|make|create|pour|draw) a (ground|gnd|copper|power) (pour|plane|zone|fill) on the (top|bottom|back|front) [layer|side]
pour (copper|ground|gnd|{net}) [on the (top|bottom) [layer]]
fill the (top|bottom|board|back|front|empty space) [layer|side] with (copper|ground|gnd|{net})
(copper|ground) (pour|fill|plane) [on both sides]
(top|bottom) (ground|gnd|copper) (plane|pour)
{net} (plane|pour|zone) [on the (top|bottom)]
zone for {net}
(add|make) a zone (for|on) {net} [with {len} clearance]
flood [fill] the (top|bottom|board) [with {net}]
make the (top|bottom) layer (ground|gnd|copper)
connect everything to a ground plane
cover the back with copper`},
	{"add_mounting_hole", `(add|put|make|drill|place|i need) [some|the] mounting holes
(add|put|make|drill|place) [{cnt}] mounting holes (in|on|to) the (board|pcb|corners|circuit board)
(add|put|make|drill|place) (a|an) mounting hole [at {num}, {num}]
(add|put|make|drill|place) (a|an) {len} mounting hole
(add|put|drill|place) {cnt} {len} mounting holes
(add|put|drill|place) (m3|m2|m2.5|m4) mounting holes [in the corners] [of the board|of the pcb]
(add|put|drill) (screw|bolt|mount) holes (to|in|on) the (board|pcb|circuit board|corners of the board|corners of the pcb)
(add|put|drill) holes in the corners of the (board|pcb)
mounting holes [{len}]
mounting holes in the corners
(a|one) mounting hole in each corner [of the board]
drill the (board|pcb) for (m3|m2.5|m2) screws
the (board|pcb) needs mounting holes
i need to be able to screw the (board|pcb) down`},
	{"fit_enclosure", `(make|build|create|design|generate|add|i need|give me) (a|an) (enclosure|case|housing|shell|project box) (for|around) (the|this|my) (board|pcb|circuit board|circuit|electronics)
(make|build|create|design|generate) (a|an) (enclosure|case|housing) (for|around) (the|this|my) (board|pcb|circuit board) with {len} (walls|clearance|gap)
(enclosure|case|housing) for the (board|pcb|circuit) [{len} walls]
(fit|wrap) (a|an) (enclosure|case|box|housing) (around|to|over) (the|this|my) (board|pcb|electronics)
(enclose|house|encase|box up) (the|this|my) (board|pcb|electronics|circuit)
put the (board|pcb|electronics) (in|inside) (a|an) (box|case|enclosure|housing)
auto fit (a|an) (enclosure|case)
fit enclosure [{len}]
(make|create) a (box|case) that fits the (board|pcb)
(make|create) a (box|case) sized (to|for|around) the (board|pcb|circuit board)
the (board|pcb) needs a (case|housing|enclosure)
(make|design) a snap fit case for (the|my) (board|pcb)
case it up`},
	{"run_drc", `run [a|the] drc
drc
(run|do|perform) a design rule[s] check
(check|verify|validate) the (board|pcb|layout|copper|traces|clearances|board layout)
design rule[s] [check]
(are|is) the (traces|clearances|layout|spacing|board) (ok|good|valid|legal|manufacturable|too close)
(any|are there any) (clearance|spacing|layout|board|copper) (errors|problems|violations|issues)
can this board be (made|manufactured|fabricated)
check (the spacing|trace spacing|copper clearance|for shorts|the board for shorts)
does the (board|pcb|layout) pass drc
(do|are) any (traces|pads|vias) (overlap|touch|touching|too close)
is the (board|pcb) (manufacturable|ready to fab|ready to order)`},
	{"run_erc", `run [a|the] erc
erc
(run|do|perform) an electrical rule[s] check
(check|verify|validate) the (wiring|schematic|connections|circuit|nets|netlist|electrical rules|circuit connections)
electrical rule[s] [check]
(are|is) the (wiring|connections|schematic|circuit) (ok|good|valid|correct|right|complete)
(any|are there any) (floating|unconnected|missing|dangling|open) (pins|nets|connections|wires)
(any|are there any) (wiring|electrical|connection|schematic) (errors|problems|mistakes|issues)
(is|are) (everything|all the pins|the pins) (connected|wired|hooked up|wired correctly)
did i (miss|forget) any (connections|wires|pins)
does the circuit pass erc
whats not connected`},
	{"add_supply", `(add|create|put|attach) a {num} volt supply [to {net}]
(add|create|attach|connect) a (power supply|voltage source|current source|battery|bench supply|supply) [of {num}V] [to|on|between] [{net}] [and {net}]
(power|supply|feed) {net} (with|from|at) {num} (V|volts|volt)
(power|supply) the (board|circuit) (with|from|at) {num} (V|volts)
{num} (V|volt) (supply|source|battery) (on|between|to|across) {net} [and {net}]
apply {num} volts (to|across) {net}
(add|create) a (sine|square|pulse|pwm) (source|signal|generator) [on {net}] [at {num} hertz]
drive {net} with a {num} (khz|hz) (square wave|pwm|sine wave)
add a {num} (amp|milliamp) current source
set up a battery (of|at) {num} volts`},
	{"add_probe", `(add|put|place|attach|stick) a (probe|voltage probe|scope probe|test probe) (on|at|to) {net}
probe {net}
(add|put) a probe [called {name}]
watch the voltage (on|at|of) {net}
monitor {net}
put the scope on {net}
add a (voltage|scope) probe`},
	{"move_into", `(put|move|place|nest) {it} (into|inside) the {name} (part|group|union)
reparent {it} (to|under|into) {ref}
make {it} a child of {ref}
(nest|group) {it} (under|inside|into) {ref}
make {it} part of {ref}
move {it} into {ref}
attach {it} under {ref} in the tree`},
	{"simulate", `simulate
simulate (it|the circuit|the board|this|that circuit)
(run|do|start) (a|the) (simulation|sim|circuit simulation|spice simulation|transient|dc simulation|dc sweep|transient analysis)
run spice
(what is|whats|find|calculate|compute|show) the (voltage|current) (at|on|across|through|of|in) ({net}|{pin}|the led|the output|{refdes})
how much current (goes through|flows through|does|is in) (the led|{refdes}|it draw|the circuit draw)
(transient|dc) (simulation|sim|analysis) [for {num} ms]
simulate {num} (ms|milliseconds|seconds)
simulate for {num} (ms|milliseconds|microseconds)
does the circuit work
will the (led|circuit|motor) (light up|turn on|work|run)
plot the (voltage|current|waveform) [at {net}]
test the circuit
(is|are) the (led|resistor) (getting|dissipating) too much (current|power)
operating point
(spice|sim) (it|this|that|the board|the circuit)
(run|put) (it|this) through spice
(will|does|is) the (led|motor|chip|circuit) (get|getting|have) enough (current|power|voltage)
(whats|what is|what will be) the voltage (on|at|of) ({net}|{net}|{pin})
(whats|what is) {net} (sitting at|at) [in the simulation]
how many volts (are|is) (on|at) ({net}|{pin})`},
	{"measure", `measure {it}
measure (the distance|the gap|the clearance|the space) between {ref} and {ref}
(what is|whats|how much is) the (distance|gap|clearance|spacing) (between|from) {ref} (and|to) {ref}
how (far|far apart|close) (is|are) {ref} (from|and|to) {ref}
how (big|tall|wide|long|thick|high|deep|large) is {it}
(what is|whats) the (size|height|width|length|depth|thickness|diameter|radius|volume|bounding box) [of {it}]
(what are|give me|show me|tell me) the (dimensions|measurements|size|overall size|bounding box) [of {it}]
dimensions [of {it}]
size of {it}
distance between {ref} and {ref}
gap between {ref} and {ref}
do {ref} and {ref} (touch|collide|overlap|intersect|interfere)
(does|will) {ref} (hit|touch|clear|collide with|fit inside|fit in) {ref}
is {ref} (bigger|taller|wider) than {ref}
how much (room|space|clearance) (is there|do i have) (between|around|inside) {ref} [and {ref}]
get the (volume|surface area) of {it}
check the clearance between {ref} and {ref}`},
	{"mass_report", `(what is|whats|show|give me|calculate) the (mass|weight) [of {it}]
how (heavy|much) (is|does) {it} (weigh|)
how heavy is {it}
how much does {it} weigh
(mass|weight) (report|breakdown|budget|)
weigh {it}
(total|overall) (mass|weight)
how many (grams|kilos|kg) is {it}
(what is|where is|whats) the (center of mass|centre of mass|center of gravity|cog|inertia|moment of inertia) [of {it}]
how much (material|filament|plastic|resin) (does|will) {it} (use|need|take)
how light is {it}
mass properties
list the weight of each part
what will it weigh in {mat}
is {it} (heavy|light|too heavy|very heavy)
(where does|does) {it} balance
how many (grams|kilos) (will|does) {it} (weigh|come to)`},
	{"run_checks", `run [the|all the|all] checks
(check|verify) (everything|all requirements|the requirements|my constraints|the constraints|it all)
(do|does) (all the|all|the|my) (checks|requirements|tests|constraints) (pass|hold|still pass|still hold)
are (all the|the|any) (checks|requirements|constraints) (passing|failing|met|satisfied|broken)
which checks (fail|failed|are failing|are broken)
(evaluate|test) (the|my|all) (checks|requirements)
is everything (ok|still ok|within spec|passing|valid|still good)
(validate|sanity check) the (model|design|whole design)
did i break (anything|any checks|a requirement)
run the (tests|requirements|assertions)`},
	{"add_check", `add a (check|requirement|constraint|test|rule|assertion) [that] {ref} (is|weighs|stays) (under|below|less than|at least|over|more than) {num}
add a (check|requirement|constraint|rule) [called {name}] that the (gap|distance|clearance) between {ref} and {ref} is (at least|more than|over|greater than) {len}
add a (check|requirement|constraint) for (clearance|mass|weight|the gap|overlap)
(require|ensure|enforce|assert) [that] {ref} (is|weighs|stays) (under|below|less than|at least|over|lighter than) {num} [grams|mm]
(require|ensure|enforce) [that] the (gap|clearance|distance) between {ref} and {ref} (is|stays) (at least|above|over) {len}
make sure {ref} (never|doesnt|does not) (touch|hit|overlap|collide with|exceed|weigh more than) ({ref}|{num} grams)
make sure (the mass|it|the weight|the height|{ref}) (stays|is always|is|remains) (under|below|above|over|at least) {num}
{ref} (must|should|may) (never|always|not) (touch|overlap|exceed|be over|be under|weigh more than) ({ref}|{num} grams)
{ref} and {ref} must (not overlap|never touch|stay {len} apart|clear by {len})
(warn|tell|alert) me (if|when) {ref} (gets|is|goes) (over|under|heavier than|too close to) ({num}|{ref})
the (mass|weight|volume|height) must (stay|be|remain) (under|below|over) {num}
keep the (mass|weight) (under|below) {num} grams
limit the (mass|weight|height) to {num}
new check
new requirement`},
	{"bom", `bom
[show|make|give me|generate|create|get|print] [the|a] (bom|bill of materials|parts list|shopping list|component list|list of parts to buy|order list)
what (parts|components) do i (need|need to buy|have to order|need to order)
what do i (need to order|have to buy|need for this build)
list (everything|the components|the parts) (i need|to buy|to order)
how much will (the parts|this) cost
(export|save|download) the (bom|bill of materials|parts list) [as csv]`},
	{"export", `export
export (it|the model|this|everything|{ref}) [as|to] [an|a] [stl|3mf]
(export|save|download|get|write) [an|a|the] (stl|3mf|gerber|gerbers|drill file|step file|csv) [of {ref}]
(export|save|download) (it|this|that|the model|{ref}) (as|to) (an|a) (stl|3mf|file)
save (this|it|the model|the project) [as {name}]
(give|send) me (the|an|a) (stl|3mf|gerbers|file|files|print file) [for {ref}]
(generate|make|create) (the|) (gerbers|gerber files|fab files|manufacturing files|fabrication files|stl files|a 3mf)
(stl|3mf|gerbers) [please]
i want to (3d print|print|fabricate|manufacture|order) (this|it|{ref})
get (this|it) ready (for|to) (printing|print|the printer|fabrication|fab)
send (this|it) to (the|my) (printer|slicer)
download (it|this|the files|the model)
export the (board|pcb) (for manufacturing|for fab|as gerbers|)
i need the files (for the printer|to print|for jlcpcb|for the fab)`},
	{"get_source", `(show|print|display|get|view|open|see|give) [me] the (source|source code|code|script|program|text)
(show|print|display|get|view) [me] the (source|code|script) (of|for|behind) {it}
what (does|is) the (code|source|script) [look like]
(can i|let me) see the (code|source|script)
source
code
what code (made|makes|generates) {it}
(copy|read) [me] the (code|source)
how is {it} written`},
	{"get_tree", `(show|print|display|get|view|open) [me] the (tree|outline|hierarchy|structure|ast|model tree|part tree|feature tree|node tree)
tree
outline
(list|show) (all the|all|the|every) (parts|bodies|nodes|objects|components|features)
what parts (are there|do i have|are in here|exist)
(how is|show me how) the model [is] (structured|organized|put together)
which (parts|nodes) (are there|exist)
expand the tree`},
	{"describe_model", `give me a (quick|short|brief) (overview|summary|rundown|description)
(quick|short) (overview|summary|rundown)
whats this [thing|model]
what have i got [so far]
(describe|summarize|summarise|explain) (it|this|the model|the design|the scene|the project|my design|what we have|what i have)
what (is|have we got|do we have|am i looking at|have i made|did we make|is this) [so far|here|in this model|in here]
whats (in this|in the model|here|this|in the scene|in the file|going on here)
(give me|show) (a|an) (summary|overview|description) [of the model|of the design]
tell me about (the model|this design|it|this|{ref})
status of the model
what does this (thing|model|design) do
how many parts (are there|does it have)
recap
what (am i|are we) looking at [here]
(what is|whats) (this|this thing|on the screen|on screen|in the scene)`},
	{"list_materials", `(list|show|give me|print|display) [me] (the|all|all the|every|available|your|) materials
(what|which) (materials|material|filaments|plastics|metals) (are there|do you have|can i use|are available|are supported|can i pick|do you know)
materials
material (list|options|library|choices)
what can i (make|print) (it|this) (out of|in|from)
(show|see) the material (library|options)
what (colors|colours) (do you have|are available|can i use)`},
	{"list_footprints", `(list|show|give me|print|display) [me] (the|all|all the|every|available|) (footprints|packages|component footprints|chip packages)
(what|which) (footprints|packages|component packages|components) (are there|do you have|can i use|are available|are supported|do you know)
footprints
footprint (list|options|library|choices)
what (components|chips|parts) can i (put|place|add) on (the|a) board
(show|see) the footprint (library|options)
what sizes of (resistor|capacitor|chip) (are there|do you have)`},
	{"undo", `undo
undo (it|that|this|the last (step|change|thing|action|edit)|please|what you did)
(go|step|roll) back [one step|a step]
(revert|reverse) (it|that|the last change|last step|what you just did)
(take|put) (that|it) back
(oops|whoops|no|nope|wait|dang|crap|ugh) [undo|go back|not that|that was wrong]
that was (wrong|a mistake|not what i wanted)
never mind [that]
i didnt (want|mean) that
ctrl z
control z
(cancel|scratch) that
put it back [how it was|the way it was]
undo twice
thats not right go back`},
	{"redo", `redo
redo (it|that|this|the last (step|change|thing|action)|please)
undo the undo
(go|step) forward [again|one step]
(bring|put) (it|that|the change) back again
actually keep that change
reapply (it|that|the last change)
ctrl y
i didnt mean to undo [that]
restore what i (just undid|undid)
(cancel|revert|reverse) the undo
put it back [the way it was|how it was] before (i|you) (hit|pressed|did|clicked) undo
(i pressed|i hit) undo by (mistake|accident)
bring back what i undid
(that|the) undo was a mistake`},
	{"clear_model", `(delete|remove|erase|clear|wipe) everything
(delete|remove|erase|clear|wipe) (everything|it all|all of it) [please|now|and start over]
(start|begin) (again|over) from (nothing|zero|scratch)
(clear|reset|wipe|empty|erase|delete|nuke|trash|scrap) (everything|all|it all|the model|the whole model|the scene|the project|the design|the whole thing|all of it|the canvas|the file)
(start|begin) (over|again|fresh|from scratch|a new model|a new project|a new design)
new (project|model|design|file|document|scene) [please]
(clean|blank) (slate|canvas|file)
clear
clear all
reset
throw (everything|it all) away
(remove|get rid of) (everything|all of it|all the parts)
scrap this and start (again|over)
let me start (over|again|fresh)
empty (project|file|document)`},
	{"template:rover", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|big|four wheeled|six wheeled|4wd|two wheeled|tracked|{len}] (rover|robot car|robot rover|buggy|car|rc car|robot vehicle|line follower|wheeled robot|mobile robot|robot base|robot chassis|vehicle|truck)
(rover|robot car|wheeled robot|buggy) [{len} long]
(rover|robot car|wheeled robot|buggy) [with {cnt} wheels]
(make|build|design) a (rover|robot car|car|chassis) (with|on|that has) {cnt} wheels [{len} long]
(make|build|design) a (rover|robot car) {dim2}
(robot|rover) (chassis|base|platform) with wheels
something that drives [around]
a robot that drives (around|on wheels)`},
	{"template:robot_arm", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|big|{cnt} axis|{cnt} joint|{cnt} dof|desktop|{len}] (robot arm|robotic arm|arm robot|manipulator|scara|pick and place arm)
(robot arm|robotic arm|manipulator) [with {cnt} joints|with {cnt} axes|{len} long|with {len} reach]
(make|build|design) (a|an) (robot arm|robotic arm|manipulator|arm) (with|that has) [a|] ({len} reach|{cnt} joints|{cnt} links|{cnt} axes|a gripper)
(make|build|design) an arm with a shoulder and [an] elbow
{cnt} (axis|dof|joint) (arm|robot arm|robotic arm|manipulator)
an articulated arm`},
	{"template:gripper", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|big|two finger|parallel|parallel jaw|servo|{len}] (gripper|claw|robot claw|end effector|grabber|robot gripper)
(gripper|claw|end effector|robot claw) [with {cnt} fingers|{len} wide|opening {len}|{len} opening]
(make|build|design) (a|an) (gripper|claw) (that opens|with an opening of|to hold|that can grab|for) ({len}|a {len} (ball|object|part))
something to grab (things|objects|parts) [with]
parallel gripper`},
	{"template:motor_bracket", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|l shaped|{len}] (motor bracket|motor mount|motor holder|servo mount|servo bracket|stepper mount|stepper bracket|nema bracket)
(motor|servo|stepper|nema 17|nema 23|nema17|n20|bldc) (bracket|mount|holder|plate)
(bracket|mount|holder|mounting plate) for (a|an|the|my) (motor|servo|stepper|stepper motor|nema 17|nema17|nema 23|nema 14|gear motor|n20 motor|sg90|dc motor|brushless motor)
(make|build|design) (a|an) (bracket|mount|holder) (for|to hold) (a|an|the|my) (motor|servo|stepper|nema 17 stepper|{len} motor|gearmotor) [{len} thick]
something to (hold|mount) (a|the|my) motor`},
	{"template:wheel", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|big|spoked|rubber|{len}] (wheel|tire|tyre|robot wheel|drive wheel|caster)
wheel [{len} diameter] [{len} wide] [with a {len} (bore|shaft|axle|hole)]
wheel with (a tire|a tyre|spokes|{cnt} spokes)
{len} [diameter] wheel [with a {len} (bore|shaft|axle|hub)]
(make|build|design) a wheel {len} (across|in diameter|diameter|wide) [with a {len} (bore|shaft|axle|hole)]
(make|build|design) a wheel (for a {len} (shaft|axle)|with {cnt} spokes|with rubber tread)
(tire|tyre) {len}`},
	{"template:gear_hub", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|big|spur|timing|{n} tooth|{len}] (gear|spur gear|cog|sprocket|gear wheel|pulley|toothed hub|gear hub|pinion|cogwheel)
gear with {num} teeth
(gear|cog|sprocket|pinion|spur gear) [{num} teeth] [{len} bore|{len} thick|module {num}|{len} diameter]
{num} (tooth|teeth) (gear|cog|sprocket|pinion|pulley)
(make|build|design) a (gear|cog|sprocket|pinion) (with|that has) {num} teeth [and a {len} bore]
(gear|toothed wheel) {len} (across|in diameter) with {num} teeth`},
	{"template:sensor_mount", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|tilting|{len}] (sensor mount|sensor bracket|sensor holder|camera mount|camera bracket|camera holder|lidar mount|ultrasonic mount|ultrasonic bracket|imu mount)
(sensor|camera|lidar|ultrasonic|hc-sr04|distance sensor|pi camera|tof sensor) (mount|bracket|holder)
(bracket|mount|holder) for (a|an|the|my) (sensor|camera|lidar|ultrasonic sensor|hc-sr04|distance sensor|pi camera|tof sensor|ir sensor|webcam)
(make|build|design) (a|an) (bracket|mount|holder) (for|to hold) (a|an|the|my) (sensor|camera|lidar|ultrasonic|hc-sr04|distance sensor|webcam) [{len} wide]
something to hold (a|the|my) (sensor|camera)`},
	{"template:led_board", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|simple|{dim2}] (led board|led pcb|led circuit|blinky board|blinky|light board|indicator board|led light board)
(led board|led pcb|led circuit|blinky|blinky board) [with {cnt} leds] [{dim2}]
(make|build|design) (a|an) (board|pcb|circuit|circuit board) (with|for|that has|to light) ({cnt} leds|an led and a resistor|a led and resistor|some leds|an led)
(make|build|design) (a|an) (board|pcb|circuit) that (blinks|lights up|flashes) [an led|leds]
simple led circuit
(blinking|flashing) led (circuit|board)
{add} {a} led (board|pcb)`},
	{"template:motor_driver", `(make|build|design|create|give me|i want|i need|generate) (a|an|me a) [little|small|dual|stepper|brushed|{dim2}] (motor driver board|motor driver|motor driver pcb|motor controller|motor controller board|h bridge|h bridge board|esc|motor control board|motor driver circuit)
(motor driver|motor controller|h bridge|motor driver board|motor driver pcb) [{dim2}|for {cnt} motors]
(make|build|design) (a|an) (board|pcb|circuit|circuit board) (that drives|to drive|to control|for driving|for|that controls) (a motor|{cnt} motors|dc motors|two motors|a stepper|motors)
(board|pcb|circuit) (to drive|that drives|for) [the|my|a|two] motor(s|)
drv8833 board
(dual|single) h bridge (board|pcb)
[make|build|add|give me] [a|one|another] motor (driver|controller) (board|pcb)
{add} {a} motor (driver|controller) (board|pcb)`},
	{"@design", `(design|make|build|create) (a|an) (drone|quadcopter|hexapod|robot dog|walking robot|gimbal|gearbox|robot hand) with (folding arms|six legs|five fingers|a camera|two motors|long legs|a {num} to {num} ratio|{cnt} {part}s)
(design|make|build) a planetary gearbox [with a {num} to {num} ratio]
make the {part} look (sleeker|better|cooler|more modern|nicer|more aggressive)
come up with (a better way|some way|a way|a design) to (attach|mount|hold|move|cool) {it}
(lighten|strengthen|stiffen) {it} without (losing|adding|changing) (stiffness|strength|weight|the shape)
(design|make|build|create|invent|come up with|engineer) (a|an|me a) [cool|complete|whole|full|complicated|fancy|custom|realistic] (drone|quadcopter|hexapod|humanoid|robot dog|quadruped|walking robot|spider robot|robotic hand|robot hand|exoskeleton|3d printer|cnc machine|camera gimbal|gimbal|submarine|underwater robot|airplane|rc plane|rocket|spaceship|castle|house|chair|table|lamp|toy|dragon|puzzle|clock|music box|coffee machine|vacuum robot|self balancing robot|balancing robot|cable robot|delta robot|snake robot|planetary gearbox|gearbox|differential|suspension|transmission|headphone stand|phone stand|laptop stand|keyboard|macropad|game controller|synthesizer|weather station|smart watch|flight controller|power supply|battery charger|audio amplifier|oscilloscope|radio)
(design|make|build|create) (a|an) (drone|quadcopter|robot|walking robot|robot dog|gearbox|hand|machine|mechanism|device|product|gadget|toy) (that|which|to) (can|could|will|has to|folds|fits|carries|climbs|swims|flies|walks|jumps) [some|a|{num}] (weight|kilos|stairs|objects|water|grams|walls)
(design|make|build) (a|an) (mechanism|linkage|robot|machine|device|system) (that|to|for) (lifts|sorts|opens|folds|moves|catches|throws|cleaning|watering) (things|cans|doors|plants|balls|windows|laundry)
(design|make|build) (a|an) (pcb|board|circuit|power supply|circuit board) with (an esp32, a battery charger and sensors|a microcontroller, usb and a radio|bluetooth and an accelerometer|gps and an imu|wifi and a display|a buck converter and usb|an stm32 and can bus)
(optimize|optimise|improve|redesign|rework|rethink|strengthen|lighten|refactor|simplify|modernize) (it|the design|the {part}|this|everything|the whole design|the {part} design) [for (strength|weight|stiffness|printing|manufacturing|cost|airflow)]
(optimize|redesign|rework) {ref} (so|so that|to) (it is stronger|it is lighter|it prints without supports|it uses less material|be stronger|be lighter)
make {it} look (cool|cooler|more modern|like a spaceship|futuristic|better|nicer|like a car|more organic|sleek|less boring)
make {it} (stronger|lighter|cheaper|stiffer|nicer|cooler|better|more aerodynamic|easier to print|printable|waterproof|ergonomic)
(suggest|propose|think of) (improvements|a better design|some ideas|changes|an alternative) [for {it}]
how (should|would|could) (i|we) (improve|design|build|make|attach|lay out) {it}
(what|which) (would|should|do) (you|i) (recommend|suggest|use|change) (for|on|here|about) {it}
why (is|does|did) {it} (fail|failing|break|so heavy|not work|wobbly)
(finish|complete) the design [for me]
(add|make) (some|more|nice|cool) (details|detail|features|decorations|ribs and gussets|texture|patterns)
surprise me
make something (cool|fun|interesting|useful|awesome)`},
	{"template:enclosure", `(make|build|design|create|give me|i want|i need|add|) (a|an|me a|) [little|small|big|{dim3}] (box|case|container|project box|enclosure) with (a lid|lid|a removable lid|a separate lid|a cover) [{dim3}|{dim2} and {len} tall|{len} by {len}] [with {len} walls|and {len} walls|{len} walls]
(make|build|design|create|give me|i want|i need) (a|an|me a) (lidded box|box and lid|two part box|snap box|project box with lid) [{dim3}] [{len} walls]`},
	{"@none", `tell me about (napoleon|dinosaurs|the moon|yourself|history|your day|football|cats|the news|black holes)
(whats|what is) your (favourite|favorite|name|favourite colour|favorite food|opinion|age)
(find|get|show) me (a|the|some) [cheap|good|nearest] (hotel|restaurant|flight|doctor|bus|recipe|gas station|cats|pictures|photos)
(call|ring|text) (my|the) (mother|father|brother|sister|doctor|bank|boss)
whats {num} (plus|minus|times|divided by) {num}
(is it|is it going to|will it) (rain|snow|be cold|be sunny) [today|tomorrow]
(what is|whats) the (weather|time|date|news|score|stock price|temperature|meaning of life) [today|tomorrow|right now|in paris|in london]
(tell|sing|read|give) me a (joke|story|song|riddle|fact|poem|secret)
(who|what|where|when) (is|was|are|were) (the president|the king|napoleon|einstein|the eiffel tower|mount everest|the beatles|the super bowl|christmas|easter)
(send|write|draft|reply to) (a|an|the|my) (email|text|message|letter|tweet|essay|poem|song|resume) [to|about|for] [my|] (mom|boss|friend|wife|dogs|summer|love|the team|professor)
(play|pause|stop|skip) (the|some|this) (music|song|jazz|podcast|video|movie)
(call|text|message|phone) (mom|dad|my wife|john|my friend|the office)
(set|start) (a|an) (alarm|timer|reminder|countdown) (for|at) [{num}|{say}] (minutes|am|pm|oclock|hours|seconds)
(order|buy|get) me (a|some|) (pizza|food|groceries|coffee|tickets|flowers|lunch)
(book|find|reserve) (a|me a) (flight|hotel|table|taxi|restaurant|cab) [to|in|for] [london|new york|two|tomorrow|tonight]
(translate|say) (this|hello|goodbye|that|good morning) (in|to|into) (french|spanish|german|japanese|italian|chinese)
(how are you|how is it going|whats up|good morning|hello|hi|hey there|hi there|good night|bye|goodbye|see you later) [today|friend|]
(who|what) are you
(what can you do|help|thanks|thank you|cool|nice|great job|awesome|good bot|lol|haha)
(how do i|how to|how do you) (cook|bake|clean|fix|drive|learn|lose|train|grow) (rice|a cake|my car|spanish|weight|tomatoes|a dog|pasta|chicken|the piano)
(remind me to|dont let me forget to) (call mom|buy milk|pay rent|go to the gym|walk the dog)
(what do you think|how do you feel) about (politics|music|love|the economy|football|life)
(solve|calculate|compute) (my homework|this equation|the integral|2 plus 2|the square root of 9)
(is it|will it) (raining|rain|snow|sunny|cold) [today|tomorrow|outside]
(open|close|launch) (youtube|chrome|spotify|my email|the browser|netflix|facebook)
(turn on|turn off|dim) the (lights|tv|heating|oven|fan|radio)
(blah|foo|bar|qwerty|asdf|lorem ipsum|xyzzy|zzz|hjkl|test test) [blah|foo|asdf|zxcv|qwerty]
(i am|im) (hungry|bored|tired|happy|sad|cold|late)
(recommend|suggest) (a|some) (movie|book|restaurant|song|gift|recipe|vacation)
(what|which) (movie|book|team|country|car|phone) (is|should i|do you) (best|watch|read|buy|like)
(did|do) you (see|watch|like|hear) (the game|the news|the movie|cats|pizza)
(what is|whats|name) the (capital|population|currency|president|flag|language|history|national anthem|biggest city|leader) of (france|spain|germany|japan|china|brazil|india|italy|canada|texas|egypt|the world|england)
(what is|whats) the (tallest|biggest|fastest|longest|oldest|deepest|richest|largest|smallest) (mountain|animal|country|river|planet|ocean|building|person|company|city|car|bird) [in the world|on earth]
how (tall|big|old|far|heavy|long|fast|high|deep) is (mount everest|the moon|the sun|the eiffel tower|an elephant|a whale|the universe|mars|the nile|the president|a giraffe|the ocean|earth)
(who|when|why) (invented|discovered|wrote|painted|founded|won|started|built) (the telephone|the world cup|gravity|hamlet|the mona lisa|google|america|the war|electricity|the internet|rome|the pyramids)
how many (people|countries|planets|calories|days|states|languages|stars|bones) (are there|live|are|in) [in] (the world|china|an egg|a year|space|europe|the human body)
why (is|are|do|does) (the sky blue|cats purr|people sleep|the sea salty|birds sing|leaves green|we dream)
(what|which) (language|currency|religion|food) do (they|people) (speak|use|eat|have) in (brazil|japan|france|egypt|mexico)
(what|when) (is|was) (the meaning of|the date of|the definition of|the origin of) (life|christmas|love|democracy|the word|the renaissance)
(explain|describe) (quantum physics|relativity|photosynthesis|the french revolution|inflation|evolution|democracy|bitcoin) [to me]
where (is|are) (france|my keys|my phone|the bathroom|london|the nearest shop|the station|everyone)
(what|whats the) time is it [now|in tokyo|in new york]
(what|which) (day|month|year) is (it|today)`},
}
