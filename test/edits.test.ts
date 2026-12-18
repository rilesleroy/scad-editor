import { describe, expect, test } from 'vitest'
import { norm, planEdit, type PlannedEdit } from '../src/agent/edits'

describe('norm (canonical project-relative paths)', () => {
  test('collapses empty, dot and duplicated segments', () => {
    expect(norm('chair//seat.scad')).toBe('chair/seat.scad')
    expect(norm('./chair/seat.scad')).toBe('chair/seat.scad')
    expect(norm('  chair/seat.scad  ')).toBe('chair/seat.scad')
    expect(norm('chair/./seat.scad')).toBe('chair/seat.scad')
    expect(norm('')).toBe('')
  })

  test('resolves .. like the server: climbing out is kept, so the server can refuse it', () => {
    expect(norm('chair/../lib/screw.scad')).toBe('lib/screw.scad')
    expect(norm('../outside.scad')).toBe('../outside.scad')
    expect(norm('a/../../up.scad')).toBe('../up.scad')
    expect(norm('a/../..')).toBe('..')
  })
})

describe('planEdit', () => {
  const input = (over: Record<string, unknown> = {}) => ({ command: 'str_replace', path: 'a.scad', old_str: 'x', new_str: 'y', ...over })
  const edit = (over: Record<string, unknown> = {}, current: string | undefined = 'abc x def') => planEdit(input(over), current)

  test('create plans a new file: before null, after = file_text, no span', () => {
    const p = planEdit({ command: 'create', path: 'chair/case.scad', file_text: 'cube(2);' }, undefined)
    expect(p).toEqual({ path: 'chair/case.scad', before: null, after: 'cube(2);' })
  })

  test('create throws without file_text', () => {
    expect(() => planEdit({ command: 'create', path: 'a.scad' }, undefined)).toThrow('create needs file_text')
  })

  test('str_replace plans the exact diff with its span', () => {
    const p = edit({ old_str: 'x', new_str: 'X' }, 'abc x def')
    expect(p.path).toBe('a.scad')
    expect(p.before).toBe('abc x def')
    expect(p.after).toBe('abc X def')
    expect(p.span).toEqual({ span: { file: 'a.scad', start: 4, end: 5 }, text: 'X' })
  })

  test('str_replace plans the span at the exact byte offset', () => {
    const p = edit({ old_str: 'x', new_str: 'Z' }, 'a\nb x\nc z')
    expect(p.after).toBe('a\nb Z\nc z')
    expect(p.span!.span.start).toBe(4) // 'x' on line 2
  })

  test('str_replace throws when old_str is missing', () => {
    expect(() => edit({ old_str: 'nope' })).toThrow(/old_str was not found in a\.scad/)
  })

  test('str_replace throws when old_str is not unique, listing the lines', () => {
    try {
      edit({ old_str: 'x' }, 'x and x')
      expect.unreachable()
    } catch (e) {
      expect((e as Error).message).toMatch(/old_str occurs 2 times \(lines 1, 1\)/)
      expect((e as Error).message).toMatch(/include more context so it is unique/)
    }
  })

  test('str_replace throws without a non-empty old_str', () => {
    expect(() => edit({ old_str: '' })).toThrow('str_replace needs old_str')
    expect(() => edit({ old_str: 42 })).toThrow('str_replace needs old_str')
  })

  test('insert at the top, middle and end', () => {
    expect(edit({ command: 'insert', insert_line: 0, insert_text: 'X' }, 'a\nb').after).toBe('X\na\nb')
    expect(edit({ command: 'insert', insert_line: 1, insert_text: 'X' }, 'a\nb').after).toBe('a\nX\nb')
    expect(edit({ command: 'insert', insert_line: 2, insert_text: 'X' }, 'a\nb').after).toBe('a\nb\nX')
  })

  test('insert falls back to new_str and strips one trailing newline', () => {
    expect(edit({ command: 'insert', insert_line: 1, new_str: 'X\n' }, 'a\nb').after).toBe('a\nX\nb')
  })

  test('insert throws for a non-integer or out-of-range line', () => {
    expect(() => edit({ command: 'insert', insert_line: -1 }, 'a\nb')).toThrow('insert_line must be between 0 and 2')
    expect(() => edit({ command: 'insert', insert_line: 3 }, 'a\nb')).toThrow('insert_line must be between 0 and 2')
    expect(() => edit({ command: 'insert', insert_line: 1.5 }, 'a\nb')).toThrow('insert_line must be between 0 and 2')
  })

  test('unknown commands throw', () => {
    expect(() => edit({ command: 'frobnicate' })).toThrow('unknown command frobnicate')
  })

  test('only .scad models and .cir/.sp netlists are writable', () => {
    expect(() => planEdit({ command: 'str_replace', path: 'notes.txt' }, 'x')).toThrow('only .scad models and .cir/.sp netlists can be written')
    expect(() => planEdit({ command: 'create', path: 'x.kicad_pcb' }, undefined)).toThrow('only .scad models and .cir/.sp netlists can be written')
    expect(planEdit({ command: 'str_replace', path: 'psu.cir', old_str: 'x', new_str: 'y' }, 'x').path).toBe('psu.cir')
    expect(planEdit({ command: 'create', path: 'psu.sp', file_text: 'x\n.end\n' }, undefined).path).toBe('psu.sp')
  })

  test('a missing file throws for edit commands but not create', () => {
    expect(() => planEdit({ command: 'str_replace', path: 'nope.scad', old_str: 'x', new_str: 'y' }, undefined)).toThrow('no such file: nope.scad')
    expect(() => planEdit({ command: 'insert', path: 'nope.scad', insert_line: 0 }, undefined)).toThrow('no such file: nope.scad')
    expect(planEdit({ command: 'create', path: 'nope.scad', file_text: 'cube(1);' }, undefined).before).toBeNull()
  })

  test('before holds the current text for edits on existing files', () => {
    const p = edit({ old_str: 'x', new_str: 'y' }, 'abc x def')
    expect(p.before).toBe('abc x def')
  })

  test('paths that escape the project are rejected, never normalized to something safe', () => {
    expect(() => planEdit({ command: 'create', path: '/etc/passwd', file_text: 'x' }, undefined)).toThrow('unsafe path: /etc/passwd')
    expect(() => planEdit({ command: 'create', path: 'C:\\Users\\me\\x.scad', file_text: 'x' }, undefined)).toThrow('unsafe path: C:\\Users\\me\\x.scad')
    expect(() => planEdit({ command: 'create', path: 'C:/Users/me/x.scad', file_text: 'x' }, undefined)).toThrow('unsafe path: C:/Users/me/x.scad')
    expect(() => planEdit({ command: 'create', path: 'a\\b.scad', file_text: 'x' }, undefined)).toThrow('unsafe path: a\\b.scad')
    expect(() => planEdit({ command: 'create', path: '../x.scad', file_text: 'x' }, undefined)).toThrow('unsafe path: ../x.scad')
    expect(() => planEdit({ command: 'create', path: 'a/../../x.scad', file_text: 'x' }, undefined)).toThrow('unsafe path: a/../../x.scad')
    expect(() => planEdit({ command: 'create', path: '..', file_text: 'x' }, undefined)).toThrow('unsafe path: ..')
  })

  test('internal a/../b is allowed and normalizes', () => {
    const p = planEdit({ command: 'create', path: 'chair/../lib/x.scad', file_text: 'cube(1);' }, undefined)
    expect(p.path).toBe('lib/x.scad')
  })
})
