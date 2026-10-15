import { expect, test } from 'vitest'
import { fuzzy, rank } from '../src/ui/fuzzy'

test('fuzzy ranks file-name substrings first, then tight matches', () => {
  const files = ['a/lid.scad', 'chair_macropad/chair_macropad.scad', 'star_led_mount.scad', 'lib/bolts.scad']
  expect(fuzzy('xyz', 'a/lid.scad')).toBeNull()
  expect(rank('lid', files)[0]).toBe('a/lid.scad')
  expect(rank('slm', files)).toEqual(['star_led_mount.scad'])
  expect(rank('', files)).toHaveLength(4)
})
