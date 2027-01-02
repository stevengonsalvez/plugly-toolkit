// collect-ledger.mjs: what collect.mjs reads from the ledger: lanes, blockers, asks.
import { readFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { safeText } from './redact.mjs'

/** A lane's own words for the owner: no process ids, no cm: tags. */
export const plain = (t) =>
  String(t ?? '')
    .replace(/\s*\((?:pids?|pid)[^)]*\)/gi, '')
    .replace(/\bcm:[a-z-]+\s*/gi, '')
    .replace(/\s{2,}/g, ' ')
    .trim()

/** What an agent does, in words: the task it was given, never a comment line such as `cm:x done freed=4`. */
export const ownerWords = (t) => {
  if (/^\s*cm:/i.test(String(t ?? ''))) {
    return ''
  }
  const s = plain(String(t ?? ''))
    .replace(/\s+/g, ' ')
    .trim()
  if (
    !s ||
    /^(adopted at first boot|null|undefined)$/i.test(s) ||
    /^adopted by lane-health/i.test(s) ||
    /\b[a-z]+=\S+/.test(s)
  ) {
    return ''
  }
  return s.slice(0, 120)
}

export function readLedger(home, sources) {
  // the same override as cm_ledger_path in lib.sh
  const path = process.env.CM_LEDGER || join(home, 'ledger.json')
  if (!existsSync(path)) {
    throw new Error('no ledger in the state directory')
  }
  const l = JSON.parse(readFileSync(path, 'utf8'))
  sources.ledgerAt = l.health?.checkedAt ?? null
  return l
}

/**
 * The entry of repos a ledger row works in, as the `repo` of its items: nothing for the first (and with one entry always),
 * null when it cannot be told, so that the lane is tied to no repository.
 */
const repoOfRow = (ledger, key, w, repos) => {
  if (repos.length < 2) {
    return undefined
  }
  let name = w.repo
  if (!name) {
    const same = Object.values(ledger.prs ?? {}).filter((p) => p.number === Number(w.pr))
    const driven = same.filter((p) => p.driver === key)
    const pick = driven.length ? driven : same
    if (pick.length > 1) {
      return null
    }
    name = pick[0]?.repo
  }
  if (!name) {
    return undefined
  }
  const wanted = String(name).toLowerCase()
  const slugs = repos.map((r) => String(r.slug).toLowerCase())
  const full = slugs.indexOf(wanted)
  const short = slugs.filter((s) => s.split('/')[1] === wanted)
  const found = full >= 0 ? slugs[full] : short.length === 1 ? short[0] : null
  return found === slugs[0] ? undefined : found
}

// puts the live lanes in the facts; answers which lane each change belongs to: by its number, and `owner/name#number`
// for a repository other than the first
export function ledgerLanes(ledger, facts, now, repos = []) {
  const prLane = new Map()
  const quiet = new Set(['retired', 'done', 'torn-down', 'teardown', 'gone'])
  const toPr = [] // [pr, names, alive]
  for (const [key, w] of Object.entries(ledger.workers ?? {})) {
    const known = !(quiet.has(w.state) || w.kind === 'retired' || !(w.host ?? ''))
    // an agent counts only with a positive health word; none, or one the check does not know, means not found alive
    const word = w.health?.word ?? null
    const lastAt = w.live?.lastTranscriptAt ?? w.lastOutputAt ?? w.updatedAt ?? null
    // `stopped` is a finding, not an unknown: it should run and has no process, which the colour rules must see
    const found = ['running', 'idle', 'waiting on you', 'stuck', 'stopped', 'asleep'].includes(word)
    const silent = word !== 'asleep' && (!lastAt || now - Date.parse(lastAt) > 7 * 86400000)
    const repo = repoOfRow(ledger, key, w, repos)
    if (w.pr != null && repo !== null) {
      const alive = known && found && !silent && word !== 'stopped'
      const at = repo ? `${repo}#${Number(w.pr)}` : Number(w.pr)
      toPr.push([at, [key, w.lane].filter(Boolean), alive])
    }
    if (!known) {
      continue
    }
    facts.lanes.push({
      name: key,
      lane: w.lane ?? null,
      host: w.host,
      word: word ?? 'unknown',
      kind: w.kind ?? null,
      pr: w.pr ?? null,
      ...(repo !== undefined && { repo }),
      task: safeText(ownerWords(w.task)),
      meaning: safeText(plain(w.health?.meaning)).slice(0, 200),
      dead: !found || silent,
      lastAt,
      // assigned is what it was given, working is what runs: a stopped one has the first only
      assigned: w.state === 'running',
      working: w.state === 'running' && ['running', 'stuck'].includes(word)
    })
  }
  // a change belongs to the agent that is alive now; a dead one is only the fallback
  for (const [n, names, alive] of toPr) {
    if (!prLane.has(n) || (alive && !prLane.get(n).alive)) {
      prLane.set(n, { names, alive })
    }
  }
  return prLane
}

export function ledgerBlockers(ledger, facts) {
  for (const [id, b] of Object.entries(ledger.blockers ?? {})) {
    if (b.status !== 'open' || b.resolvedAt || b.liftedAt) {
      continue
    }
    facts.blockers.push({
      id,
      what: safeText(String(b.what ?? b.note ?? id)).slice(0, 200),
      since: b.since ?? b.at ?? null
    })
  }
}

export function ledgerNeeds(ledger, facts, config) {
  // what needs the owner: the list the concertmaster keeps in the ledger. Agent states never go here.
  for (const n of ledger[config.needs?.ledger_key ?? 'ownerNeeds'] ?? []) {
    if (!n?.id || !n.text) {
      continue
    }
    facts.needs.push({
      id: `need:${n.id}`,
      kind: 'ledger',
      text: safeText(String(n.text)).slice(0, 200),
      since: n.since ?? null,
      feature: n.feature ?? null,
      item: n.item ?? null
    })
  }
}
