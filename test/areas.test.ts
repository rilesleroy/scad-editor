import { describe, expect, test } from 'vitest'
import { active, closeArea, defineArea, findAreas, maximized, resetWorkspace, setRatio, setType, setWorkspace, splitArea, toggleArea, toggleMaximize, type Node } from '../src/ui/areas'

// main.tsx registers the real ones; the tree logic only needs `single`
defineArea('editor', { label: 'Code', icon: '', single: true, render: () => null })

const ids = (n: Node): string[] => (n.kind === 'area' ? [n.id] : [...ids(n.a), ...ids(n.b)])
const types = (n: Node): string[] => (n.kind === 'area' ? [n.type] : [...types(n.a), ...types(n.b)])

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
    expect(types(active().root)).toHaveLength(4) // the modeling preset is four areas
  })
})
