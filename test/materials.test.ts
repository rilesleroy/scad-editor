import { describe, expect, test } from 'vitest'
import { FINISHES, FINISH_IDS, MATERIALS } from '../src/analysis/materials'
import { evaluate, type TreeNode } from '../src/kernel/run'
import { areaHints, findAreas, resetWorkspace, setWorkspace } from '../src/ui/areas'
import { instanceFinishes, runs } from '../src/ui/pbr'
import { instanceColors } from '../src/ui/viewport'
import { corpus, kernel, run } from './util'

const find = (t: TreeNode | null, op: string): TreeNode[] => (!t ? [] : [...(t.op === op ? [t] : []), ...t.children.flatMap(c => find(c, op))])

describe('render finishes', () => {
  test('every finish has an analysis material', () => {
    expect(FINISH_IDS).toEqual(['aluminium', 'brass', 'steel', 'plastic', 'pla_black', 'pla_white', 'rubber', 'glass'])
    for (const f of Object.values(FINISHES)) expect(MATERIALS[f.analysis], f.id).toBeDefined()
  })

  test('material() and part(.., material) reach the tree and the parts; parts under material() still split out', async () => {
    const r = await run(`
      material("brass") { part("insert") cylinder(r = 2, h = 4); translate([10, 0, 0]) part("lid", "Teal", "plastic") cube(5); }
      part("seal", material = "rubber") translate([20, 0, 0]) cube(1);
      part("bare") translate([30, 0, 0]) cube(1);
    `)
    expect(r.diags).toEqual([])
    expect(find(r.tree, 'material').map(n => n.material)).toEqual(['brass'])
    expect(find(r.tree, 'part').map(n => n.material)).toEqual([undefined, 'plastic', 'rubber', undefined])
    // own finish, else the nearest material() around it
    expect(r.parts.map(p => [p.name, p.material])).toEqual([['insert', 'brass'], ['lid', 'plastic'], ['seal', 'rubber'], ['bare', undefined]])
    const fin = instanceFinishes(r.tree), first = (name: string) => r.parts.find(p => p.name === name)!.tri[0]
    expect(['insert', 'lid', 'seal', 'bare'].map(n => fin.get(first(n)))).toEqual(['brass', 'plastic', 'rubber', undefined])
  })

  test('an unknown finish warns with the known ones and leaves the geometry unfinished', async () => {
    const r = await run('material("gold") cube(1); part("p", "red", "chrome") translate([5, 0, 0]) cube(1); material() sphere(1);')
    const known = '(known: aluminium, brass, steel, plastic, pla_black, pla_white, rubber, glass)'
    expect(r.diags.map(d => d.message)).toEqual([`unknown material "gold" ${known}`, `unknown material "chrome" ${known}`, `unknown material undef ${known}`])
    expect(find(r.tree, 'material')).toEqual([])
    expect(r.parts.map(p => [p.name, p.material])).toEqual([['p', undefined], ['main', undefined]])
    // a bad name still wraps its children as one operand, like a good one
    const d = await run('difference() { material("gold") { cube(4); translate([5, 0, 0]) cube(1); } cube(1); }')
    expect(find(d.tree, 'difference')[0].children).toHaveLength(2)
  })

  test('an explicit colour tints a finish whichever is nested inside the other', async () => {
    const r = await run(`
      color("Teal") material("plastic") cube(1);
      translate([5, 0, 0]) material("brass") color("red") cube(1);
      translate([10, 0, 0]) part("lid", "Teal") material("plastic") cube(1);
      translate([15, 0, 0]) material("rubber") cube(1);
    `)
    const cols = instanceColors(r.tree), hex = (op: string) => find(r.tree, op).map(n => '#' + cols.get(n.id)!.getHexString())
    expect(hex('cube')).toEqual(['#008080', '#ff0000', '#008080', FINISHES.rubber.color])
  })

  test('runs: a group per run of equal material indices, in triangle order', () => {
    expect(runs([])).toEqual([])
    expect(runs(new Uint8Array([0, 0, 1, 1, 1, 0]))).toEqual([
      { start: 0, count: 6, materialIndex: 0 }, { start: 6, count: 9, materialIndex: 1 }, { start: 15, count: 3, materialIndex: 0 }])
  })

  test('the star LED mount assigns its finishes without warnings', async () => {
    const r = evaluate(await kernel(), corpus(), 'star_led_mount/star_led_mount.scad')
    expect(r.diags).toEqual([])
    expect(Object.fromEntries(r.parts.map(p => [p.name, p.material]))).toEqual({
      heatsink: 'plastic', dome: 'glass', housing: 'plastic', switch_panel: 'plastic',
      d_body: 'plastic', d_tailcap: 'plastic', d_plug: 'plastic',
      '21700_body': 'plastic', '21700_tailcap': 'plastic', '21700_plug': 'plastic' })
  })

  test('the Shading workspace starts its 3D view in the PBR look, beside Materials', () => {
    setWorkspace('shading')
    resetWorkspace()
    expect(findAreas('viewport').map(l => areaHints.get(l.id))).toEqual(['pbr'])
    expect(findAreas('materials')).toHaveLength(1)
  })
})
