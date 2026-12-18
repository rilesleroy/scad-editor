import { beforeEach, describe, expect, test, vi } from 'vitest'

const storage = vi.hoisted(() => {
  const m = new Map<string, string>()
  Object.defineProperty(globalThis, 'localStorage', {
    value: {
      getItem: (k: string) => m.get(k) ?? null,
      setItem: (k: string, v: string) => { m.set(k, String(v)) },
      removeItem: (k: string) => { m.delete(k) },
      clear: () => { m.clear() },
    },
    configurable: true,
  })
  return m
})

type SB = typeof import('../src/ui/agent-sidebar-state')

let sb: SB
beforeEach(async () => {
  storage.clear()
  vi.resetModules()
  sb = await import('../src/ui/agent-sidebar-state')
})

const W = 'scad.agent.sidebar.width'
const C = 'scad.agent.sidebar.collapsed'

describe('agent sidebar state', () => {
  test('defaults: expanded, width 360, nothing persisted', () => {
    expect(sb.agentSidebarCollapsed.value).toBe(false)
    expect(sb.agentSidebarWidth.value).toBe(360)
    expect(storage.has(W)).toBe(false)
    expect(storage.has(C)).toBe(false)
  })

  test('setAgentSidebarWidth clamps to [280, 620], rounds, and persists', () => {
    sb.setAgentSidebarWidth(10)
    expect(sb.agentSidebarWidth.value).toBe(280)
    sb.setAgentSidebarWidth(5000)
    expect(sb.agentSidebarWidth.value).toBe(620)
    sb.setAgentSidebarWidth(359.6)
    expect(sb.agentSidebarWidth.value).toBe(360)
    expect(storage.get(W)).toBe('360')
    // NaN / Infinity / negative never reach the signal
    sb.setAgentSidebarWidth(NaN)
    expect(sb.agentSidebarWidth.value).toBe(360)
    sb.setAgentSidebarWidth(-50)
    expect(sb.agentSidebarWidth.value).toBe(280)
  })

  test('toggleAgentSidebar flips and persists; openAgentSidebar only expands', () => {
    expect(sb.agentSidebarCollapsed.value).toBe(false)
    sb.toggleAgentSidebar()
    expect(sb.agentSidebarCollapsed.value).toBe(true)
    expect(storage.get(C)).toBe('true')
    sb.openAgentSidebar()
    expect(sb.agentSidebarCollapsed.value).toBe(false)
    expect(storage.get(C)).toBe('false')
    sb.openAgentSidebar()
    expect(sb.agentSidebarCollapsed.value).toBe(false)
    sb.toggleAgentSidebar()
    expect(sb.agentSidebarCollapsed.value).toBe(true)
  })

  test('invalid persisted values fall back to defaults', async () => {
    storage.set(C, 'banana')
    storage.set(W, '999')
    vi.resetModules()
    const mod = await import('../src/ui/agent-sidebar-state')
    expect(mod.agentSidebarCollapsed.value).toBe(false)
    expect(mod.agentSidebarWidth.value).toBe(360)

    storage.set(C, 'banana')
    storage.set(W, '200')
    vi.resetModules()
    const mod2 = await import('../src/ui/agent-sidebar-state')
    expect(mod2.agentSidebarWidth.value).toBe(360)
  })

  test('valid persisted values restore', async () => {
    storage.set(C, 'true')
    storage.set(W, '520')
    vi.resetModules()
    const mod = await import('../src/ui/agent-sidebar-state')
    expect(mod.agentSidebarCollapsed.value).toBe(true)
    expect(mod.agentSidebarWidth.value).toBe(520)
  })
})
