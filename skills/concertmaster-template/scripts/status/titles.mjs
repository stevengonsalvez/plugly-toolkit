// titles.mjs: reading a change title and placing a change: which feature it belongs to, which version holds it.
// Pure; model.mjs re-exports what the tests and page.mjs use.

import { namesRepo } from './keys.mjs'

export const ms = (iso) => (iso ? Date.parse(iso) : Number.NaN)

export function globToRe(glob) {
  const esc = String(glob)
    .replace(/[.+^${}()|[\]\\]/g, '\\$&')
    .replace(/\*/g, '.*')
    .replace(/\?/g, '.')
  return new RegExp(`^${esc}$`, 'i')
}

/** "feat(voice)!: Talk to it (#12)" -> { type: 'feat', scope: 'voice', subject: 'Talk to it' } */
export function parseTitle(title) {
  const m = /^\s*([a-z]+)(?:\(([^)]*)\))?!?:\s*(.*)$/i.exec(String(title ?? ''))
  const type = m ? m[1].toLowerCase() : null
  const scopes =
    m && m[2]
      ? m[2]
          .split(/[,/]/)
          .map((s) => s.trim().toLowerCase())
          .filter(Boolean)
      : []
  const rest = m ? m[3] : String(title ?? '')
  return { type, scopes, subject: rest.replace(/\s*\(#\d+\)\s*$/, '').trim() }
}

/** The title as words for the owner: no type, no scope, no numbers. */
export function cleanTitle(title) {
  let s = parseTitle(title)
    .subject.replace(/\(#\d+\)/g, '')
    .replace(/#\d+/g, '')
    .replace(/\s{2,}/g, ' ')
    .trim()
  s = s.replace(/[\s,;:(]+$/, '')
  if (!s) {
    return 'A change without a description'
  }
  return s.charAt(0).toUpperCase() + s.slice(1)
}

// ---------- which feature ----------

const words = (title) => String(title ?? '').toLowerCase()
const hasWord = (title, w) =>
  new RegExp(
    `(^|[^a-z0-9])${String(w)
      .toLowerCase()
      .replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}($|[^a-z0-9])`
  ).test(words(title))

/** Whether a feature's issue numbers count for an item: in the repositories the feature names, else in the first one. */
export const ownsIssuesOf = (f, item, first) =>
  f.repos?.length ? namesRepo(f, item.repo ?? first) : !item.repo

/**
 * Order: the issue a change closes; the repository a feature names; the title scope of a feature; a word of its title;
 * its agent; last, the scope or a title word of a fallback feature (the app itself). Else null (Not sorted).
 */
export function featureOf(item, features, first = '') {
  const issues = item.issues ?? []
  for (const f of features) {
    if (ownsIssuesOf(f, item, first) && issues.some((n) => (f.issues ?? []).includes(n))) {
      return f.id
    }
  }
  // a question for the owner is of no repository
  const named = item.question ? null : features.find((f) => namesRepo(f, item.repo ?? first))
  if (named) {
    return named.id
  }
  const scopes = item.scopes ?? parseTitle(item.title).scopes
  const main = features.filter((f) => !f.fallback)
  for (const f of main) {
    if (scopes.some((s) => (f.scopes ?? []).map((x) => x.toLowerCase()).includes(s))) {
      return f.id
    }
  }
  for (const f of main) {
    if ((f.words ?? []).some((w) => hasWord(parseTitle(item.title).subject, w))) {
      return f.id
    }
  }
  for (const name of item.lanes ?? (item.lane ? [item.lane] : [])) {
    for (const f of main) {
      if ((f.lanes ?? []).some((g) => globToRe(g).test(name))) {
        return f.id
      }
    }
  }
  for (const f of features.filter((x) => x.fallback)) {
    if (
      scopes.some((s) => (f.scopes ?? []).map((x) => x.toLowerCase()).includes(s)) ||
      (f.words ?? []).some((w) => hasWord(parseTitle(item.title).subject, w))
    ) {
      return f.id
    }
  }
  return null
}

export function laneFeature(name, features) {
  for (const f of features) {
    if ((f.lanes ?? []).some((g) => globToRe(g).test(name))) {
      return f.id
    }
  }
  return null
}

// ---------- which version ----------

/**
 * The first published version of each track that holds a change. `versions` are the published ones with the set of
 * change numbers each contains (squash merges, merge commits and release-branch copies are resolved by the collector
 * into that set). A merged change no version holds is `null` for the track.
 */
export function versionOf(number, versions) {
  const out = {}
  const byTrack = new Map()
  for (const v of versions) {
    if (!byTrack.has(v.track)) {
      byTrack.set(v.track, [])
    }
    byTrack.get(v.track).push(v)
  }
  for (const [track, list] of byTrack) {
    const sorted = [...list].sort((a, b) => ms(a.publishedAt) - ms(b.publishedAt))
    const hit = sorted.find((v) => (v.prs ?? []).includes(number))
    out[track] = hit ? hit.version : null
  }
  return out
}
