// three.js viewport: parts colored per instance, click-to-pick, highlight + ghost overlays.
import * as THREE from 'three'
import { OrbitControls } from 'three/addons/controls/OrbitControls.js'
import type { EvalResult, TreeNode } from '../kernel/run'

const PALETTE = ['#f2c14e', '#5fa8d3', '#e07a5f', '#81b29a', '#b388eb', '#f4a261']
export type View = 'iso' | 'front' | 'top' | 'right'

function parseColor(c: unknown): THREE.Color | null {
  if (typeof c === 'string') {
    const name = c.toLowerCase() as keyof typeof THREE.Color.NAMES
    if (name in THREE.Color.NAMES) return new THREE.Color(THREE.Color.NAMES[name])
    return /^#([0-9a-f]{3}){1,2}$/i.test(c) ? new THREE.Color(c) : null
  }
  if (Array.isArray(c) && c.length >= 3 && c.every(x => typeof x === 'number')) return new THREE.Color(c[0], c[1], c[2])
  return null
}

function triGeometry(positions: Float32Array) {
  const g = new THREE.BufferGeometry()
  g.setAttribute('position', new THREE.BufferAttribute(positions, 3))
  g.computeBoundingBox()
  g.computeBoundingSphere()
  return g
}

export class Viewport {
  renderer = new THREE.WebGLRenderer({ antialias: true })
  scene = new THREE.Scene()
  camera = new THREE.PerspectiveCamera(40, 1, 0.1, 1e5)
  controls: OrbitControls
  grid = new THREE.GridHelper(200, 20, 0x555a63, 0x33363c)
  parts = new THREE.Group()
  overlays = new THREE.Group()
  highlightMesh: THREE.Mesh | null = null
  meshes: { mesh: THREE.Mesh; tri: Int32Array; name: string }[] = []
  hidden = new Set<string>()
  private fitted = false
  private down = { x: 0, y: 0 }

  constructor(private el: HTMLElement, private onPick: (id: number | null) => void) {
    this.renderer.setPixelRatio(devicePixelRatio)
    el.appendChild(this.renderer.domElement)
    this.scene.background = new THREE.Color(0x1b1d21)
    this.camera.up.set(0, 0, 1) // OpenSCAD is Z-up
    this.camera.position.set(120, -160, 110)
    this.controls = new OrbitControls(this.camera, this.renderer.domElement)
    this.controls.enableDamping = true
    this.scene.add(new THREE.HemisphereLight(0xffffff, 0x404050, 1.4))
    const sun = new THREE.DirectionalLight(0xffffff, 1.6)
    sun.position.set(1, -1.2, 2)
    this.camera.add(sun)
    this.scene.add(this.camera)
    this.grid.rotation.x = Math.PI / 2
    this.scene.add(this.grid, new THREE.AxesHelper(20), this.parts, this.overlays)

    const canvas = this.renderer.domElement
    canvas.addEventListener('pointerdown', e => { this.down = { x: e.clientX, y: e.clientY } })
    canvas.addEventListener('pointerup', e => {
      if (Math.hypot(e.clientX - this.down.x, e.clientY - this.down.y) < 4) this.pick(e)
    })
    new ResizeObserver(() => this.resize()).observe(el)
    this.resize()
    this.renderer.setAnimationLoop(() => { this.controls.update(); this.renderer.render(this.scene, this.camera) })
  }

  resize() {
    const { clientWidth: w, clientHeight: h } = this.el
    if (!w || !h) return
    this.renderer.setSize(w, h)
    this.camera.aspect = w / h
    this.camera.updateProjectionMatrix()
  }

  private last: EvalResult | null = null

  /** Show a result; null clears the view (e.g. a newly opened file that doesn't evaluate). */
  setResult(r: EvalResult | null) {
    if (r === this.last) return
    this.last = r
    const colors = instanceColors(r?.tree ?? null)
    for (const c of [...this.parts.children, ...this.overlays.children]) dispose(c)
    this.parts.clear()
    this.overlays.clear()
    this.highlightMesh = null
    this.meshes = []
    if (!r) return
    r.parts.forEach((p, i) => {
      const geo = triGeometry(p.positions)
      const base = parseColor(p.color) ?? new THREE.Color(PALETTE[i % PALETTE.length])
      const col = new Float32Array(p.positions.length)
      for (let t = 0; t < p.tri.length; t++) {
        const c = colors.get(p.tri[t]) ?? base
        for (let k = 0; k < 3; k++) col.set([c.r, c.g, c.b], 9 * t + 3 * k)
      }
      geo.setAttribute('color', new THREE.BufferAttribute(col, 3))
      const mesh = new THREE.Mesh(geo, new THREE.MeshStandardMaterial({ vertexColors: true, flatShading: true, roughness: 0.75, metalness: 0.05 }))
      mesh.add(new THREE.LineSegments(new THREE.EdgesGeometry(geo, 25), new THREE.LineBasicMaterial({ color: 0x15171a, transparent: true, opacity: 0.55 })))
      mesh.visible = !this.hidden.has(p.name)
      this.parts.add(mesh)
      this.meshes.push({ mesh, tri: p.tri, name: p.name })
    })
    for (const g of r.ghosts) {
      const mat = g.mod === '%'
        ? new THREE.MeshBasicMaterial({ color: 0x9aa0a6, transparent: true, opacity: 0.18, depthWrite: false })
        : new THREE.MeshBasicMaterial({ color: 0xff5fa2, transparent: true, opacity: 0.3, depthWrite: false })
      this.overlays.add(new THREE.Mesh(triGeometry(g.positions), mat))
    }
    if (!this.fitted && r.parts.length) { this.fitted = true; this.view('iso') }
  }

  /** Fit the camera to the next result (after opening another file). */
  refit() { this.fitted = false }

  setHighlight(positions: Float32Array | null) {
    if (this.highlightMesh) { dispose(this.highlightMesh); this.overlays.remove(this.highlightMesh); this.highlightMesh = null }
    if (!positions?.length) return
    const geo = triGeometry(positions)
    const mesh = new THREE.Mesh(geo, new THREE.MeshBasicMaterial({ color: 0xff9f1c, transparent: true, opacity: 0.35, depthTest: false, depthWrite: false }))
    mesh.add(new THREE.LineSegments(new THREE.EdgesGeometry(geo, 25), new THREE.LineBasicMaterial({ color: 0xff9f1c, depthTest: false })))
    mesh.renderOrder = 10
    this.highlightMesh = mesh
    this.overlays.add(mesh)
  }

  setHidden(name: string, hide: boolean) {
    hide ? this.hidden.add(name) : this.hidden.delete(name)
    for (const m of this.meshes) if (m.name === name) m.mesh.visible = !hide
  }

  bounds() {
    const box = new THREE.Box3()
    for (const m of this.meshes) if (m.mesh.visible) box.expandByObject(m.mesh)
    return box.isEmpty() ? new THREE.Box3(new THREE.Vector3(-10, -10, 0), new THREE.Vector3(10, 10, 10)) : box
  }

  view(v: View) {
    const box = this.bounds()
    const c = box.getCenter(new THREE.Vector3())
    const r = box.getSize(new THREE.Vector3()).length() || 20
    const dir = { iso: [1, -1.3, 0.9], front: [0, -1, 0], top: [0, -0.0001, 1], right: [1, 0, 0] }[v]
    const d = new THREE.Vector3(...dir).normalize().multiplyScalar(r * 2.1)
    this.controls.target.copy(c)
    this.camera.position.copy(c).add(d)
    this.camera.near = r / 500
    this.camera.far = r * 100
    this.camera.updateProjectionMatrix()
    this.grid.scale.setScalar(Math.max(1, Math.ceil(r / 150)))
  }

  private snapRenderer: THREE.WebGLRenderer | null = null

  /** Labeled grid of views (iso, front, top, right) as base64 PNG, for the agent. */
  snapshot(views: string[]): string | null {
    if (!this.meshes.length) return null
    // the agent sees the model, not the user's view state: all parts, no selection overlay
    for (const m of this.meshes) m.mesh.visible = true
    if (this.highlightMesh) this.highlightMesh.visible = false
    try {
      return this.drawViews(views)
    } finally {
      for (const m of this.meshes) m.mesh.visible = !this.hidden.has(m.name)
      if (this.highlightMesh) this.highlightMesh.visible = true
    }
  }

  private drawViews(views: string[]): string {
    const S = 512
    const r = (this.snapRenderer ??= new THREE.WebGLRenderer({ antialias: true, preserveDrawingBuffer: true }))
    r.setPixelRatio(1)
    r.setSize(S, S, false)
    const cols = views.length > 1 ? 2 : 1
    const out = document.createElement('canvas')
    out.width = S * cols
    out.height = S * Math.ceil(views.length / cols)
    const ctx = out.getContext('2d')!
    const box = this.bounds()
    const c = box.getCenter(new THREE.Vector3())
    const size = box.getSize(new THREE.Vector3())
    const rad = Math.max(size.length() / 2, 1)
    const light = new THREE.DirectionalLight(0xffffff, 1.6)
    this.scene.add(light)
    const SETUP: Record<string, { dir: number[]; up: number[]; label: string }> = {
      iso: { dir: [1, -1.3, 0.9], up: [0, 0, 1], label: 'iso' },
      front: { dir: [0, -1, 0], up: [0, 0, 1], label: 'front (looking +Y)' },
      top: { dir: [0, 0, 1], up: [0, 1, 0], label: 'top (looking -Z)' },
      right: { dir: [1, 0, 0], up: [0, 0, 1], label: 'right (looking -X)' },
    }
    views.forEach((v, i) => {
      const s = SETUP[v] ?? SETUP.iso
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
      ctx.fillText(s.label, x + 10, y + 26)
    })
    this.scene.remove(light)
    ctx.font = '15px system-ui, sans-serif'
    ctx.fillStyle = '#bbb'
    ctx.fillText(`model ${size.toArray().map(n => +n.toFixed(2)).join(' × ')} mm · axes: X red, Y green, Z blue`, 10, out.height - 12)
    return out.toDataURL('image/png').split(',')[1]
  }

  private pick(e: PointerEvent) {
    const rect = this.renderer.domElement.getBoundingClientRect()
    const ndc = new THREE.Vector2(((e.clientX - rect.left) / rect.width) * 2 - 1, -((e.clientY - rect.top) / rect.height) * 2 + 1)
    const ray = new THREE.Raycaster()
    ray.setFromCamera(ndc, this.camera)
    const visible = this.meshes.filter(m => m.mesh.visible)
    const hit = ray.intersectObjects(visible.map(m => m.mesh), false)[0]
    if (!hit || hit.faceIndex == null) return this.onPick(null)
    const owner = visible.find(m => m.mesh === hit.object)!
    const id = owner.tri[hit.faceIndex]
    this.onPick(id >= 0 ? id : null)
  }
}

/** Color of each instance: its nearest color()/part() ancestor. */
function instanceColors(tree: TreeNode | null): Map<number, THREE.Color> {
  const out = new Map<number, THREE.Color>()
  const visit = (n: TreeNode, inherited: THREE.Color | null) => {
    const own = n.color !== undefined ? parseColor(n.color) : null
    const c = own ?? inherited
    if (c) out.set(n.id, c)
    n.children.forEach(k => visit(k, c))
  }
  if (tree) visit(tree, null)
  return out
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
