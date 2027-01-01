// redact.mjs: no credential reaches a page. Used by the collector (what it reads) and the page writer (every string it
// writes, a last pass), so a stored sentence or an agent's task cannot carry one either.
// The shapes of lib.sh (CM_JQ_TOKEN_RE): a known key prefix, or a long random word.
const TOKEN =
  /(?:sk-|sk_live_|sk_test_|rk_live_|rk_test_|ghp_|gho_|ghs_|ghu_|ghr_|github_pat_|xox[abeprs]-|xapp-|glpat-|whsec_|sbp_|sb_secret_|sntrys_|sntryu_|AKIA|ASIA|AIza|npm_|hf_|e2b_|cfut_|cfat_|eyJ)[A-Za-z0-9_\-.]{6,}[A-Za-z0-9_\-.+/=]*|(?<![A-Za-z0-9_\-+/=])[A-Za-z0-9_\-+/=]{40,}/g
// Every run is bounded, so no input makes a pattern cost more than a fixed amount per position.
const USERINFO = /\b[\w.+-]{0,64}:[^\s/]{0,2048}@(?=[\w.-]+)/g
export const WITHHELD = '(withheld)'

// A name that says it is secret, then = or :, then the value. The value is withheld to the end of its line; a value that
// opens a quote is withheld through the line that holds the closing quote (a backslash escapes the next character, even a
// line break). A quote that never closes ends its line, so the lines after it stay. Spans may overlap: the union goes.
const KEY = '(?:password|passwd|pwd|passphrase|secret|token|api[_-]?key)'
// Bounded on both sides of the name, so a long run of word characters costs a fixed amount per position.
const ASSIGN = new RegExp(`${KEY}[\\w-]{0,64}["'*_\`]{0,8}[ \\t]{0,16}[=:][ \\t]*`, 'gi')
// Nothing but marks left on the name's line: the value stands on the next one.
const NEXT_LINE = /[ \t*_`|>-]{0,32}[\r\n]\s{0,200}/y
const QUOTE_SCAN_MAX = 20_000

const lineEnd = (text, from) => {
  const n = text.slice(from).search(/[\r\n]/)
  return n === -1 ? text.length : from + n
}

/** The index just past the closing quote of a quote opened at `open`, or -1. */
const closingQuote = (text, open) => {
  const quote = text[open]
  const stop = Math.min(text.length, open + QUOTE_SCAN_MAX)
  for (let i = open + 1; i < stop; i++) {
    if (text[i] === '\\') {
      i++
    } else if (text[i] === quote) {
      return i + 1
    }
  }
  return -1
}

const withholdAssigned = (text) => {
  const spans = []
  ASSIGN.lastIndex = 0
  let m
  while ((m = ASSIGN.exec(text)) !== null) {
    let start = m.index + m[0].length
    NEXT_LINE.lastIndex = start
    const below = NEXT_LINE.exec(text)
    if (below) {
      start += below[0].length
    }
    // nothing after the name, or the value is already withheld (the second pass of mdSafe)
    if (start >= text.length || text.startsWith(WITHHELD, start)) {
      continue
    }
    let end = lineEnd(text, start)
    if (text[start] === '"' || text[start] === "'") {
      const close = closingQuote(text, start)
      if (close !== -1) {
        end = Math.max(end, lineEnd(text, close))
      }
    }
    spans.push([start, end])
  }
  let out = ''
  let at = 0
  for (const [s, e] of spans.sort((a, b) => a[0] - b[0])) {
    if (s < at) {
      at = Math.max(at, e)
      continue
    }
    out += text.slice(at, s) + WITHHELD
    at = e
  }
  return out + text.slice(at)
}

/** The text with every token that looks like a credential replaced. */
export const redact = (t) =>
  withholdAssigned(String(t ?? ''))
    .replace(/\bBearer\s+\S+/gi, `Bearer ${WITHHELD}`)
    .replace(/([a-z][a-z0-9+.-]{0,31}:\/\/)[^\s/]{0,2048}@/gi, `$1${WITHHELD}@`)
    .replace(USERINFO, `${WITHHELD}@`)
    .replace(TOKEN, WITHHELD)

/**
 * Text from outside the page writer (a pull request or issue title, a model sentence, a ledger line) cannot make a link,
 * an image, an html tag or a bare address on the owner's page: brackets become parentheses, angle brackets and backticks
 * go, and every `://` becomes a space, so no address keeps its scheme.
 */
const cleanText = (t) =>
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
    .replace(/[\s\p{Cc}\u2028\u2029]+/gu, ' ')
    // no leading mark of a heading, a quote or a list item
    .replace(/^[\s#>+*-]+/, '')
    .trim()

/** The same, for a line taken from the ledger or a lane: one word that looks like a credential withholds the token, not the line. */
export const mdSafe = (t) => redact(cleanText(redact(t)))

/** The same, for a line taken from the ledger or a lane. */
export const safeText = mdSafe

/** Every string of a value, redacted (keys such as ids and types are kept). */
export function redactDeep(v) {
  if (typeof v === 'string') {
    return redact(v)
  }
  if (Array.isArray(v)) {
    return v.map(redactDeep)
  }
  if (v && typeof v === 'object') {
    return Object.fromEntries(
      Object.entries(v).map(([k, x]) => [
        k,
        ['id', 'type', 'kind', 'selection'].includes(k) ? x : redactDeep(x)
      ])
    )
  }
  return v
}
