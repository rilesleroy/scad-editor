// Risk-gated approval previews and staleness re-checks.
//
// The gate shows real content before the user approves a risky batch:
//  - direct edits are planned sequentially through a virtual file map, so later calls in the
//    batch see the result of earlier ones, and each file's full change is shown as a small
//    bounded context diff (never just filenames);
//  - delegations are planned through planDelegation, which lists every worker's own task and the
//    exact files it owns (worker output is unknowable before launch, so there is no fake diff).
// Approval never writes to disk: execution still flows through the normal tool path, but only
// after a fresh server re-check confirms nothing went stale while the user was deciding
// (holdFileEvents keeps the event stream open, not the files unchanged), and each mutating call
// is guarded against buffer/disk drift immediately before it runs.
import type { Call } from './llm'
import { EDIT } from './llm'
import { norm, planEdit } from './edits'
import type { Assignment } from './harness'
import { planDelegation } from './harness'
import { fileText, files, project, readFile } from '../ui/store'
import { inScope } from '../ui/manifest'

export type FileDiff = {
  path: string
  /** true when the file did not exist before this batch */
  created: boolean
  /** text before the whole batch (null = the file did not exist) */
  before: string | null
  /** text after the whole batch */
  after: string
  /** small bounded context diff of before → after */
  diff: string
  /** true when more than one call in the batch edits this file */
  sequential: boolean
}

export type EditPreview = { kind: 'edits'; files: FileDiff[] }
export type DelegateGroup = { task: string; files: string[] }
export type DelegatePreview = { kind: 'delegate'; agents: number; groups: DelegateGroup[] }

export type ApprovalSnapshot = {
  project: { dir: string | null; name: string | null }
  files: Map<string, { existed: boolean; before: string | null }>
  /** The frozen delegation plan (source calls + resolved groups); re-checked by replanning. */
  delegation: { calls: Call[]; groups: DelegateGroup[] } | null
}

/** Per mutating edit call: the text it expects to see when it runs (undefined = the file should
 *  still be absent). Checked immediately before each call during execution. `callIndex` is the
 *  position within the FULL turn's `calls` array (views/delegates in between are skipped), so the
 *  executor can match a step to its call without re-filtering. */
export type ApproveStep = { callIndex: number; path: string; expected: string | undefined }

export type ApprovalPlan = {
  edits: EditPreview | null
  delegation: DelegatePreview | null
  snapshot: ApprovalSnapshot
  steps: ApproveStep[]
}

/** Writes that change file content; a view batch is read-only and never gated. */
const MUTATES = new Set(['create', 'str_replace', 'insert'])
/** A file counts as existing when it is in the file list OR has text — never trust only one. */
const exists = (p: string) => fileText(p) !== undefined || files.value.includes(p)

function planEdits(calls: Call[]): { files: FileDiff[]; steps: ApproveStep[] } {
  const virtual = new Map<string, string>()
  const original = new Map<string, { before: string | null; existed: boolean; touches: number }>()
  const steps: ApproveStep[] = []
  for (let gi = 0; gi < calls.length; gi++) {
    const c = calls[gi]
    const input = c.input as Record<string, unknown>
    if (!MUTATES.has(String(input.command ?? ''))) continue // view & friends are not changes
    const p = norm(input.path)
    // plan each call against the batch's own intermediate state, so edits compose in order
    const current = virtual.has(p) ? virtual.get(p)! : fileText(p)
    const pe = planEdit(input, current)
    steps.push({ callIndex: gi, path: pe.path, expected: current })
    const rec = original.get(pe.path)
    if (rec) rec.touches++
    else original.set(pe.path, { before: exists(pe.path) ? fileText(pe.path) ?? null : null, existed: exists(pe.path), touches: 1 })
    virtual.set(pe.path, pe.after)
  }
  if (!original.size) return { files: [], steps }
  const filesOut: FileDiff[] = [...original.entries()].map(([path, rec]) => {
    const after = virtual.get(path) ?? ''
    return {
      path,
      created: !rec.existed,
      before: rec.existed ? rec.before : null,
      after,
      diff: renderDiff(rec.existed ? rec.before : null, after),
      sequential: rec.touches > 1,
    }
  })
  return { files: filesOut, steps }
}

function planDelegates(calls: Call[]): DelegatePreview {
  const groups: DelegateGroup[] = []
  let agents = 0
  for (const c of calls) {
    const input = c.input as Record<string, unknown>
    const plans = planDelegation(
      String(input.task ?? ''),
      Number(input.agents) || 2,
      Array.isArray(input.scope) ? input.scope.map(String) : undefined,
      Array.isArray(input.assignments) ? input.assignments as Assignment[] : undefined,
    )
    groups.push(...plans.map(p => ({ task: p.task, files: p.files })))
    agents += plans.length
  }
  if (!groups.length) throw new Error('invalid delegation plan')
  return { kind: 'delegate', agents, groups }
}

/**
 * Build the approval preview + snapshot for a risky batch. Throws when the batch cannot be
 * previewed: invalid edit args, an invalid delegation plan, a file both edited directly and
 * delegated, overlapping delegated ownership across calls, or nothing risky at all — a batch
 * that cannot be previewed must never be approvable.
 */
export function planApproval(calls: Call[]): ApprovalPlan {
  const delegateCalls = calls.filter(c => c.name === 'delegate')
  // planEdits walks the full turn and skips non-mutating calls, so every step's `callIndex`
  // is the turn-wide position the executor matches against — never the filtered edit list.
  const edits = planEdits(calls)
  const delegation = delegateCalls.length ? planDelegates(delegateCalls) : null
  if (!edits.files.length && !delegation) throw new Error('nothing risky to preview')
  if (edits.files.length && delegation) {
    const delegFiles = new Set(delegation.groups.flatMap(g => g.files))
    for (const f of edits.files) if (delegFiles.has(f.path)) throw new Error(`${f.path} is both edited directly and assigned to a delegated worker`)
  }
  if (delegation) {
    const seen = new Set<string>()
    for (const f of delegation.groups.flatMap(g => g.files)) {
      if (seen.has(f)) throw new Error(`${f} is owned by more than one delegated agent`)
      seen.add(f)
    }
  }
  const snapshot: ApprovalSnapshot = {
    project: { dir: project.value?.dir ?? null, name: project.value?.name ?? null },
    files: new Map(),
    delegation: delegation ? { calls: delegateCalls, groups: delegation.groups } : null,
  }
  for (const f of edits.files) snapshot.files.set(f.path, { existed: !f.created, before: f.before })
  // delegate-owned source snapshots: each file a worker owns is frozen the same way a direct
  // edit is, so a delegation is rejected if a worker's target appeared, disappeared or changed
  // while the user was deciding — not just if the ownership split shifted.
  if (delegation) {
    for (const f of delegation.groups.flatMap(g => g.files)) {
      if (!snapshot.files.has(f)) {
        const ex = exists(f)
        snapshot.files.set(f, { existed: ex, before: ex ? fileText(f) ?? null : null })
      }
    }
  }
  return {
    edits: edits.files.length ? { kind: 'edits', files: edits.files } : null,
    delegation,
    snapshot,
    steps: edits.steps,
  }
}

/**
 * Fresh server re-check immediately before executing an approved batch. For direct edits it
 * compares the current buffer, live existence and active-project scope against the snapshot, and
 * refuses files that are dirty (buffer ≠ disk) or drifted in any way. For delegations it replans
 * and compares the frozen task/ownership plan, so a folder expansion that would add unapproved
 * files is rejected.
 */
export async function recheckApproval(plan: ApprovalPlan): Promise<string[]> {
  const p = project.value
  if ((p?.dir ?? null) !== plan.snapshot.project.dir || (p?.name ?? null) !== plan.snapshot.project.name) {
    return ['the active project changed']
  }
  const stale: string[] = []
  for (const [path, snap] of plan.snapshot.files) {
    if (p && !inScope(path, p)) { stale.push(path); continue }
    const buf = fileText(path)
    let fresh = ''
    let present = true
    try { fresh = await readFile(path) } catch { present = false }
    if (snap.existed && !present) { stale.push(path); continue }
    if (!snap.existed && present) { stale.push(path); continue }
    if (!snap.existed) continue // still absent: nothing to compare
    // refuse unsaved buffer drift (buf is the live editor text), or any change on disk since the
    // preview. A file listed but never opened has no baseline text — its snapshot is existence-only,
    // so nothing to compare against.
    if (buf !== undefined && buf !== snap.before) { stale.push(path); continue }
    if (buf === undefined && snap.before === null) continue
    if (fresh !== snap.before) stale.push(path)
  }
  if (plan.snapshot.delegation) {
    let groups: DelegateGroup[]
    try { groups = planDelegates(plan.snapshot.delegation.calls).groups } catch { return ['the delegation plan changed'] }
    const prev = plan.snapshot.delegation.groups
    const same = groups.length === prev.length && groups.every((g, i) =>
      g.task === prev[i].task && g.files.length === prev[i].files.length && g.files.every((f, j) => f === prev[i].files[j]))
    if (!same) stale.push('the delegation plan changed')
  }
  return stale
}

// --- bounded context diff (no dependencies) -------------------------------------

const DIFF_CTX = 3
const DIFF_MAX_LINES = 120
const LINE_MAX = 160
const clip = (s: string) => (s.length > LINE_MAX ? s.slice(0, LINE_MAX - 1) + '…' : s)

type DiffItem = { op: '-' | '+' | ' '; a?: number; b?: number }
type Hunk = { aStart: number; aEnd: number; bStart: number; bEnd: number; items: DiffItem[] }

/** LCS-based edit script over lines: ' ' = equal, '-' = deleted, '+' = inserted. */
function lineDiff(a: string[], b: string[]): DiffItem[] {
  const n = a.length, m = b.length
  const dp: Uint32Array[] = Array.from({ length: n + 1 }, () => new Uint32Array(m + 1))
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1])
    }
  }
  const items: DiffItem[] = []
  let i = 0, j = 0
  while (i < n && j < m) {
    if (a[i] === b[j]) { items.push({ op: ' ', a: i, b: j }); i++; j++ }
    else if (dp[i + 1][j] >= dp[i][j + 1]) { items.push({ op: '-', a: i }); i++ }
    else { items.push({ op: '+', b: j }); j++ }
  }
  while (i < n) { items.push({ op: '-', a: i }); i++ }
  while (j < m) { items.push({ op: '+', b: j }); j++ }
  return items
}

/** Collapse the edit script into change runs, then merge runs separated by ≤2·ctx equal lines. */
function hunksOf(items: DiffItem[]): Hunk[] {
  const runs: Hunk[] = []
  let ai = 0, bi = 0, cur: Hunk | null = null
  for (const it of items) {
    if (it.op === ' ') {
      if (cur) { cur.aEnd = ai; cur.bEnd = bi; runs.push(cur); cur = null }
      ai++; bi++
      continue
    }
    if (!cur) cur = { aStart: ai, aEnd: ai, bStart: bi, bEnd: bi, items: [] }
    cur.items.push(it)
    if (it.op === '-') ai++; else bi++
  }
  if (cur) { cur.aEnd = ai; cur.bEnd = bi; runs.push(cur) }
  const out: Hunk[] = []
  for (const r of runs) {
    const last = out[out.length - 1]
    if (last && r.aStart - last.aEnd <= 2 * DIFF_CTX && r.bStart - last.bEnd <= 2 * DIFF_CTX) {
      for (let k = last.aEnd; k < r.aStart; k++) last.items.push({ op: ' ', a: k, b: last.bEnd + (k - last.aEnd) })
      last.items.push(...r.items)
      last.aEnd = r.aEnd; last.bEnd = r.bEnd
    } else out.push({ ...r, items: [...r.items] })
  }
  return out
}

function emitHunks(a: string[], b: string[], hunks: Hunk[], ctx: number): string[] {
  const out: string[] = []
  let prevEndA = 0
  for (const h of hunks) {
    const gap = h.aStart - prevEndA
    if (gap > 2 * ctx) out.push(`… ${gap - 2 * ctx} unchanged line${gap - 2 * ctx === 1 ? '' : 's'} …`)
    const ctxStart = Math.max(prevEndA, h.aStart - ctx)
    for (let i = ctxStart; i < h.aStart && i < a.length; i++) out.push(`  ${clip(a[i])}`)
    out.push(`@@ -${h.aStart + 1},${h.aEnd - h.aStart} +${h.bStart + 1},${h.bEnd - h.bStart} @@`)
    for (const it of h.items) {
      if (it.op === ' ') out.push(`  ${clip(a[it.a!])}`)
      else if (it.op === '-') out.push(`- ${clip(a[it.a!])}`)
      else out.push(`+ ${clip(b[it.b!])}`)
    }
    const tailEnd = Math.min(a.length, h.aEnd + ctx)
    for (let i = h.aEnd; i < tailEnd; i++) out.push(`  ${clip(a[i])}`)
    prevEndA = tailEnd
  }
  return out
}

/**
 * A small, bounded unified-style context diff. `before === null` means a new file (all lines
 * added). Proper hunks: large unchanged gaps are elided (never printed), so an edit far into a
 * long file is fully visible. Change lines are never hidden; only context is trimmed when a
 * diff is too long. Huge files fall back to a common-prefix/suffix changed-region view.
 */
export function renderDiff(before: string | null, after: string): string {
  if (before === null) {
    const lines = after.split('\n')
    if (lines.length <= DIFF_MAX_LINES) return lines.map(l => `+ ${clip(l)}`).join('\n')
    return [...lines.slice(0, 40).map(l => `+ ${clip(l)}`), `… +${lines.length - 40} more lines`].join('\n')
  }
  const a = before.split('\n'), b = after.split('\n')
  if (a.length * b.length > 250_000) {
    let s = 0
    while (s < a.length && s < b.length && a[s] === b[s]) s++
    let e = 0
    while (e < a.length - s && e < b.length - s && a[a.length - 1 - e] === b[b.length - 1 - e]) e++
    const del = a.slice(s, a.length - e)
    const ins = b.slice(s, b.length - e)
    const show = (arr: string[], mark: string) => {
      const lines = arr.slice(0, 60).map(l => `${mark} ${clip(l)}`)
      if (arr.length > 60) lines.push(`… ${arr.length - 60} more lines`)
      return lines
    }
    return [`[large file; changes around line ${s + 1}]`, ...show(del, '-'), ...show(ins, '+')].join('\n')
  }
  const hunks = hunksOf(lineDiff(a, b))
  if (!hunks.length) return '(no textual change)'
  const estimate = hunks.reduce((sum, h) => sum + h.items.length + 2 * DIFF_CTX + 1, 0) + 2 * hunks.length
  const ctx = estimate > DIFF_MAX_LINES ? 0 : DIFF_CTX
  const out = emitHunks(a, b, hunks, ctx)
  if (out.length > DIFF_MAX_LINES) return [...out.slice(0, DIFF_MAX_LINES), `… diff cut at ${DIFF_MAX_LINES} lines`].join('\n')
  return out.join('\n')
}
