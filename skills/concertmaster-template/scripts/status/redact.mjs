// redact.mjs: no credential reaches a page. Used by the collector (what it reads) and the page writer (every string it
// writes, a last pass), so a stored sentence or an agent's task cannot carry one either.
const TOKEN = /(?:sk-|ghp_|gho_|ghs_|github_pat_|xox[abp]-|eyJ)[A-Za-z0-9_\-.]{6,}|\b[A-Za-z0-9_\-+/=]{40,}\b/g;
export const WITHHELD = '[withheld]';

/** The text with every token that looks like a credential replaced. */
export const redact = (t) => String(t ?? '').replace(/\bBearer\s+\S+/gi, `Bearer ${WITHHELD}`).replace(TOKEN, WITHHELD);

/**
 * Text from outside the page writer (a pull request or issue title, a model sentence, a ledger line) cannot make a link,
 * an image, an html tag or a bare address on the owner's page: brackets become parentheses, angle brackets and backticks
 * go, and every `://` becomes a space, so no address keeps its scheme.
 */
export const mdSafe = (t) =>
  String(t ?? '')
    // a backslash would decode to the character after it: gone before the address rules look
    .replace(/\\/g, '')
    .replace(/\[/g, '(')
    .replace(/\]/g, ')')
    .replace(/[<>`]/g, '')
    // after the brackets and tags are out, so `https:www.//host` and `ht<t>ps://host` are one address by now
    .replace(/www\./gi, ' ')
    // an entity shape (`&#58;`, `&colon;`) stays text: it cannot decode into a `:` or a `/` of an address
    .replace(/&(?=#|[a-z]+;)/gi, '& ')
    .replace(/:\/\//g, ' ')
    // one line: a break cannot start a heading, a list or a quote of its own
    .replace(/[\s\u0000-\u001f\u007f\u2028\u2029]+/g, ' ')
    // no leading mark of a heading, a quote or a list item
    .replace(/^[\s#>+*-]+/, '')
    .trim();

/** The same, for a line taken from the ledger or a lane: one word that looks like a credential withholds the token, not the line. */
export const safeText = (t) => redact(mdSafe(t));

/** Every string of a value, redacted (keys such as ids and types are kept). */
export function redactDeep(v) {
  if (typeof v === 'string') return redact(v);
  if (Array.isArray(v)) return v.map(redactDeep);
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, ['id', 'type', 'kind', 'selection'].includes(k) ? x : redactDeep(x)]));
  return v;
}
