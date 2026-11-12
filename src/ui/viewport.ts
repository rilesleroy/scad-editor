// three.js viewport: parts coloured per instance, click-to-pick, highlight + ghost overlays,
// section plane, display modes, analysis heatmaps. Several can be open at once (quad view);
// each renders only when something changed.
import * as THREE from 'three'
import { OrbitControls } from 'three/addons/controls/OrbitControls.js'
import { toCreasedNormals } from 'three/addons/utils/BufferGeometryUtils.js'
import { FINISHES } from '../analysis/materials'
import type { EvalResult, TreeNode } from '../kernel/run'
import { bedLayout, explode } from './poses'
import { dropEnvironment, environment, glassRim, instanceFinishes, makeFinishMaterial, runs } from './pbr'
import type { SceneColors } from './themes'

export type View = 'iso' | 'front' | 'back' | 'top' | 'bottom' | 'right' | 'left'
export type Display = 'solid' | 'wire' | 'xray'
export type Section = { axis: 'x' | 'y' | 'z'; at: number; flip: boolean }
/** assembled: as placed by at=; print: every part in print pose, laid out on the bed; exploded: pushed apart */
export type Pose = 'assembled' | 'print' | 'exploded'
export type Navigation = 'default' | 'blender'
/** Blender's viewport overlays. */
export type Overlays = { grid: boolean; axes: boolean; edges: boolean; ghosts: boolean; bounds: boolean; cog: boolean; faceOrientation: boolean; stats: boolean }
export const OVERLAYS: Overlays = { grid: true, axes: true, edges: true, ghosts: true, bounds: false, cog: false, faceOrientation: false, stats: true }
/** Solid-shading colour: each part's own colour, its analysis material, a random colour per part, or plain clay. */
export type ColorMode = 'part' | 'material' | 'random' | 'single'

/** How the model itself is drawn. Each theme picks one (SceneColors.look); a 3D view can override it. */
export type Look = 'standard' | 'cad' | 'phosphor' | 'glass' | 'clay' | 'pbr'
type LookSpec = {
  label: string
  /** smooth shading across edges under 30° (cylinders read round), else flat facets */
  smooth: boolean
  /** multiplies the part colours; with partColors off it is the colour */
  tint: string
  partColors: boolean
  opacity: number
  roughness: number
  metalness: number
  /** feature edges: the theme's edge colour, each part's palette colour, or white */
  edges: 'theme' | 'palette' | 'white'
  edgeOpacity: number
  /** the edges are the look: shown even with the edges overlay off */
  forceEdges?: boolean
  /** a constant-width silhouette around each part, like CAD's "shaded with edges" */
  outline?: boolean
  /** a bright Fresnel rim where the surface turns away, like glass */
  rim?: boolean
  /** physical materials from each triangle's material() finish, lit by a room environment, tone mapped */
  pbr?: boolean
}
export const LOOKS: Record<Look, LookSpec> = {
  standard: { label: 'Standard', smooth: false, tint: '#ffffff', partColors: true, opacity: 1, roughness: 0.75, metalness: 0.05, edges: 'theme', edgeOpacity: 0.55 },
  cad: { label: 'CAD (shaded with edges)', smooth: true, tint: '#ffffff', partColors: true, opacity: 1, roughness: 0.42, metalness: 0.12, edges: 'theme', edgeOpacity: 1, outline: true },
  phosphor: { label: 'Phosphor (vector scope)', smooth: false, tint: '#04100a', partColors: false, opacity: 1, roughness: 1, metalness: 0, edges: 'palette', edgeOpacity: 1, forceEdges: true },
  glass: { label: 'Glass', smooth: true, tint: '#ffffff', partColors: true, opacity: 0.38, roughness: 0.1, metalness: 0, edges: 'white', edgeOpacity: 0.35, rim: true },
  clay: { label: 'Clay', smooth: true, tint: '#d9d4cc', partColors: false, opacity: 1, roughness: 0.95, metalness: 0, edges: 'theme', edgeOpacity: 0.18 },
  // roughness and metalness come from each finish
  pbr: { label: 'PBR (materials)', smooth: true, tint: '#ffffff', partColors: true, opacity: 1, roughness: 0.5, metalness: 0, edges: 'theme', edgeOpacity: 0.2, pbr: true },
}
// ponytail: smoothing hashes every vertex on the main thread; past this many triangles parts stay faceted
const SMOOTH_LIMIT = 150_000
const DEFAULT_PALETTE = ['#f2c14e', '#5fa8d3', '#e07a5f', '#81b29a', '#b388eb', '#f4a261']
export type Measure = { a: [number, number, number]; b: [number, number, number] | null }
/** Screen direction (x right, y down, unit length) and depth of each world axis, for the navigation gizmo. */
export type Gizmo = { axis: 'x' | 'y' | 'z'; x: number; y: number; z: number }[]
const OFF = 1e9 // a section plane this far away clips nothing

/** Direction from the target to the camera, and the camera's up, per view (OpenSCAD is Z-up). */
const VIEWS: Record<View, { dir: [number, number, number]; up: [number, number, number] }> = {
  iso: { dir: [1, -1.3, 0.9], up: [0, 0, 1] },
  front: { dir: [0, -1, 0], up: [0, 0, 1] },
  back: { dir: [0, 1, 0], up: [0, 0, 1] },
  right: { dir: [1, 0, 0], up: [0, 0, 1] },
  left: { dir: [-1, 0, 0], up: [0, 0, 1] },
  // a hair off vertical keeps Z up, so orbiting afterwards doesn't roll the model onto its side
  top: { dir: [0, -1e-3, 1], up: [0, 0, 1] },
  bottom: { dir: [0, -1e-3, -1], up: [0, 0, 1] },
}

function parseColor(c: unknown): THREE.Color | null {
  if (typeof c === 'string') {
    const name = c.toLowerCase() as keyof typeof THREE.Color.NAMES
    if (name in THREE.Color.NAMES) return new THREE.Color(THREE.Color.NAMES[name])
    if (!/^#([0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(c)) return null
    return new THREE.Color(c.length === 5 ? c.slice(0, 4) : c.length === 9 ? c.slice(0, 7) : c) // alpha isn't drawn
  }
  // OpenSCAD's [r,g,b] are sRGB like its hex colours, not linear
  if (Array.isArray(c) && c.length >= 3 && c.every(x => typeof x === 'number')) return new THREE.Color().setRGB(c[0], c[1], c[2], THREE.SRGBColorSpace)
  return null
}

function triGeometry(positions: Float32Array) {
  const g = new THREE.BufferGeometry()
  g.setAttribute('position', new THREE.BufferAttribute(positions, 3))
  g.computeBoundingBox()
  g.computeBoundingSphere()
  return g
}

// ponytail: feature edges are built on the main thread (~2 µs/triangle); past this size they're
// skipped so huge meshes don't freeze typing. Upgrade: compute edges in the worker from the indexed mesh.
const EDGE_LIMIT = 200_000
const edgesOf = (geo: THREE.BufferGeometry) =>
  geo.getAttribute('position').count / 3 > EDGE_LIMIT ? new THREE.BufferGeometry() : new THREE.EdgesGeometry(geo, 25)

/** colors: what solid shading shows (colour mode applied); own: the model's own colours, for agent snapshots;
 *  tint: each triangle's instance colour (null where the part's base colour applies); base/explicit: the part's
 *  own colour before the colour mode, and whether code set it (so a palette change leaves it alone). */
type PartMesh = {
  mesh: THREE.Mesh; edges: THREE.LineSegments; cap: THREE.Mesh; tri: Int32Array
  name: string; kind: string
  colors: Float32Array; own: Float32Array
  tint: (THREE.Color | null)[]; base: THREE.Color; explicit: boolean; index: number
}

export class Viewport {
  renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true })
  scene = new THREE.Scene()
  persp = new THREE.PerspectiveCamera(40, 1, 0.1, 1e5)
  ortho = new THREE.OrthographicCamera(-1, 1, 1, -1, 0.1, 1e5)
  camera: THREE.PerspectiveCamera | THREE.OrthographicCamera = this.persp
  controls: OrbitControls
  grid: THREE.GridHelper
  parts = new THREE.Group()
  overlays = new THREE.Group()
  ghosts = new THREE.Group()
  boxes = new THREE.Group()
  /** BoxHelpers kept alive across overlay and pose changes, keyed by the part mesh they wrap. */
  private boxHelpers = new Map<THREE.Mesh, THREE.BoxHelper>()
  private cogMark: THREE.Object3D | null = null
  axes = new THREE.AxesHelper(20)
  overlayFlags: Overlays = { ...OVERLAYS }
  colorMode: ColorMode = 'part'
  /** Colours for colorMode 'material', by part name. */
  materialColors = new Map<string, string>()
  /** Local view (Blender's /): only these parts show; null shows all. */
  isolated: Set<string> | null = null
  pose: Pose = 'assembled'
  /** the model's centre of gravity (assembled pose), for the cog overlay */
  cog: number[] | null = null
  /** exploded: how far parts move, times their distance from the assembly centre */
  explode = 0.6
  highlightMesh: THREE.Mesh | null = null
  meshes: PartMesh[] = []
  hidden = new Set<string>()
  /** Shared by every material, so moving it never needs a shader rebuild. */
  clip = new THREE.Plane(new THREE.Vector3(0, 0, -1), OFF)
  display: Display = 'solid'
  look: Look = 'standard'
  /** shared by every outline material: the canvas size in px (for a constant-width line) */
  private outline = { uRes: { value: new THREE.Vector2(1, 1) }, uWidth: { value: 1.6 } }
  section: Section | null = null
  /** An .stl shown instead of the model. */
  preview: THREE.Mesh | null = null
  /** Per-part vertex colours replacing the model's own (analysis heatmaps), by part name. */
  heat: Map<string, Float32Array> | null = null
  colors: SceneColors | null = null
  private darkTheme = true
  private fitted = false
  private down = { x: 0, y: 0 }
  private dirty = true
  private observer: ResizeObserver
  private sun = new THREE.DirectionalLight(0xffffff, 1.6)
  private hemi = new THREE.HemisphereLight(0xffffff, 0x404050, 1.4)
  private navigation: Navigation = 'default'
  /** Measure mode: clicks place points instead of selecting; `onMeasure` reports them. */
  measuring = false
  onMeasure: (m: Measure | null) => void = () => {}
  /** Called after each render with where the world axes point on screen. */
  onGizmo: (g: Gizmo) => void = () => {}
  private measure: Measure | null = null
  private measureGroup = new THREE.Group()

  constructor(private el: HTMLElement, private onPick: (id: number | null) => void, initial: View = 'iso') {
    this.renderer.setPixelRatio(devicePixelRatio)
    this.renderer.localClippingEnabled = true
    el.appendChild(this.renderer.domElement)
    for (const cam of [this.persp, this.ortho]) {
      cam.up.set(0, 0, 1)
      cam.position.set(120, -160, 110)
    }
    this.controls = new OrbitControls(this.camera, this.renderer.domElement)
    this.controls.enableDamping = true
    this.controls.addEventListener('change', () => { this.dirty = true })
    this.sun.position.set(1, -1.2, 2)
    this.scene.environmentRotation.x = Math.PI / 2 // RoomEnvironment is Y-up, this view Z-up: its ceiling overhead
    this.persp.add(this.sun)
    this.scene.add(this.hemi, this.persp, this.ortho, this.sun.target) // the sun aims at what the camera orbits
    this.grid = this.makeGrid('#555a63', '#33363c')
    this.scene.add(this.axes, this.parts, this.ghosts, this.overlays, this.boxes, this.measureGroup)

    const canvas = this.renderer.domElement
    canvas.addEventListener('pointerdown', e => {
      this.down = { x: e.clientX, y: e.clientY }
      if (this.navigation === 'blender') {
        // Blender: middle drag orbits, Shift+middle pans, Ctrl+middle zooms. Trackpads have no middle
        // button, so Alt+left drags pan, and Alt+Shift+left orbits.
        if (e.button === 0) this.controls.mouseButtons.LEFT = e.altKey ? (e.shiftKey ? THREE.MOUSE.ROTATE : THREE.MOUSE.PAN) : null
        else if (e.button === 1) this.controls.mouseButtons.MIDDLE = e.shiftKey ? THREE.MOUSE.PAN : e.ctrlKey ? THREE.MOUSE.DOLLY : THREE.MOUSE.ROTATE
      }
    }, { capture: true })
    canvas.addEventListener('pointerup', e => {
      if (e.button === 0 && Math.hypot(e.clientX - this.down.x, e.clientY - this.down.y) < 4) this.pick(e)
    })
    // a lost context must be allowed to come back; the rebuilt resources mark the view for a redraw
    canvas.addEventListener('webglcontextlost', e => e.preventDefault())
    canvas.addEventListener('webglcontextrestored', () => { this.dirty = true })
    this.observer = new ResizeObserver(() => this.resize())
    this.observer.observe(el)
    this.resize()
    this.watchDpr()
    this.view(initial)
    this.renderer.setAnimationLoop(this.tick)
  }

  private gone = false
  /** The media query for the current pixel ratio (re-armed when the ratio changes), and its handler. */
  private dprQuery: MediaQueryList | null = null
  private onDprChange = () => {
    if (this.gone) return
    this.resize()
    this.watchDpr()
  }

  /** Watch for a move to a monitor with another pixel ratio: it doesn't resize the element. */
  private watchDpr() {
    this.dprQuery?.removeEventListener('change', this.onDprChange)
    this.dprQuery = null
    if (this.gone) return
    this.dprQuery = matchMedia(`(resolution: ${devicePixelRatio}dppx)`)
    this.dprQuery.addEventListener('change', this.onDprChange, { once: true })
  }

  /** One animation-loop step. Damping keeps `change` firing while the view settles; otherwise an idle viewport costs nothing. */
  private tick = () => {
    this.controls.update()
    if (!this.dirty) return
    this.dirty = false
    this.sun.target.position.copy(this.controls.target)
    this.renderer.render(this.scene, this.camera)
    const inv = this.camera.matrixWorldInverse
    this.onGizmo((['x', 'y', 'z'] as const).map((axis, i) => {
      const v = new THREE.Vector3().setComponent(i, 1).transformDirection(inv)
      return { axis, x: v.x, y: -v.y, z: v.z }
    }))
  }

  /** Show this viewport in another element (its area moved, or came back with its workspace). */
  attach(el: HTMLElement) {
    if (this.gone) return
    this.el = el
    el.appendChild(this.renderer.domElement)
    this.observer.disconnect()
    this.observer.observe(el)
    this.resize()
    this.renderer.setAnimationLoop(this.tick)
  }

  /** Take the canvas out of the page but keep the camera and scene (the area may come back). */
  detach() {
    this.renderer.setAnimationLoop(null) // nothing to draw while off the page
    this.observer.disconnect()
    this.renderer.domElement.remove()
  }

  /** Free the GPU context; the area showing this viewport is gone for good. */
  destroy() {
    this.gone = true
    this.renderer.setAnimationLoop(null)
    this.dprQuery?.removeEventListener('change', this.onDprChange)
    this.dprQuery = null
    this.observer.disconnect()
    this.controls.dispose()
    dispose(this.scene)
    this.boxHelpers.clear()
    dropEnvironment(this.renderer)
    this.renderer.dispose()
    this.renderer.forceContextLoss()
    this.renderer.domElement.remove()
    this.snapRenderer?.dispose()
    this.snapRenderer?.forceContextLoss()
  }

  requestRender() { this.dirty = true }

  resize() {
    const { clientWidth: w, clientHeight: h } = this.el
    if (!w || !h) return
    // browser zoom or a move to another monitor changes the ratio
    if (this.renderer.getPixelRatio() !== devicePixelRatio) this.renderer.setPixelRatio(devicePixelRatio)
    this.renderer.setSize(w, h)
    this.outline.uRes.value.set(w, h)
    this.persp.aspect = w / h
    this.persp.updateProjectionMatrix()
    this.fitOrtho()
    this.dirty = true
  }

  private makeGrid(a: string, b: string) {
    const g = new THREE.GridHelper(200, 20, a, b)
    g.rotation.x = Math.PI / 2
    this.scene.add(g)
    return g
  }

  /** Colours from the active theme: the meshes stay, their colours, edges and materials follow it. */
  setColors(c: SceneColors, dark: boolean) {
    this.colors = c
    this.darkTheme = dark
    this.scene.background = c.background ? new THREE.Color(c.background) : null
    const scale = this.grid.scale.clone()
    dispose(this.grid)
    this.scene.remove(this.grid)
    this.grid = this.makeGrid(c.grid[0], c.grid[1])
    this.grid.scale.copy(scale)
    this.grid.visible = this.overlayFlags.grid
    this.applyLights()
    // the selection keeps its geometry; only its colour follows the theme
    this.highlightMesh?.traverse(o => { if (o instanceof THREE.Mesh || o instanceof THREE.LineSegments) (o.material as THREE.MeshBasicMaterial).color.set(c.select) })
    this.recolor() // new palette, edge and cut colours: no geometry rebuild
    this.applyOverlays() // bounds helpers and the cog are in the palette/select colours too
    this.dirty = true
  }

  private last: EvalResult | null = null

  /** Show a result; null clears the view (e.g. a newly opened file that doesn't evaluate). */
  setResult(r: EvalResult | null) {
    if (r === this.last) return
    this.last = r
    const palette = this.colors?.palette ?? DEFAULT_PALETTE
    const instColors = instanceColors(r?.tree ?? null), instFinishes = instanceFinishes(r?.tree ?? null)
    // the selection highlight (in overlays) stays: a rebuild for a pose keeps it
    for (const c of [...this.parts.children, ...this.ghosts.children]) dispose(c)
    this.parts.clear()
    this.ghosts.clear()
    this.meshes = []
    this.clearBoxHelpers() // they wrap the meshes that just went away
    this.dirty = true
    if (!r) return
    r.parts.forEach((p, i) => {
      const { positions, tri } = this.pose === 'print' && p.print ? p.print : p
      const geo = triGeometry(positions)
      const ownColor = parseColor(p.color) ?? (p.material ? parseColor(FINISHES[p.material].color) : null)
      const explicit = !!ownColor
      const base = ownColor ?? new THREE.Color(palette[i % palette.length])
      const flat = this.flatColor(p.name)
      const look = LOOKS[this.look]
      // PBR: a material index per triangle into `used` (0: no finish)
      const used: (string | null)[] = [null], fin = look.pbr ? new Uint8Array(tri.length) : null
      const col = new Float32Array(positions.length), own = new Float32Array(positions.length)
      const tint = new Array<THREE.Color | null>(tri.length)
      for (let t = 0; t < tri.length; t++) {
        const oc = instColors.get(tri[t]) ?? null, c = flat ?? oc ?? base
        tint[t] = oc
        for (let k = 0; k < 3; k++) { col.set([c.r, c.g, c.b], 9 * t + 3 * k); own.set([(oc ?? base).r, (oc ?? base).g, (oc ?? base).b], 9 * t + 3 * k) }
        if (fin) {
          const f = instFinishes.get(tri[t]) ?? p.material ?? null
          const at = used.indexOf(f)
          fin[t] = at < 0 ? used.push(f) - 1 : at
        }
      }
      geo.setAttribute('color', new THREE.BufferAttribute(col.slice(), 3))
      const clippingPlanes = [this.clip]
      if (look.smooth && tri.length <= SMOOTH_LIMIT) toCreasedNormals(geo, Math.PI / 6) // in place: non-indexed
      const flatShading = !geo.getAttribute('normal')
      let surface: THREE.MeshStandardMaterial | THREE.MeshStandardMaterial[]
      if (fin) {
        for (const g of runs(fin)) geo.addGroup(g.start, g.count, g.materialIndex)
        surface = used.map(f => Object.assign(makeFinishMaterial(f, clippingPlanes), { flatShading }))
      } else {
        surface = new THREE.MeshStandardMaterial({ flatShading, roughness: look.roughness, metalness: look.metalness, clippingPlanes })
        if (look.rim) glassRim(surface)
      }
      const mesh = new THREE.Mesh(geo, surface)
      const edgeColor = look.edges === 'palette' ? palette[i % palette.length] : look.edges === 'white' ? '#ffffff' : this.colors?.edges ?? '#15171a'
      const edges = new THREE.LineSegments(edgesOf(geo), new THREE.LineBasicMaterial({ toneMapped: false, color: edgeColor, transparent: look.edgeOpacity < 1, opacity: look.edgeOpacity, clippingPlanes }))
      const cap = new THREE.Mesh(geo, new THREE.MeshBasicMaterial({ toneMapped: false, color: this.colors?.cut ?? '#c8553d', side: THREE.BackSide, clippingPlanes }))
      mesh.add(edges, cap)
      // the inverted hull displaces along vertex normals: without any (a flat, over-SMOOTH_LIMIT part) it would vanish
      if (look.outline && !geo.getAttribute('normal')) geo.computeVertexNormals()
      if (look.outline) mesh.add(this.silhouette(geo, this.colors?.edges ?? '#15171a'))
      const pm: PartMesh = { mesh, edges, cap, tri, name: p.name, kind: p.kind, colors: col, own, tint, base, explicit, index: i }
      mesh.visible = this.shows(pm)
      this.parts.add(mesh)
      this.meshes.push(pm)
    })
    for (const g of r.ghosts) {
      const mat = g.mod === '%'
        ? new THREE.MeshBasicMaterial({ toneMapped: false, color: 0x9aa0a6, transparent: true, opacity: 0.18, depthWrite: false, clippingPlanes: [this.clip] })
        : new THREE.MeshBasicMaterial({ toneMapped: false, color: 0xff5fa2, transparent: true, opacity: 0.3, depthWrite: false, clippingPlanes: [this.clip] })
      this.ghosts.add(new THREE.Mesh(triGeometry(g.positions), mat))
    }
    this.applyHeat()
    this.applyPose()
    this.applyDisplay()
    if (!this.fitted && r.parts.length) { this.fitted = true; this.view(this.lastView) }
    this.placeSection()
  }

  setPose(pose: Pose, explode = this.explode) {
    const swap = (pose === 'print') !== (this.pose === 'print') // print pose draws other meshes
    this.pose = pose
    this.explode = explode
    if (swap) { const last = this.last; this.last = null; this.setResult(last) } else this.applyPose()
    if (swap) this.frame(this.bounds())
  }

  /** Offsets for Print layout and Exploded; ghosts are in assembled pose, so both hide them. */
  private applyPose() {
    const boxes = this.meshes.map(m => {
      if (this.pose === 'print' && m.kind !== 'printed') return null
      // triGeometry cached it at build time; the pose only moves the mesh, never its geometry
      const b = m.mesh.geometry.boundingBox ?? (m.mesh.geometry.computeBoundingBox(), m.mesh.geometry.boundingBox)!
      return b.isEmpty() ? null : [b.min.toArray(), b.max.toArray()] as [number[], number[]]
    })
    const off = this.pose === 'print' ? bedLayout(boxes) : this.pose === 'exploded' ? explode(boxes, this.explode) : null
    this.meshes.forEach((m, i) => m.mesh.position.fromArray(off?.[i] ?? [0, 0, 0]))
    this.applyOverlays()
  }

  /** Replace part colours with per-vertex colours (r,g,b per vertex) by part name; null restores. */
  setHeat(heat: Map<string, Float32Array> | null) {
    this.heat = heat
    this.applyHeat()
    this.applyDisplay() // vertex colours (and PBR metals) follow whether a map is shown
  }

  private applyHeat() {
    for (const m of this.meshes) {
      const attr = m.mesh.geometry.getAttribute('color') as THREE.BufferAttribute
      const h = this.heat?.get(m.name)
      ;(attr.array as Float32Array).set(h && h.length === m.colors.length ? h : m.colors)
      attr.needsUpdate = true
    }
    this.dirty = true
  }

  /** The one colour every non-instance triangle of a part gets in the current colour mode (null for 'part'). */
  private flatColor(name: string): THREE.Color | null {
    switch (this.colorMode) {
      case 'single': return new THREE.Color('#b9b4ad')
      case 'random': return new THREE.Color().setHSL((hash(name) % 360) / 360, 0.55, 0.6)
      case 'material': return new THREE.Color(this.materialColors.get(name) ?? '#9aa3ad')
      default: return null
    }
  }

  /** Rewrite every part's colours in place after the palette or colour mode changed: geometry and
   *  materials stay, so switching themes doesn't rebuild the model. */
  private recolor() {
    const palette = this.colors?.palette ?? DEFAULT_PALETTE
    const look = LOOKS[this.look]
    const edgeTheme = this.colors?.edges ?? '#15171a'
    for (const m of this.meshes) {
      const base = m.explicit ? m.base : new THREE.Color(palette[m.index % palette.length])
      m.base = base
      for (let t = 0; t < m.tri.length; t++) {
        const c = m.tint[t] ?? base, at = 9 * t
        m.own[at] = m.own[at + 3] = m.own[at + 6] = c.r
        m.own[at + 1] = m.own[at + 4] = m.own[at + 7] = c.g
        m.own[at + 2] = m.own[at + 5] = m.own[at + 8] = c.b
      }
      const flat = this.flatColor(m.name)
      if (flat) for (let v = 0; v < m.colors.length; v += 3) { m.colors[v] = flat.r; m.colors[v + 1] = flat.g; m.colors[v + 2] = flat.b }
      else m.colors.set(m.own)
      const edgeColor = look.edges === 'palette' ? palette[m.index % palette.length] : look.edges === 'white' ? '#ffffff' : edgeTheme
      ;(m.edges.material as THREE.LineBasicMaterial).color.set(edgeColor)
      for (const o of m.mesh.children) if (o.userData.silhouette) ((o as THREE.Mesh).material as THREE.MeshBasicMaterial).color.set(edgeTheme)
    }
    this.applyHeat() // a heat map, if one is on, is written over the new colours
    this.applyDisplay() // material tints, cut faces and silhouettes
    this.dirty = true
  }

  /** Drop every cached bounds helper (the meshes they wrapped are going away). */
  private clearBoxHelpers() {
    for (const h of this.boxHelpers.values()) { this.boxes.remove(h); dispose(h) }
    this.boxHelpers.clear()
  }

  setDisplay(d: Display) {
    this.display = d
    this.applyDisplay()
  }

  private applyDisplay() {
    const d = this.display
    const fo = this.overlayFlags.faceOrientation
    const look = LOOKS[this.look]
    // a heatmap or an explicit colour mode is information: it shows even in a look that ignores part colours
    const info = !!this.heat || this.colorMode !== 'part'
    const colored = look.partColors || info
    for (const { mesh, edges, cap } of this.meshes) {
      // PBR parts have a material per finish
      for (const m of [mesh.material].flat() as THREE.MeshStandardMaterial[]) {
        // glass (the look, or a clear finish): see-through, so no depth writes
        const opacity: number = m.userData.opacity ?? look.opacity
        // face orientation (Blender): outward faces blue, faces seen from behind red
        m.vertexColors = !fo && colored
        // a map reads as colour, not as a metal's tinted reflection of the room
        if (m.userData.metalness !== undefined) m.metalness = info ? 0 : m.userData.metalness
        m.color.set(fo ? '#3b6fd6' : colored && look.partColors ? look.tint : colored ? '#ffffff' : look.tint)
        m.wireframe = d === 'wire'
        m.transparent = d === 'xray' || (opacity < 1 && !fo)
        m.opacity = d === 'xray' ? 0.3 : fo ? 1 : opacity
        m.depthWrite = !m.transparent
        m.side = d === 'xray' ? THREE.DoubleSide : THREE.FrontSide // x-ray shows inner walls too
        m.needsUpdate = true
      }
      ;(cap.material as THREE.MeshBasicMaterial).color.set(fo ? '#d43c3c' : this.colors?.cut ?? '#c8553d')
      edges.visible = d !== 'wire' && (this.overlayFlags.edges || !!look.forceEdges)
      cap.visible = d === 'solid' && (!!this.section || fo) // only needed where the model is cut open
      for (const o of mesh.children) if (o.userData.silhouette) o.visible = d === 'solid' && !fo
    }
    this.renderer.domElement.dataset.look = this.look // themes.css: the phosphor glow
    this.dirty = true
  }

  /** Draw the model in another look (a rebuild: smoothing and materials differ). */
  setLook(look: Look) {
    if (look === this.look || !LOOKS[look]) return
    this.look = look
    this.applyLights()
    const last = this.last
    this.last = null
    this.setResult(last)
  }

  /** The PBR look is lit by a room environment (IBL) with tone mapping, so the theme's lights go down
   *  to a fill and a soft headlight; every other look has no environment and the theme's lights as they are.
   *  Overlays (the Basic materials: edges, cut, selection, ghosts, measure) set toneMapped: false so theme colours stay exact. */
  private applyLights() {
    const pbr = !!LOOKS[this.look].pbr
    const [fill, key] = this.colors?.light ?? [1.4, 1.6]
    this.scene.environment = pbr ? environment(this.renderer) : null
    this.renderer.toneMapping = pbr ? THREE.NeutralToneMapping : THREE.NoToneMapping
    this.hemi.intensity = pbr ? fill * 0.15 : fill
    this.sun.intensity = pbr ? key * 0.5 : key
    this.dirty = true
  }

  /** Inverted hull: back faces pushed out along their normals by a constant number of pixels. */
  private silhouette(geo: THREE.BufferGeometry, color: string) {
    const m = new THREE.MeshBasicMaterial({ toneMapped: false, color, side: THREE.BackSide, clippingPlanes: [this.clip] })
    m.onBeforeCompile = sh => {
      Object.assign(sh.uniforms, this.outline)
      sh.vertexShader = sh.vertexShader
        .replace('#include <common>', '#include <common>\nuniform vec2 uRes;\nuniform float uWidth;')
        .replace('#include <project_vertex>', `#include <project_vertex>
          vec4 clipN = projectionMatrix * modelViewMatrix * vec4(normal, 0.0);
          if (dot(clipN.xy, clipN.xy) > 0.0) gl_Position.xy += normalize(clipN.xy) * uWidth * 2.0 / uRes * gl_Position.w;`)
    }
    m.customProgramCacheKey = () => 'silhouette'
    const o = new THREE.Mesh(geo, m)
    o.userData.silhouette = true
    o.renderOrder = -1
    return o
  }

  /** Cut the model with a plane across `axis`, `at` 0..1 of the way through its bounds. */
  setSection(s: Section | null) {
    this.section = s
    this.placeSection()
    this.applyDisplay()
  }

  private placeSection() {
    this.dirty = true
    const s = this.section
    if (!s) { this.clip.set(new THREE.Vector3(0, 0, -1), OFF); return }
    const i = 'xyz'.indexOf(s.axis)
    const box = this.bounds()
    const lo = box.min.getComponent(i), hi = box.max.getComponent(i)
    const at = lo + (hi - lo) * s.at
    // three keeps points where n·p + c ≥ 0: n = -axis keeps what's below `at`, flipped keeps what's above
    const n = new THREE.Vector3()
    n.setComponent(i, s.flip ? 1 : -1)
    this.clip.set(n, s.flip ? -at : at)
  }

  /** World position of a section plane along its axis, for readouts (the given one, which may be newer than ours). */
  sectionAt(s = this.section): number | null {
    if (!s) return null
    const i = 'xyz'.indexOf(s.axis)
    const box = this.bounds()
    return box.min.getComponent(i) + (box.max.getComponent(i) - box.min.getComponent(i)) * s.at
  }

  /** Show an .stl instead of the model; null goes back to the model. */
  showPreview(positions: Float32Array | null) {
    if (!positions && !this.preview) return
    if (this.preview) { dispose(this.preview); this.scene.remove(this.preview); this.preview = null }
    this.parts.visible = this.overlays.visible = !positions
    this.ghosts.visible = !positions && this.overlayFlags.ghosts
    this.boxes.visible = this.measureGroup.visible = !positions // they belong to the model, not the STL
    if (positions) {
      const geo = triGeometry(positions)
      const mesh = new THREE.Mesh(geo, new THREE.MeshStandardMaterial({ color: 0x9fb4c8, flatShading: true, roughness: 0.7, side: THREE.DoubleSide, clippingPlanes: [this.clip] }))
      mesh.add(new THREE.LineSegments(edgesOf(geo), new THREE.LineBasicMaterial({ toneMapped: false, color: this.colors?.edges ?? '#15171a', transparent: true, opacity: 0.55, clippingPlanes: [this.clip] })))
      this.preview = mesh
      this.scene.add(mesh)
    }
    this.view(this.lastView)
    this.placeSection()
  }

  /** Fit the camera to the next result (after opening another file). */
  refit() { this.fitted = false }

  setHighlight(positions: Float32Array | null) {
    if (this.highlightMesh) { dispose(this.highlightMesh); this.overlays.remove(this.highlightMesh); this.highlightMesh = null }
    this.dirty = true
    if (!positions?.length) return
    const geo = triGeometry(positions)
    const color = this.colors?.select ?? '#ff9f1c'
    const mesh = new THREE.Mesh(geo, new THREE.MeshBasicMaterial({ toneMapped: false, color, transparent: true, opacity: 0.35, depthTest: false, depthWrite: false, clippingPlanes: [this.clip] }))
    mesh.add(new THREE.LineSegments(edgesOf(geo), new THREE.LineBasicMaterial({ toneMapped: false, color, depthTest: false, clippingPlanes: [this.clip] })))
    mesh.renderOrder = 10
    this.highlightMesh = mesh
    this.overlays.add(mesh)
  }

  // Print layout is the bed: bought parts (vitamins) aren't printed
  private shows(m: PartMesh) { return !this.hidden.has(m.name) && (!this.isolated || this.isolated.has(m.name)) && (this.pose !== 'print' || m.kind === 'printed') }

  private applyVisibility() {
    for (const m of this.meshes) m.mesh.visible = this.shows(m)
    this.applyOverlays()
    this.dirty = true
  }

  /** Show every part again, including names from other files (Alt H). */
  showAll() {
    this.hidden.clear()
    this.applyVisibility()
  }

  setHidden(name: string, hide: boolean) {
    hide ? this.hidden.add(name) : this.hidden.delete(name)
    this.applyVisibility()
  }

  /** Local view: show only these parts (null: all) and frame them. */
  setIsolated(names: string[] | null) {
    const next = names?.length ? new Set(names) : null
    const cur = this.isolated
    if (next === cur || (next && cur && next.size === cur.size && [...next].every(n => cur.has(n)))) return
    this.isolated = next
    this.applyVisibility()
    this.frame(this.bounds())
  }

  /** Triangles of the part meshes that came from these instances, where they are drawn now (in any pose). */
  drawnTriangles(ids: Set<number>): Float32Array {
    const out: number[] = []
    for (const { mesh, tri } of this.meshes) {
      if (!mesh.visible) continue // e.g. a vitamin in print pose, never laid out on the bed
      const p = mesh.geometry.getAttribute('position').array, o = mesh.position.toArray()
      tri.forEach((id, t) => { if (ids.has(id)) for (let k = 0; k < 9; k++) out.push(p[9 * t + k] + o[k % 3]) })
    }
    return new Float32Array(out)
  }

  /** Frame these parts as drawn now (in any pose). */
  frameParts(names: string[]) {
    const box = new THREE.Box3()
    for (const m of this.meshes) if (names.includes(m.name) && m.mesh.visible) box.expandByObject(m.mesh)
    // a % ghost board has no triangles of its own: frame its ghost, drawn in the assembled pose only
    const ghost = (n: TreeNode) => {
      if (n.part && n.bbox && names.includes(n.part) && this.meshes.some(m => m.name === n.part && !m.tri.length && m.mesh.visible))
        box.union(new THREE.Box3(new THREE.Vector3(...n.bbox[0]), new THREE.Vector3(...n.bbox[1])))
      n.children.forEach(ghost)
    }
    if (this.pose === 'assembled' && this.last?.tree) ghost(this.last.tree)
    if (!box.isEmpty()) this.frame(box)
  }

  /** Name of the part a picked instance belongs to. */
  partOf(id: number) { return this.meshes.find(m => m.tri.includes(id))?.name ?? null }

  setOverlays(o: Overlays) {
    this.overlayFlags = o
    this.applyOverlays()
    this.applyDisplay()
  }

  private applyOverlays() {
    const o = this.overlayFlags
    this.grid.visible = o.grid
    this.axes.visible = o.axes
    this.ghosts.visible = o.ghosts && !this.preview && this.pose === 'assembled' // ghosts stay where they were placed
    // bounds helpers are kept alive and re-measured: a pose moves the part, not its geometry
    const color = this.colors?.palette[1] ?? '#5fa8d3'
    const want = new Set<THREE.Mesh>()
    if (o.bounds) for (const m of this.meshes) if (m.mesh.visible) want.add(m.mesh)
    for (const [mesh, h] of this.boxHelpers) if (!want.has(mesh)) { this.boxHelpers.delete(mesh); this.boxes.remove(h); dispose(h) }
    for (const mesh of want) {
      let h = this.boxHelpers.get(mesh)
      if (!h) { h = new THREE.BoxHelper(mesh, color); this.boxHelpers.set(mesh, h); this.boxes.add(h) }
      ;(h.material as THREE.LineBasicMaterial).color.set(color)
      h.update()
    }
    if (this.cogMark) { dispose(this.cogMark); this.boxes.remove(this.cogMark); this.cogMark = null }
    // the cog is of the assembly as placed: other poses move the parts away from it
    if (o.cog && this.cog && this.pose === 'assembled') {
      this.cogMark = cogMarker(this.cog, 0.04 * this.bounds().getSize(new THREE.Vector3()).length(), this.colors?.select ?? '#ff9f1c')
      this.boxes.add(this.cogMark)
    }
    this.dirty = true
  }

  setCog(c: number[] | null) {
    this.cog = c
    this.applyOverlays()
  }

  setColorMode(mode: ColorMode, materialColors?: Map<string, string>) {
    if (mode === this.colorMode && !materialColors) return
    this.colorMode = mode
    if (materialColors) this.materialColors = materialColors
    this.recolor() // the meshes keep their geometry; only the colour attribute changes
  }

  setFov(deg: number) {
    this.persp.fov = deg
    this.persp.updateProjectionMatrix()
    this.fitOrtho()
    this.dirty = true
  }

  bounds() {
    if (this.preview) return new THREE.Box3().setFromObject(this.preview)
    const box = new THREE.Box3()
    for (const m of this.meshes) if (m.mesh.visible) box.expandByObject(m.mesh)
    return box.isEmpty() ? new THREE.Box3(new THREE.Vector3(-10, -10, 0), new THREE.Vector3(10, 10, 10)) : box
  }

  // --- camera ------------------------------------------------------------------------

  lastView: View = 'iso'
  /** Orthographic projection on (Blender: numpad 5); axis views switch to it automatically. */
  get isOrtho() { return this.camera === this.ortho }

  private useCamera(cam: THREE.PerspectiveCamera | THREE.OrthographicCamera) {
    if (cam === this.camera) return
    // leaving ortho: zoom changed the apparent size, so move the perspective camera to match it
    if (this.camera === this.ortho && cam === this.persp) cam.position.copy(this.controls.target).addScaledVector(this.camera.position.clone().sub(this.controls.target), 1 / this.ortho.zoom)
    else cam.position.copy(this.camera.position)
    cam.up.copy(this.camera.up)
    cam.quaternion.copy(this.camera.quaternion)
    this.camera = cam
    this.controls.object = cam
    this.persp.remove(this.sun)
    this.ortho.remove(this.sun)
    cam.add(this.sun)
    this.fitOrtho()
    this.controls.update()
    this.dirty = true
  }

  /** Size the orthographic frustum to match what the perspective camera sees at the target. */
  private fitOrtho() {
    const { clientWidth: w, clientHeight: h } = this.el
    if (!w || !h) return
    const dist = this.camera.position.distanceTo(this.controls?.target ?? new THREE.Vector3())
    const halfH = Math.tan((this.persp.fov * Math.PI) / 360) * dist
    const aspect = w / h
    Object.assign(this.ortho, { left: -halfH * aspect, right: halfH * aspect, top: halfH, bottom: -halfH, zoom: this.camera === this.ortho ? this.ortho.zoom : 1 })
    this.ortho.updateProjectionMatrix()
  }

  toggleOrtho() {
    this.useCamera(this.isOrtho ? this.persp : this.ortho)
  }

  view(v: View) {
    this.lastView = v
    if (v !== 'iso') this.useCamera(this.ortho)
    else this.useCamera(this.persp)
    const box = this.bounds()
    this.frame(box, VIEWS[v])
    this.grid.scale.setScalar(Math.max(1, Math.ceil(box.getSize(new THREE.Vector3()).length() / 150)))
  }

  /** Point the camera at `box` from direction `setup` (default: the current direction). */
  frame(box: THREE.Box3, setup?: { dir: number[]; up: number[] }) {
    this.stopMomentum()
    const c = box.getCenter(new THREE.Vector3())
    const r = box.getSize(new THREE.Vector3()).length() || 20
    // clip planes fit the whole scene, so framing a small feature and zooming out doesn't cut the model
    const R = Math.max(r, this.bounds().getSize(new THREE.Vector3()).length() || 20)
    const dir = setup ? new THREE.Vector3(...setup.dir).normalize() : this.camera.position.clone().sub(this.controls.target).normalize()
    if (setup) this.camera.up.set(setup.up[0], setup.up[1], setup.up[2])
    this.controls.target.copy(c)
    this.camera.position.copy(c).addScaledVector(dir, r * 2.1)
    for (const cam of [this.persp, this.ortho]) {
      cam.near = r / 500
      cam.far = R * 100
    }
    this.ortho.zoom = 1
    this.fitOrtho()
    this.persp.updateProjectionMatrix()
    this.camera.lookAt(c)
    this.controls.update()
    this.dirty = true
  }

  /** Frame the selection (Blender: numpad .), or everything (Home). */
  frameSelected() {
    if (this.highlightMesh) this.frame(new THREE.Box3().setFromObject(this.highlightMesh))
    else this.frame(this.bounds())
  }

  /** Orbit by `deg` around the up axis (yaw) or the camera's right axis (pitch); numpad 4/6/8/2. */
  orbit(yawDeg: number, pitchDeg: number) {
    this.stopMomentum()
    const t = this.controls.target
    const offset = this.camera.position.clone().sub(t)
    offset.applyAxisAngle(new THREE.Vector3(0, 0, 1), (yawDeg * Math.PI) / 180)
    const right = new THREE.Vector3().crossVectors(offset, this.camera.up).normalize()
    offset.applyAxisAngle(right, (pitchDeg * Math.PI) / 180)
    this.camera.position.copy(t).add(offset)
    this.camera.lookAt(t)
    this.controls.update()
    this.dirty = true
  }

  /** Drop leftover orbit momentum, so a view snap isn't carried on by the last drag. */
  private stopMomentum() {
    this.controls.enableDamping = false
    this.controls.update()
    this.controls.enableDamping = true
  }

  setNavigation(n: Navigation) {
    this.navigation = n
    this.controls.mouseButtons = n === 'blender'
      ? { LEFT: null, MIDDLE: THREE.MOUSE.ROTATE, RIGHT: null }
      : { LEFT: THREE.MOUSE.ROTATE, MIDDLE: THREE.MOUSE.DOLLY, RIGHT: THREE.MOUSE.PAN }
  }

  /** Blender viewport keys. Returns true when handled. */
  key(e: KeyboardEvent): boolean {
    const ctrl = e.ctrlKey || e.metaKey
    // numpad keys, or the top-row digits as Blender's "emulate numpad"
    const k = e.code.startsWith('Numpad') ? e.code.slice(6) : /^Digit[0-9]$/.test(e.code) ? e.code.slice(5) : e.code
    const go = (v: View) => { this.view(v); return true }
    switch (k) {
      case '1': return go(ctrl ? 'back' : 'front')
      case '3': return go(ctrl ? 'left' : 'right')
      case '7': return go(ctrl ? 'bottom' : 'top')
      case '0': return go('iso')
      case '5': this.toggleOrtho(); return true
      case '4': this.orbit(-15, 0); return true
      case '6': this.orbit(15, 0); return true
      case '8': this.orbit(0, 15); return true
      case '2': this.orbit(0, -15); return true
      case 'Decimal': case 'Period': this.frameSelected(); return true
      case 'Home': this.frame(this.bounds()); return true
    }
    return false
  }

  // --- agent snapshots ---------------------------------------------------------------

  private snapRenderer: THREE.WebGLRenderer | null = null

  /** Labeled grid of views (iso, front, top, right) as base64 PNG, for the agent. */
  snapshot(views: string[]): string | null {
    if (!this.meshes.length) return null
    // the agent sees the model, not the user's view state: assembled, solid, uncut, own colours, no selection or preview
    const { preview, pose } = this
    const background = this.scene.background
    const environment = this.scene.environment
    const hemi = this.hemi.intensity
    const clipNormal = this.clip.normal.clone(), clipConstant = this.clip.constant
    const partsVisible = this.parts.visible, overlaysVisible = this.overlays.visible
    const boxesVisible = this.boxes.visible, measureVisible = this.measureGroup.visible
    const ghostsVisible = this.ghosts.visible
    const highlightVisible = this.highlightMesh?.visible
    if (preview) { preview.visible = false; this.parts.visible = this.overlays.visible = true }
    this.preview = null
    // ghosts are drawn in the assembled pose, so they belong in the snapshot whatever pose the user is in
    this.ghosts.visible = this.overlayFlags.ghosts && !preview
    // print pose draws other geometry, so it is the one case that needs one rebuild; exploded is only offsets
    const swappedPose = pose === 'print'
    if (swappedPose) { this.pose = 'assembled'; const last = this.last; this.last = null; this.setResult(last) }
    const meshes = this.meshes
    const saved = meshes.map(m => ({
      material: m.mesh.material,
      edgeMaterial: m.edges.material,
      position: m.mesh.position.clone(),
      visible: m.mesh.visible,
      edges: m.edges.visible,
      cap: m.cap.visible,
      silhouettes: m.mesh.children.filter(o => o.userData.silhouette).map(o => [o, o.visible] as const),
    }))
    // one plain material for every part, instead of rebuilding each part's materials for the plain look
    const plain = new THREE.MeshStandardMaterial({ vertexColors: true, flatShading: true, roughness: 0.75, metalness: 0.05, clippingPlanes: [this.clip] })
    const edge = new THREE.LineBasicMaterial({ toneMapped: false, color: this.colors?.edges ?? '#15171a', transparent: true, opacity: 0.55, clippingPlanes: [this.clip] })
    try {
      this.clip.set(new THREE.Vector3(0, 0, -1), OFF) // uncut
      this.scene.environment = null // the plain look has no room environment
      this.hemi.intensity = this.colors?.light[0] ?? 1.4
      this.scene.background = new THREE.Color(this.darkTheme ? '#1b1d21' : '#e9ecf1')
      if (this.highlightMesh) this.highlightMesh.visible = false
      this.boxes.visible = this.measureGroup.visible = false
      for (const m of meshes) {
        m.mesh.material = plain
        m.edges.material = edge // the standard look's feature edges, whatever the user's look
        m.mesh.visible = true
        m.mesh.position.set(0, 0, 0) // the assembled pose: no exploded/bed offsets
        m.edges.visible = true
        m.cap.visible = false
        for (const o of m.mesh.children) if (o.userData.silhouette) o.visible = false
        const attr = m.mesh.geometry.getAttribute('color') as THREE.BufferAttribute
        ;(attr.array as Float32Array).set(m.own) // the model's own colours, whatever the colour mode
        attr.needsUpdate = true
      }
      return this.drawViews(views)
    } finally {
      this.clip.normal.copy(clipNormal)
      this.clip.constant = clipConstant
      this.scene.environment = environment
      this.hemi.intensity = hemi
      this.scene.background = background
      meshes.forEach((m, i) => {
        const s = saved[i]
        m.mesh.material = s.material
        m.edges.material = s.edgeMaterial
        m.mesh.position.copy(s.position)
        m.mesh.visible = s.visible
        m.edges.visible = s.edges
        m.cap.visible = s.cap
        for (const [o, visible] of s.silhouettes) o.visible = visible
        const attr = m.mesh.geometry.getAttribute('color') as THREE.BufferAttribute
        attr.needsUpdate = true
      })
      plain.dispose()
      edge.dispose()
      if (this.highlightMesh) this.highlightMesh.visible = highlightVisible ?? true
      this.boxes.visible = boxesVisible
      this.measureGroup.visible = measureVisible
      this.preview = preview
      if (preview) { preview.visible = true; this.parts.visible = partsVisible; this.overlays.visible = overlaysVisible }
      this.applyHeat() // restore the colour attribute (a heat map, or the current colours)
      if (swappedPose) { this.pose = pose; const last = this.last; this.last = null; this.setResult(last) } // without setPose's frame(): the user's camera stays
      this.applyOverlays() // bounds helpers follow the restored pose
      this.ghosts.visible = ghostsVisible
      this.dirty = true
    }
  }

  private drawViews(views: string[]): string {
    const S = 512
    let r = this.snapRenderer
    if (!r) {
      r = new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true })
      // the same context recovery as the main canvas: allow restore, then redraw
      r.domElement.addEventListener('webglcontextlost', e => e.preventDefault())
      r.domElement.addEventListener('webglcontextrestored', () => { this.dirty = true })
      this.snapRenderer = r
    }
    r.setPixelRatio(1)
    r.setSize(S, S, false)
    r.localClippingEnabled = true
    const cols = views.length > 1 ? 2 : 1
    const out = document.createElement('canvas')
    out.width = S * cols
    out.height = S * Math.ceil(views.length / cols)
    const ctx = out.getContext('2d')!
    const box = this.bounds()
    const c = box.getCenter(new THREE.Vector3())
    const size = box.getSize(new THREE.Vector3())
    const rad = Math.max(size.length() / 2, 1)
    // lit the same way whatever the user's camera is doing: their camera's sun stays off
    const light = new THREE.DirectionalLight(0xffffff, 1.6)
    light.target.position.copy(c)
    this.scene.add(light, light.target)
    this.sun.visible = false
    const LABEL: Record<string, string> = { iso: 'iso', front: 'front (looking +Y)', top: 'top (looking -Z)', right: 'right (looking -X)' }
    views.forEach((v, i) => {
      const s = VIEWS[v as View] ?? VIEWS.iso
      const cam = v === 'iso'
        ? new THREE.PerspectiveCamera(35, 1, rad / 100, rad * 100)
        : new THREE.OrthographicCamera(-rad * 1.1, rad * 1.1, rad * 1.1, -rad * 1.1, rad / 100, rad * 100)
      cam.up.set(s.up[0], s.up[1], s.up[2])
      // far enough that the bounding sphere fits the perspective frustum with a margin
      const dist = v === 'iso' ? (rad / Math.sin((17.5 * Math.PI) / 180)) * 1.15 : rad * 3
      cam.position.copy(c).addScaledVector(new THREE.Vector3(...s.dir).normalize(), dist)
      cam.lookAt(c)
      light.position.copy(cam.position)
      r.render(this.scene, cam)
      const x = (i % cols) * S, y = Math.floor(i / cols) * S
      ctx.drawImage(r.domElement, x, y)
      ctx.fillStyle = '#e8e8e8'
      ctx.font = '600 18px system-ui, sans-serif'
      ctx.fillText(LABEL[v] ?? v, x + 10, y + 26)
    })
    this.scene.remove(light, light.target)
    this.sun.visible = true
    ctx.font = '15px system-ui, sans-serif'
    ctx.fillStyle = '#bbb'
    ctx.fillText(`model ${size.toArray().map(n => +n.toFixed(2)).join(' × ')} mm · axes: X red, Y green, Z blue`, 10, out.height - 12)
    return out.toDataURL('image/png').split(',')[1]
  }

  setMeasuring(on: boolean) {
    this.measuring = on
    if (!on) this.setMeasure(null)
  }

  private setMeasure(m: Measure | null) {
    this.measure = m
    for (const c of this.measureGroup.children) dispose(c)
    this.measureGroup.clear()
    this.dirty = true
    this.onMeasure(m)
    if (!m) return
    const r = (this.bounds().getSize(new THREE.Vector3()).length() || 20) / 160
    const mat = new THREE.MeshBasicMaterial({ toneMapped: false, color: this.colors?.palette[1] ?? '#5fa8d3', depthTest: false })
    const pts = [m.a, ...(m.b ? [m.b] : [])].map(p => new THREE.Vector3(...p))
    for (const p of pts) {
      const dot = new THREE.Mesh(new THREE.SphereGeometry(r, 12, 8), mat.clone())
      dot.position.copy(p)
      dot.renderOrder = 20
      this.measureGroup.add(dot)
    }
    if (pts.length === 2) {
      const line = new THREE.Line(new THREE.BufferGeometry().setFromPoints(pts), new THREE.LineBasicMaterial({ toneMapped: false, color: mat.color, depthTest: false }))
      line.renderOrder = 20
      this.measureGroup.add(line)
    }
  }

  /** The visible, uncut surface point under a pointer event, with what was hit. */
  private hitAt(e: PointerEvent) {
    const rect = this.renderer.domElement.getBoundingClientRect()
    const ndc = new THREE.Vector2(((e.clientX - rect.left) / rect.width) * 2 - 1, -((e.clientY - rect.top) / rect.height) * 2 + 1)
    const ray = new THREE.Raycaster()
    ray.setFromCamera(ndc, this.camera)
    const visible = this.meshes.filter(m => m.mesh.visible)
    // ignore geometry the section plane has cut away; the red cut faces (back faces) pick their part
    const targets = visible.flatMap(m => (this.section ? [m.mesh, m.cap] : [m.mesh]))
    const hit = ray.intersectObjects(targets, false).find(h => this.clip.distanceToPoint(h.point) >= 0)
    return { hit, visible }
  }

  private pick(e: PointerEvent) {
    if (this.preview) return
    const { hit, visible } = this.hitAt(e)
    if (this.measuring) {
      if (!hit) return
      const p = hit.point.toArray() as [number, number, number]
      // first click starts, second finishes, a third starts over
      this.setMeasure(this.measure && !this.measure.b ? { a: this.measure.a, b: p } : { a: p, b: null })
      return
    }
    if (!hit || hit.faceIndex == null) return this.onPick(null)
    const owner = visible.find(m => m.mesh === hit.object || m.cap === hit.object)!
    const id = owner.tri[hit.faceIndex]
    this.onPick(id >= 0 ? id : null)
  }
}

const hash = (s: string) => { let h = 0; for (const c of s) h = (Math.imul(h, 31) + c.charCodeAt(0)) >>> 0; return h }

/** Colour of each instance: its nearest color()/part() colour, else its nearest material()'s finish colour.
 *  The two are inherited apart so an explicit colour tints a finish whichever is nested inside the other. */
export function instanceColors(tree: TreeNode | null): Map<number, THREE.Color> {
  const out = new Map<number, THREE.Color>()
  const visit = (n: TreeNode, col: THREE.Color | null, fin: THREE.Color | null) => {
    col = (n.color !== undefined ? parseColor(n.color) : null) ?? col
    fin = (n.material ? parseColor(FINISHES[n.material].color) : null) ?? fin
    const c = col ?? fin
    if (c) out.set(n.id, c)
    n.children.forEach(k => visit(k, col, fin))
  }
  if (tree) visit(tree, null, null)
  return out
}

/** Centre-of-gravity mark: three axis lines and a ball, drawn over the model. */
function cogMarker(at: number[], r: number, color: string) {
  const mat = { toneMapped: false, depthTest: false, depthWrite: false, color }
  const axes = new THREE.BufferGeometry().setAttribute('position', new THREE.Float32BufferAttribute([-r, 0, 0, r, 0, 0, 0, -r, 0, 0, r, 0, 0, 0, -r, 0, 0, r], 3))
  const g = new THREE.Group().add(new THREE.LineSegments(axes, new THREE.LineBasicMaterial(mat)), new THREE.Mesh(new THREE.SphereGeometry(r / 4, 16, 12), new THREE.MeshBasicMaterial(mat)))
  g.children.forEach(c => { c.renderOrder = 11 })
  g.position.fromArray(at)
  return g
}

function dispose(o: THREE.Object3D) {
  o.traverse(x => {
    const m = x as THREE.Mesh
    m.geometry?.dispose()
    const mat = m.material as THREE.Material | THREE.Material[] | undefined
    if (Array.isArray(mat)) mat.forEach(y => y.dispose())
    else mat?.dispose()
  })
}
