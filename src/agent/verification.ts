// Verification summarisation: a pure, dependency-free fold over per-file verification results.
// The heavy lifting (evaluating .scad models, simulating netlists) lives in tools.ts verifyFiles;
// this module only decides the run-level verdict and shapes the payload for the UI/status card.
export type VerificationStatus = 'passed' | 'failed' | 'unverified'
export type FileVerification = { path: string; status: VerificationStatus; details: string[] }
export type RunVerification = { status: VerificationStatus; files: FileVerification[]; repairs: number }

/** Collapse per-file results into one run verdict. Failed always wins; with no failures, anything
 *  left unverified keeps the whole run unverified — we never claim a pass we did not fully
 *  establish. No changes yields unverified (the UI explains why). Pure: no model calls, loops or
 *  signals here. */
export function summarizeVerification(files: FileVerification[], repairs: number): RunVerification {
  if (!files.length) return { status: 'unverified', files: [], repairs }
  const status: VerificationStatus = files.some(f => f.status === 'failed')
    ? 'failed'
    : files.some(f => f.status === 'unverified')
      ? 'unverified'
      : 'passed'
  return { status, files, repairs }
}
