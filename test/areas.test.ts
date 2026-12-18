import { describe, expect, test } from 'vitest'
import {
  active, areaHints, closeArea, defineArea, findAreas, loadSpaces, maximized, migrateRoot, migrateSaved,
  pruneAgentLeaves, resetWorkspace, setRatio, setType, setWorkspace, splitArea, toggleArea, toggleMaximize,
  type Leaf, type Node, type Split, type Workspace,
} from '../src/ui/areas'

// main.tsx registers the real ones; the tree logic only needs `single`
defineArea('editor', { label: 'Code', icon: '', single: true, render: () => null })

const L = (id: string, type: string, hint?: string): Leaf => ({ kind: 'area', id, type, ...(hint ? { hint } : {}) })
const S = (id: string, dir: 'row' | 'col', ratio: number, a: Node, b: Node): Split => ({ kind: 'split', id, dir, ratio, a, b })

const ids = (n: Node): string[] => (n.kind === 'area' ? [n.id] : [...ids(n.a), ...ids(n.b)])
const types = (n: Node): string[] => (n.kind === 'area' ? [n.type] : [...types(n.a), ...types(n.b)])
const allIds = (ws: Workspace[]) => ws.flatMap(w => ids(w.root))

describe('area tree', () => {
  test('split, retype, close and toggle keep a valid tree', () => {
    setWorkspace('modeling')
    resetWorkspace()
    const before = types(active().root)
    const beforeIds = ids(active().root)
    const editor = findAreas('editor')[0]
    splitArea(editor.id, 'row')
    expect(types(active().root)).toHaveLength(before.length + 1)
    // a single-instance type (code) splits into a 3D view, not a second editor
    expect(findAreas('editor')).toHaveLength(1)
    const added = findAreas('viewport').find(l => !beforeIds.includes(l.id))!
    setType(added.id, 'console')
    expect(findAreas('console')).toHaveLength(1)
    closeArea(added.id)
    expect(types(active().root)).toEqual(before)
    toggleArea('files')
    expect(findAreas('files')).toHaveLength(1)
    toggleArea('files')
    expect(findAreas('files')).toHaveLength(0)
    expect(types(active().root)).toEqual(before)
  })

  test('the last area cannot be closed; ratios are clamped; maximize toggles', () => {
    setWorkspace('modeling')
    resetWorkspace()
    const root = active().root
    if (root.kind !== 'split') throw new Error('preset should be split')
    setRatio(root.id, 2)
    expect((active().root as typeof root).ratio).toBe(0.95)
    toggleArea('files')
    for (const l of findAreas('files')) closeArea(l.id)
    expect(findAreas('files')).toHaveLength(0)
    const only = findAreas('editor')[0]
    toggleMaximize(only.id)
    expect(maximized.value).toBe(only.id)
    toggleMaximize(only.id)
    expect(maximized.value).toBeNull()
    resetWorkspace()
    expect(types(active().root)).toHaveLength(2) // the modeling preset is two areas: code | viewport
  })

  test('the default Modeling workspace is code + viewport side-by-side (no agent leaf)', () => {
    setWorkspace('modeling')
    resetWorkspace()
    const root = active().root
    if (root.kind !== 'split' || root.dir !== 'row') throw new Error('modeling preset should be a row split')
    expect(types(root)).toEqual(['editor', 'viewport'])
  })

  test('the Design workspace offers code beside viewport+parts; reset restores it', () => {
    setWorkspace('design')
    resetWorkspace()
    expect(types(active().root)).toEqual(['editor', 'viewport', 'parts'])
    // a saved custom design layout is not overwritten by a preset reset
    splitArea(findAreas('editor')[0].id, 'row')
    expect(types(active().root)).toHaveLength(4)
    setWorkspace('design')
    expect(types(active().root)).toHaveLength(4) // switching away and back keeps the custom layout
    resetWorkspace('design')
    expect(types(active().root)).toEqual(['editor', 'viewport', 'parts'])
  })
})

describe('agent leaf removal & workspace migration', () => {
  test('pruneAgentLeaves drops agent leaves and collapses splits, preserving the rest', () => {
    expect(pruneAgentLeaves(L('a1', 'agent'))).toBeNull()
    const withAgent = S('r1', 'row', 0.7, L('e1', 'editor'), L('a1', 'agent'))
    expect(pruneAgentLeaves(withAgent)).toEqual(L('e1', 'editor'))
    // no agent: the same node object is returned (nothing rewritten)
    const clean = S('r2', 'col', 0.4, L('v1', 'viewport'), L('p1', 'parts'))
    expect(pruneAgentLeaves(clean)).toBe(clean)
    // nested: only the agent branch collapses, deeper splits keep shape/ids/ratios
    const nested = S('r3', 'row', 0.5, S('c1', 'col', 0.6, L('a2', 'agent'), S('c2', 'col', 0.5, L('v2', 'viewport'), L('p2', 'parts'))), L('e2', 'editor'))
    const pruned = pruneAgentLeaves(nested)!
    expect(types(pruned)).toEqual(['viewport', 'parts', 'editor'])
    expect(ids(pruned)).toEqual(['v2', 'p2', 'e2'])
    const c1 = (pruned as Split).a as Split
    expect(c1.dir).toBe('col')
    expect(c1.ratio).toBe(0.5)
  })

  test('migrateRoot falls back to a preset root for all-agent workspaces, else a viewport', () => {
    const allAgent = S('r1', 'row', 0.5, L('a1', 'agent'), L('a2', 'agent'))
    const presetRoot = S('p1', 'row', 0.5, L('e1', 'editor'), L('v1', 'viewport'))
    expect(migrateRoot(allAgent, presetRoot)).toBe(presetRoot)
    const fallback = migrateRoot(allAgent) // no preset: a plain viewport
    expect(fallback.kind).toBe('area')
    expect((fallback as Leaf).type).toBe('viewport')
  })

  test('migrateSaved cleans a legacy v2 file: agent leaves gone, everything else preserved', () => {
    const legacy: { spaces: Workspace[]; active: string } = {
      spaces: [
        { id: 'modeling', label: 'Modeling', root: S('r1', 'row', 0.72, S('c1', 'col', 0.5, L('e1', 'editor'), L('v1', 'viewport')), L('a1', 'agent')) },
        { id: 'design', label: 'Design', root: S('r2', 'row', 0.76, S('c2', 'col', 0.62, L('e2', 'editor'), S('c3', 'col', 0.72, L('v2', 'viewport'), L('p1', 'parts'))), L('a2', 'agent')) },
        { id: 'custom', label: 'My layout', root: S('r3', 'row', 0.4, L('x1', 'editor'), S('c4', 'col', 0.5, L('x2', 'agent'), L('x3', 'schematic'))) },
        { id: 'agents-only', label: 'Agents', root: L('z1', 'agent') },
      ],
      active: 'modeling',
    }
    const out = migrateSaved(legacy)
    expect(out.active).toBe('modeling')

    const modeling = out.spaces.find(s => s.id === 'modeling')!
    expect(modeling.label).toBe('Modeling')
    expect(types(modeling.root)).toEqual(['editor', 'viewport'])
    expect(ids(modeling.root)).toEqual(['e1', 'v1']) // ids survive the collapse
    expect((modeling.root as Split).dir).toBe('col')
    expect((modeling.root as Split).ratio).toBe(0.5)

    const design = out.spaces.find(s => s.id === 'design')!
    expect(types(design.root)).toEqual(['editor', 'viewport', 'parts'])
    expect(ids(design.root)).toEqual(['e2', 'v2', 'p1'])
    expect((design.root as Split).ratio).toBe(0.62)

    const custom = out.spaces.find(s => s.id === 'custom')!
    expect(custom.label).toBe('My layout')
    expect(types(custom.root)).toEqual(['editor', 'schematic'])
    expect(ids(custom.root)).toEqual(['x1', 'x3'])
    expect((custom.root as Split).ratio).toBe(0.4)

    const agentsOnly = out.spaces.find(s => s.id === 'agents-only')!
    expect(agentsOnly.root.kind).toBe('area')
    expect((agentsOnly.root as Leaf).type).toBe('viewport')

    // no duplicates and no agent/unknown leaves anywhere
    const all = allIds(out.spaces)
    expect(new Set(all).size).toBe(all.length)
    for (const s of out.spaces) expect(types(s.root)).not.toContain('agent')
  })

  test('an all-agent workspace named like a preset falls back to that preset root', () => {
    const out = migrateSaved({ spaces: [{ id: 'modeling', label: 'Modeling', root: L('a1', 'agent') }], active: 'modeling' })
    expect(types(out.spaces[0].root)).toEqual(['editor', 'viewport'])
  })

  test('loadSpaces prefers v3 and migrates legacy v2 as a fallback, writing v3 but never touching v2', () => {
    const legacyJson = JSON.stringify({
      spaces: [
        { id: 'modeling', label: 'Modeling', root: S('r1', 'row', 0.72, S('c1', 'col', 0.5, L('e1', 'editor'), { ...L('v1', 'viewport'), hint: 'pbr' } as Leaf & { hint: string }), L('a1', 'agent')) },
        { id: 'custom', label: 'My layout', root: S('r3', 'row', 0.4, L('x1', 'editor'), L('x2', 'agent')) },
      ],
      active: 'custom',
    })
    const store = fake({ 'scad.workspaces.v2': legacyJson })
    const loaded = loadSpaces(store)

    // migrated: no agent leaves, saved layout preserved (hints ride along)
    expect(types(loaded.spaces.find(s => s.id === 'modeling')!.root)).toEqual(['editor', 'viewport'])
    expect(types(loaded.spaces.find(s => s.id === 'custom')!.root)).toEqual(['editor'])
    expect(areaHints.get('v1')).toBe('pbr')
    expect(loaded.active).toBe('custom')

    // cleaned v3 was persisted; the legacy v2 key is intact (never overwritten/deleted)
    const v3 = store.getItem('scad.workspaces.v3')!
    expect(v3).toBeTruthy()
    expect(store.getItem('scad.workspaces.v2')).toBe(legacyJson)
    const parsed = JSON.parse(v3)
    for (const s of parsed.spaces as Workspace[]) expect(types(s.root)).not.toContain('agent')
    expect(parsed.active).toBe('custom')

    // the new v3 is preferred on subsequent loads, even if v2 still holds agents
    const again = loadSpaces(store)
    expect(types(again.spaces.find(s => s.id === 'modeling')!.root)).toEqual(['editor', 'viewport'])
  })

  test('loadSpaces prefers a clean v3 over a stale v2', () => {
    const v3 = JSON.stringify({
      spaces: [
        { id: 'modeling', label: 'Modeling', root: S('r1', 'row', 0.5, L('e1', 'editor'), L('v1', 'viewport')) },
        { id: 'custom', label: 'My layout', root: L('x1', 'editor') },
      ],
      active: 'custom',
    })
    const legacy = JSON.stringify({
      spaces: [{ id: 'modeling', label: 'Modeling', root: S('r9', 'row', 0.9, L('e9', 'editor'), L('a9', 'agent')) }],
      active: 'modeling',
    })
    const store = fake({ 'scad.workspaces.v3': v3, 'scad.workspaces.v2': legacy })
    const loaded = loadSpaces(store)
    expect(loaded.spaces.find(s => s.id === 'custom')!.root).toEqual(L('x1', 'editor'))
    expect(types(loaded.spaces.find(s => s.id === 'modeling')!.root)).toEqual(['editor', 'viewport'])
    expect(store.getItem('scad.workspaces.v2')).toBe(legacy) // untouched
  })

  test('corrupt v3 with a valid legacy v2 migrates; empty storage yields presets', () => {
    const store = fake({ 'scad.workspaces.v3': 'not json', 'scad.workspaces.v2': JSON.stringify({ spaces: [{ id: 'modeling', label: 'Modeling', root: S('r1', 'row', 0.5, L('e1', 'editor'), L('a1', 'agent')) }], active: 'modeling' }) })
    const loaded = loadSpaces(store)
    expect(types(loaded.spaces.find(s => s.id === 'modeling')!.root)).toEqual(['editor'])
    expect(store.getItem('scad.workspaces.v3')).toBeTruthy()

    const empty = loadSpaces(fake())
    expect(empty.spaces.map(s => s.id)).toContain('modeling')
    expect(empty.active).toBe('modeling')
  })
})

const fake = (entries: Record<string, string> = {}) => {
  const m = new Map(Object.entries(entries))
  return {
    getItem: (k: string) => (m.has(k) ? m.get(k)! : null),
    setItem: (k: string, v: string) => { m.set(k, v) },
  }
}
