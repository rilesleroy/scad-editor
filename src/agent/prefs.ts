// User preferences, persisted as prefs.json at the project root. The agent reads these to
// follow the user's naming/material/export conventions; the settings panel writes them.
import { signal } from '@preact/signals'
import { readFile, writeFile } from '../ui/store'

export type Prefs = {
  naming: { partPrefix?: string; modelSuffix?: string; variableCase?: 'snake_case' | 'camelCase'; notes?: string }
  materials: { defaultMaterial?: string; infillPct?: number; toleranceMm?: number; notes?: string }
  export: { defaultFormat?: 'stl' | '3mf'; location?: string }
}

export const DEFAULT_PREFS: Prefs = {
  naming: { partPrefix: '', modelSuffix: '', variableCase: 'snake_case' },
  materials: { defaultMaterial: 'PLA', infillPct: 20, toleranceMm: 0.2 },
  export: { defaultFormat: 'stl' },
}

/** null until loaded; null when there is no (readable) prefs.json. */
export const prefs = signal<Prefs | null>(null)

/** Read prefs.json at the file-tree root. On any failure (missing, unreadable, corrupt)
 *  preferences are left null — never throws. */
export async function loadPrefs(): Promise<void> {
  try {
    prefs.value = JSON.parse(await readFile('prefs.json')) as Prefs
  } catch {
    prefs.value = null
  }
}

export async function savePrefs(p: Prefs): Promise<void> {
  await writeFile('prefs.json', JSON.stringify(p, null, 2))
}

/** Markdown block shown to the agent; '' when there is nothing configured. Only non-empty
 *  fields are included; a group with no populated fields is omitted entirely. */
export function prefsBlock(p: Prefs | null): string {
  if (!p) return ''
  const out: string[] = ['# User preferences (edit via settings)']
  const nonEmpty = (v: unknown) => v !== undefined && v !== null && v !== ''
  const section = (title: string, g?: Record<string, unknown>) => {
    if (!g) return
    const entries = Object.entries(g).filter(([, v]) => nonEmpty(v))
    if (!entries.length) return
    out.push(`### ${title}`)
    for (const [k, v] of entries) out.push(`- ${k}: ${v}`)
  }
  section('Naming', p.naming as Record<string, unknown>)
  section('Materials', p.materials as Record<string, unknown>)
  section('Export', p.export as Record<string, unknown>)
  return out.join('\n')
}
