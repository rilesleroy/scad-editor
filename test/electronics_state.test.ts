import { expect, test, vi } from 'vitest'

vi.mock('../src/ui/store', async () => {
  const { signal } = await import('@preact/signals')
  return {
  isModel: (p: string | null | undefined) => !!p && /\.scad$/i.test(p),
    active: signal(null), boards: new Map(), schematics: new Map(), docsRev: signal(0), files: signal([]),
    highlight: signal([]), open: () => {}, shown: signal(null), text: signal(''), writeFile: async () => {}, createFile: async () => {},
  }
})
vi.mock('../src/ui/areas', () => ({ findAreas: () => [], toggleArea: () => {} }))
vi.mock('../src/ui/enclosure', () => ({ enclosurePath: () => '', enclosureSource: () => '', LIB: '', PCB_LIB: '' }))

// a KiCad 5 board stating its limits in (setup)
const board = (track: number) => `(kicad_pcb (version 20171130) (host pcbnew 5.1)
  (general (thickness 1.6))
  (layers (0 F.Cu signal) (31 B.Cu signal) (44 Edge.Cuts user))
  (setup (trace_min ${track}) (via_min_drill 0.4))
  (net 0 "")
  (gr_line (start 0 0) (end 10 0) (layer Edge.Cuts) (width 0.05))
  (gr_line (start 10 0) (end 10 10) (layer Edge.Cuts) (width 0.05))
  (gr_line (start 10 10) (end 0 10) (layer Edge.Cuts) (width 0.05))
  (gr_line (start 0 10) (end 0 0) (layer Edge.Cuts) (width 0.05))
)`

test('board (setup) rules apply when the text loads after the file list, and follow disk edits', async () => {
  const store: any = await import('../src/ui/store')
  const st = await import('../src/electronics/state')
  // refreshTree order: files first, then the board text, then docsRev++
  store.files.value = ['a.kicad_pcb']
  store.boards.set('a.kicad_pcb', board(0.25))
  store.docsRev.value++
  expect(st.rules.value.minTrack).toBe(0.25)
  expect(st.rules.value.minDrill).toBe(0.4)
  // onFileEvent: the board changes on disk, boardPath stays the same
  store.boards.set('a.kicad_pcb', board(0.3))
  store.docsRev.value++
  expect(st.rules.value.minTrack).toBe(0.3)
})

const node = (id: number, label: string, children: any[] = []) => ({ id, label, children })
const tree = (...kids: any[]) => ({ seq: 1, result: { tree: node(0, 'root', kids) } })
const tick = () => new Promise<void>(r => queueMicrotask(r))

test('cross-probe: 3D deselect clears the part, re-picking re-highlights, unmodelled refs clear 3D', async () => {
  const store: any = await import('../src/ui/store')
  const st = await import('../src/electronics/state')
  store.shown.value = tree(node(1, 'pcb_part("U1", 0.5)', [node(2, 'cube')]), node(3, 'pcb_part("R1")', [node(4, 'cube')]), node(5, 'cube()'))
  st.selectedRef.value = 'U1'
  expect(store.highlight.value).toEqual([1])
  // click empty space in 3D, then U1 again in the PCB
  store.highlight.value = []; await tick()
  expect(st.selectedRef.value).toBe(null)
  st.selectedRef.value = 'U1'
  expect(store.highlight.value).toEqual([1])
  // a non-part pick in 3D deselects too
  store.highlight.value = [5]; await tick()
  expect(st.selectedRef.value).toBe(null)
  // a child picked in 3D selects its part
  store.highlight.value = [4]; await tick()
  expect(st.selectedRef.value).toBe('R1')
  // a ref the model lacks: 3D drops the stale highlight, the ref survives evals and cursor moves
  st.selectedRef.value = 'C9'
  expect(store.highlight.value).toEqual([])
  await tick()
  store.highlight.value = [5]; await tick()
  store.shown.value = tree(node(1, 'pcb_part("U1", 0.5)', [node(2, 'cube')]), node(5, 'cube()'))
  await tick()
  expect(st.selectedRef.value).toBe('C9')
  expect(store.highlight.value).toEqual([5])
})

test('cross-probe: a pick before the model evaluates lands, and an eval reply keeps the selection', async () => {
  const store: any = await import('../src/ui/store')
  const st = await import('../src/electronics/state')
  store.shown.value = null; store.highlight.value = []
  st.selectedRef.value = 'R1'
  store.shown.value = tree(node(3, 'pcb_part("R1")', [node(4, 'cube')]))
  expect(store.highlight.value).toEqual([3])
  // eval reply after an edit shifts ids: remapped highlight first, then the new tree (store.ts order)
  store.highlight.value = [7]
  store.shown.value = tree(node(6, 'cube()'), node(7, 'pcb_part("R1")', [node(8, 'cube')]))
  await tick()
  expect(st.selectedRef.value).toBe('R1')
  expect(store.highlight.value).toEqual([7])
})

test('a model in another folder follows the board its ../ path names', async () => {
  const store: any = await import('../src/ui/store')
  const st = await import('../src/electronics/state')
  store.files.value = ['enclosures/case.scad', 'pcb/a.kicad_pcb', 'pcb/sensor.kicad_pcb']
  store.boards.set('pcb/a.kicad_pcb', board(0.2)); store.boards.set('pcb/sensor.kicad_pcb', board(0.2))
  store.active.value = 'enclosures/case.scad'
  store.text.value = 'board = "../pcb/sensor.kicad_pcb";'
  store.docsRev.value++
  expect(st.boardPath.value).toBe('pcb/sensor.kicad_pcb')
})
