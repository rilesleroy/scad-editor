// Agent setup diagnostics, pure: classify what a user must do before a send can
// meaningfully run. No side effects, no signals, no fetch — the chat/UI layer feeds
// in the current facts and gets back a status. "ready" means configured, not that the
// upstream will accept the request.
import { PROVIDERS, provider } from './providers'

export type SetupInput = {
  providerId: string
  model: string
  needsKey: boolean
  hasKey: boolean
  modelListError: string | null
  chatError: string | null
}

export type SetupStatus =
  | { kind: 'ready'; message: string }
  | { kind: 'missing-key'; message: string }
  | { kind: 'missing-model'; message: string }
  | { kind: 'auth-error'; message: string }

/** Does this error text mean the stored credential was rejected (invalid key / 401 /
 *  unauthorized)? Narrow on purpose: rate limits (429) and missing endpoints (404) are
 *  NOT auth failures and must never be misclassified as one.
 */
export function isAuthError(text: string): boolean {
  return /(?:\b401\b|\b403\b|unauthori[sz]ed|authenticat|(?:invalid|incorrect|rejected)[^\n]{0,24}(?:api|x-api)[^\n]{0,24}key|(?:api|x-api)[^\n]{0,24}key[^\n]{0,24}(?:invalid|incorrect|rejected))/i.test(text)
}

/** The provider to fall back to when localStorage holds a stale or voice id. */
export const DEFAULT_LLM_PROVIDER = PROVIDERS[0].id

/** Keep only ids that are real LLM providers; voice/stale/unknown ids fall back to the
 *  default LLM provider. Never returns a voice id or an empty string.
 */
export function normalizeProviderId(id: string): string {
  const p = provider(id)
  return p && p.kind !== 'voice' ? id : DEFAULT_LLM_PROVIDER
}

const knownProviders = () => PROVIDERS.map(x => x.id).join(', ')

export function getAgentSetupStatus(input: SetupInput): SetupStatus {
  const p = provider(input.providerId)
  // Unknown/stale id (or a voice id): actionable, never a crash.
  if (!p || p.kind === 'voice') {
    return {
      kind: 'missing-key',
      message: `"${input.providerId}" is not a configured LLM provider — pick one of: ${knownProviders()}.`,
    }
  }
  // Missing key is the most fundamental blocker: there is nothing to send with.
  if (p.needsKey && !input.hasKey) {
    return {
      kind: 'missing-key',
      message: `${p.label} needs an API key. Add it in Settings (or set the ${p.env} environment variable) to chat.`,
    }
  }
  // A known credential rejection beats a missing model: fixing the key unblocks everything.
  const err = [input.modelListError, input.chatError].filter(Boolean).join(' ')
  if (err && isAuthError(err)) {
    return {
      kind: 'auth-error',
      message: `${p.label} rejected the stored key (${err.trim()}). Update the key in Settings or switch provider — this provider keeps failing until the key is fixed.`,
    }
  }
  if (!input.model) {
    return {
      kind: 'missing-model',
      message: `Pick a model for ${p.label} (or type a model id) to start chatting.`,
    }
  }
  return { kind: 'ready', message: '' }
}
