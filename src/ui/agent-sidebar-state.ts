// Dedicated agent sidebar state: collapsed/expanded and width, persisted across sessions.
// Owned by worker B; worker C (the shell) imports these to mount and toggle the sidebar.
import { signal } from '@preact/signals'

export const AGENT_SIDEBAR_MIN = 280
export const AGENT_SIDEBAR_MAX = 620
export const AGENT_SIDEBAR_DEFAULT = 360

const COLLAPSED_KEY = 'scad.agent.sidebar.collapsed'
const WIDTH_KEY = 'scad.agent.sidebar.width'

const readBool = (key: string, fallback: boolean): boolean => {
  try {
    const v = JSON.parse(localStorage.getItem(key) ?? '')
    if (typeof v === 'boolean') return v
  } catch { /* bad storage: use the default */ }
  return fallback
}

const readNum = (key: string, fallback: number, min: number, max: number): number => {
  try {
    const v = JSON.parse(localStorage.getItem(key) ?? '')
    if (typeof v === 'number' && Number.isFinite(v) && v >= min && v <= max) return v
  } catch { /* bad storage: use the default */ }
  return fallback
}

const persist = (key: string, v: unknown) => {
  try { localStorage.setItem(key, JSON.stringify(v)) } catch { /* private mode */ }
}

/** false = expanded (the default); true = collapsed to the 36px rail. */
export const agentSidebarCollapsed = signal<boolean>(readBool(COLLAPSED_KEY, false))
export const agentSidebarWidth = signal<number>(readNum(WIDTH_KEY, AGENT_SIDEBAR_DEFAULT, AGENT_SIDEBAR_MIN, AGENT_SIDEBAR_MAX))

/** Clamp to [280, 620], round, persist. Invalid (non-finite) widths are ignored. */
export function setAgentSidebarWidth(width: number) {
  if (!Number.isFinite(width)) return
  const w = Math.min(AGENT_SIDEBAR_MAX, Math.max(AGENT_SIDEBAR_MIN, Math.round(width)))
  agentSidebarWidth.value = w
  persist(WIDTH_KEY, w)
}

export function toggleAgentSidebar() {
  agentSidebarCollapsed.value = !agentSidebarCollapsed.value
  persist(COLLAPSED_KEY, agentSidebarCollapsed.value)
}

export function openAgentSidebar() {
  if (agentSidebarCollapsed.value) {
    agentSidebarCollapsed.value = false
    persist(COLLAPSED_KEY, false)
  }
}
