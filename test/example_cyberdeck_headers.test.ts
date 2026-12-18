import { expect, test } from 'vitest'
import { kernel, corpus } from './util'
import { evaluate } from '../src/kernel/run'

test('HackRF socket-to-lid allowance is checked in both views independently of compute gates', async () => {
  const path = 'cyberdeck/deck_mvp.scad', files = corpus(), k = await kernel()
  const source = files[path]
  for (const closed of [false, true]) for (const [z, expected] of [[5.5, false], [5.0, true]] as const) {
    const src = source.replace('show_lid=false;', `show_lid=${closed};`).replace('radio_z=5.5;', `radio_z=${z};`)
    const out = evaluate(k, { ...files, [path]: src }, path)
    expect(out.checks.find(c => c.label.startsWith('HackRF unmated headers:'))?.pass).toBe(expected)
  }
})
