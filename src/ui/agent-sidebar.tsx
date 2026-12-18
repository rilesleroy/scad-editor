// Dedicated agent sidebar: a persistent right-hand panel wrapping the Agent chat, with a
// collapsed 36px rail (that keeps the Agent mounted so draft/run/voice state survives) and a
// draggable/keyboard-resizable separator. Worker B owns this file and agent-sidebar.css;
// worker C positions the shell (inline sibling or overlay <=1050px).
import { useEffect, useRef } from 'preact/hooks'
import { running, stop } from '../agent/chat'
import { Agent } from './chat'
import {
  AGENT_SIDEBAR_MAX, AGENT_SIDEBAR_MIN, agentSidebarCollapsed, agentSidebarWidth, openAgentSidebar, setAgentSidebarWidth,
} from './agent-sidebar-state'
import './agent-sidebar.css'

export function AgentSidebar() {
  const collapsed = agentSidebarCollapsed.value
  const width = agentSidebarWidth.value
  return (
    <aside class={`agent-sidebar ${collapsed ? 'collapsed' : ''}`} aria-label="agent sidebar" style={collapsed ? undefined : { width }}>
      <div class="agent-sidebar-body">
        <Resizer />
        <Agent />
      </div>
      <Rail />
    </aside>
  )
}

/** Collapsed 36px rail: expand, and Stop while a run is in flight. */
function Rail() {
  return (
    <div class="agent-sidebar-rail" aria-hidden={!agentSidebarCollapsed.value}>
      <button class="rail-expand" onClick={openAgentSidebar} title="open agent sidebar" aria-label="open agent sidebar" aria-hidden={!agentSidebarCollapsed.value} tabIndex={agentSidebarCollapsed.value ? 0 : -1}>✦</button>
      {running.value && (
        <button class="rail-stop" onClick={stop} title="stop the agent" aria-label="stop the agent">⏹</button>
      )}
    </div>
  )
}

/** Left-edge drag separator. The sidebar sits on the right, so dragging left (or ArrowLeft)
 *  grows it and dragging right (or ArrowRight) shrinks it — keyboard matches the mouse
 *  boundary direction. Pointer capture keeps the drag alive outside the handle; primary
 *  button only, and pointercancel/lostpointercapture/unmount end it cleanly. */
function Resizer() {
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const el = ref.current
    if (!el) return
    let up: (() => void) | null = null
    const down = (e: PointerEvent) => {
      if (e.button !== 0) return // primary button only
      e.preventDefault()
      el.setPointerCapture(e.pointerId)
      const startX = e.clientX
      const startW = agentSidebarWidth.value
      const onMove = (ev: PointerEvent) => setAgentSidebarWidth(startW + (startX - ev.clientX))
      const onUp = () => {
        el.removeEventListener('pointermove', onMove)
        el.removeEventListener('pointerup', onUp)
        el.removeEventListener('pointercancel', onUp)
        el.removeEventListener('lostpointercapture', onUp)
        try { el.releasePointerCapture(e.pointerId) } catch { /* already released */ }
        up = null
      }
      up = onUp
      el.addEventListener('pointermove', onMove)
      el.addEventListener('pointerup', onUp)
      el.addEventListener('pointercancel', onUp)
      el.addEventListener('lostpointercapture', onUp)
    }
    el.addEventListener('pointerdown', down)
    return () => {
      el.removeEventListener('pointerdown', down)
      if (up) up() // unmounted mid-drag: release listeners and capture
    }
  }, [])
  const width = agentSidebarWidth.value
  return (
    <div
      class="agent-resizer"
      ref={ref}
      role="separator"
      tabIndex={0}
      aria-label="resize agent sidebar"
      aria-orientation="vertical"
      aria-valuenow={width}
      aria-valuemin={AGENT_SIDEBAR_MIN}
      aria-valuemax={AGENT_SIDEBAR_MAX}
      onKeyDown={e => {
        if (e.key === 'ArrowLeft') { e.preventDefault(); setAgentSidebarWidth(width + 8) }
        else if (e.key === 'ArrowRight') { e.preventDefault(); setAgentSidebarWidth(width - 8) }
      }}
    />
  )
}
