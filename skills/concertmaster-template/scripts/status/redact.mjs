// redact.mjs: no credential reaches a page. Used by the collector (what it reads) and the page writer (every string it
// writes, a last pass), so a stored sentence or an agent's task cannot carry one either.
const TOKEN = /(?:sk-|ghp_|gho_|ghs_|github_pat_|xox[abp]-|eyJ)[A-Za-z0-9_\-.]{6,}|\b[A-Za-z0-9_\-+/=]{40,}\b/g;
export const WITHHELD = '[withheld]';

/** The text with every token that looks like a credential replaced. */
export const redact = (t) => String(t ?? '').replace(/\bBearer\s+\S+/gi, `Bearer ${WITHHELD}`).replace(TOKEN, WITHHELD);

/** The same, for a line taken from the ledger or a lane: one word that looks like a credential withholds the token, not the line. */
export const safeText = redact;

/** Every string of a value, redacted (keys such as ids and types are kept). */
export function redactDeep(v) {
  if (typeof v === 'string') return redact(v);
  if (Array.isArray(v)) return v.map(redactDeep);
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, ['id', 'type', 'kind', 'selection'].includes(k) ? x : redactDeep(x)]));
  return v;
}
