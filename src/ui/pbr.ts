// The 3D view's PBR look: three.js materials for the render finishes of analysis/materials.ts
// (material("brass") in code), the room environment they reflect, and the Materials area's previews.
import * as THREE from 'three'
import { RoomEnvironment } from 'three/addons/environments/RoomEnvironment.js'
import { FINISHES, FINISH_IDS } from '../analysis/materials'
import type { TreeNode } from '../kernel/run'

/** Each instance's finish: its nearest material()/part(.., material) ancestor's (like instance colours). */
export function instanceFinishes(tree: TreeNode | null): Map<number, string> {
  const out = new Map<number, string>()
  const visit = (n: TreeNode, f: string | undefined) => {
    f = n.material ?? f
    if (f) out.set(n.id, f)
    n.children.forEach(k => visit(k, f))
  }
  if (tree) visit(tree, undefined)
  return out
}

/** Geometry groups (in vertices, for a non-indexed triangle mesh) from a material index per triangle: one
 *  per run of equal neighbours. Triangles are never reordered: picking, colours and heatmaps index them in place.
 *  ponytail: a draw call per run. Manifold keeps each primitive's triangles together, so runs ≈ primitives whose
 *  neighbour has another finish; a part alternating finishes primitive by primitive pays a draw call each.
 *  Upgrade: draw a copy sorted by finish and map faceIndex back through the permutation. */
export function runs(index: ArrayLike<number>) {
  const out: { start: number; count: number; materialIndex: number }[] = []
  for (let t = 0; t < index.length; t++) {
    const last = out[out.length - 1]
    if (last?.materialIndex === index[t]) last.count += 3
    else out.push({ start: 3 * t, count: 3, materialIndex: index[t] })
  }
  return out
}

/** Glass: where the surface turns away from the eye it brightens and goes opaque (Fresnel). */
export function glassRim(m: THREE.MeshStandardMaterial) {
  m.onBeforeCompile = sh => {
    sh.fragmentShader = sh.fragmentShader.replace('#include <opaque_fragment>', `
      float rim = pow(1.0 - abs(dot(normalize(normal), normalize(vViewPosition))), 2.5);
      outgoingLight = mix(outgoingLight, vec3(1.0), rim * 0.65);
      diffuseColor.a = mix(diffuseColor.a, 1.0, rim * 0.75);
      #include <opaque_fragment>`)
  }
  m.customProgramCacheKey = () => 'glass-rim'
}

/** A finish as a physical material, white over the vertex colours (which carry the finish's or an explicit
 *  colour); null is the neutral plastic for triangles without one.
 *  ponytail: clear finishes are alpha-blended (no refraction, reflections fade with opacity), not `transmission`:
 *  the canvas is transparent over the theme's CSS background and transmission samples only the opaque three.js
 *  scene, so a clear part would show the clear colour or black instead of the page. Upgrade: transmission when
 *  the theme gives the scene an opaque background. */
export function makeFinishMaterial(id: string | null, clippingPlanes: THREE.Plane[] = []) {
  const f = id ? FINISHES[id] : undefined
  const opacity = f?.opacity ?? 1
  const m = new THREE.MeshPhysicalMaterial({
    color: '#ffffff', vertexColors: true, clippingPlanes,
    roughness: f?.roughness ?? 0.5, metalness: f?.metalness ?? 0, clearcoat: f?.clearcoat ?? 0, clearcoatRoughness: 0.08,
    opacity, transparent: opacity < 1, depthWrite: opacity >= 1,
  })
  // the viewport's display modes put these back after x-ray or a heatmap
  m.userData.opacity = opacity
  m.userData.metalness = m.metalness
  if (opacity < 1) glassRim(m)
  return m
}

// one PMREM room per renderer (a GL context can't share textures)
const envs = new WeakMap<THREE.WebGLRenderer, THREE.WebGLRenderTarget>()
/** The room the PBR look reflects, built on first use for this renderer. */
export function environment(r: THREE.WebGLRenderer): THREE.Texture {
  let t = envs.get(r)
  if (!t) {
    const pmrem = new THREE.PMREMGenerator(r)
    const room = new RoomEnvironment()
    t = pmrem.fromScene(room, 0.04)
    room.dispose()
    pmrem.dispose()
    envs.set(r, t)
  }
  return t.texture
}
export function dropEnvironment(r: THREE.WebGLRenderer) {
  envs.get(r)?.dispose()
  envs.delete(r)
}

let shots: Record<string, string | null> | null = null
/** Each finish on a sphere over a checker disc (so clear reads as clear), as PNG data URLs. All of them are
 *  drawn once with one throwaway renderer, then its GL context is freed; without WebGL they are null and
 *  the caller shows a flat swatch. */
export function finishPreviews(): Record<string, string | null> {
  if (shots) return shots
  shots = Object.fromEntries(FINISH_IDS.map(id => [id, null]))
  const junk: { dispose(): void }[] = []
  let r: THREE.WebGLRenderer | null = null
  try {
    r = new THREE.WebGLRenderer({ antialias: true, alpha: true, preserveDrawingBuffer: true })
    r.setPixelRatio(devicePixelRatio)
    r.setSize(160, 160, false)
    r.toneMapping = THREE.NeutralToneMapping
    const scene = new THREE.Scene()
    scene.environment = environment(r)
    const key = new THREE.DirectionalLight(0xffffff, 1.2)
    key.position.set(2, 3, 4)
    const cam = new THREE.PerspectiveCamera(30, 1, 0.1, 20)
    cam.position.set(0, 0.5, 4.4)
    cam.lookAt(0, 0, 0)
    const n = 8, px = new Uint8Array(n * n * 4)
    for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) { const v = (x + y) % 2 ? 215 : 60; px.set([v, v, v, 255], 4 * (y * n + x)) }
    const tex = new THREE.DataTexture(px, n, n)
    tex.magFilter = THREE.NearestFilter
    tex.colorSpace = THREE.SRGBColorSpace
    tex.needsUpdate = true
    const disc = new THREE.Mesh(new THREE.CircleGeometry(1.35, 48), new THREE.MeshBasicMaterial({ map: tex }))
    disc.position.z = -1.5
    const ball = new THREE.Mesh(new THREE.SphereGeometry(1, 64, 32))
    junk.push(tex, disc.geometry, disc.material, ball.geometry)
    scene.add(key, disc, ball)
    for (const id of FINISH_IDS) {
      const m = makeFinishMaterial(id)
      m.vertexColors = false // a bare sphere has no colour attribute (it would draw black)
      m.color.set(FINISHES[id].color)
      ball.material = m
      junk.push(m)
      r.render(scene, cam)
      shots[id] = r.domElement.toDataURL('image/png')
    }
  } catch { /* no WebGL: swatches */ }
  junk.forEach(j => j.dispose())
  if (r) { dropEnvironment(r); r.dispose(); r.forceContextLoss() }
  return shots
}
