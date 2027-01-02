// model-features.mjs: the per-feature step of model.mjs: the reasons of a feature and its colour. Pure.
import { mdSafe, redact } from './redact.mjs'
import { cleanTitle, globToRe, ms } from './titles.mjs'

const RANK = { red: 0, amber: 1, blue: 2, green: 3, grey: 4 }

export const minutes = (a, b) => Math.round((b - a) / 60000)

export const asLines = (s, n = 200) =>
  String(s).length > n ? `${String(s).slice(0, n - 1)}…` : String(s)

export const blockerFeatures = (b, features) =>
  features.filter((f) => (f.blockers ?? []).some((g) => globToRe(g).test(b.id))).map((f) => f.id)

function featureParts(
  f,
  { changes, openPrs, lanes, facts, faultIssues, blockers, needsAll, features }
) {
  const mine = changes.filter(
    (c) => (c.feature ?? (c.technical ? 'technical' : 'unsorted')) === f.id
  )
  const waiting = mine.filter((c) => !c.inVersion && !c.uncertain)
  const shipped = mine.filter((c) => c.inVersion)
  const open = openPrs.filter((p) => (p.feature ?? 'unsorted') === f.id)
  const fLanes = lanes.filter((l) => (l.feature ?? 'unsorted') === f.id)
  const activeLanes = fLanes.filter((l) => l.word !== 'asleep')
  const sleeping = fLanes.length - activeLanes.length
  const openIssues = (facts.issues ?? []).filter((i) => (f.issues ?? []).includes(i.number))
  const faults = faultIssues.filter((i) => (i.feature ?? 'unsorted') === f.id)
  const myBlockers = blockers.filter((b) => blockerFeatures(b, features).includes(f.id))
  const needs = needsAll.filter((n) => (n.feature ?? 'unsorted') === f.id)
  return {
    mine,
    waiting,
    shipped,
    open,
    activeLanes,
    sleeping,
    openIssues,
    faults,
    myBlockers,
    needs
  }
}

// what is broken or held up
function redReasons(f, own, { config, openPrs, mainFailed, interval, nowMs }) {
  const { open, activeLanes, faults, myBlockers } = own
  const cand = []
  for (const p of open.filter((x) => x.failed.length)) {
    cand.push({
      colour: 'red',
      key: `check:${p.number}`,
      reason: `A check failed on "${p.sentence}"`
    })
  }
  if (mainFailed.length && f.id === config.checks?.feature) {
    cand.push({
      colour: 'red',
      key: 'main',
      reason: 'A required check failed on the main branch'
    })
  }
  for (const b of myBlockers) {
    cand.push({
      colour: 'red',
      key: `blocker:${b.id}`,
      reason: `Held up: ${asLines(b.what ?? b.id, 90)}`,
      since: b.since
    })
  }
  for (const i of faults) {
    cand.push({
      colour: (config.faults?.amber ?? []).includes(i.number) ? 'amber' : 'red',
      key: `fault:${i.number}`,
      reason: `Live fault: ${asLines(mdSafe(cleanTitle(redact(i.title))), 80)}`,
      since: i.createdAt
    })
  }
  for (const l of activeLanes) {
    const quiet = l.lastAt ? minutes(ms(l.lastAt), nowMs) : Infinity
    const hasWork =
      l.working || l.assigned || (l.pr && openPrs.some((p) => p.number === Number(l.pr)))
    if (hasWork && ['stopped', 'stuck'].includes(l.word) && quiet > 2 * interval) {
      cand.push({
        colour: 'red',
        key: `silent:${l.name}`,
        reason: `${l.name} has work and shows no sign of life`,
        since: l.lastAt
      })
    }
  }
  return cand
}

// what needs a look
function amberReasons(f, own, { config, stale, requiredChecks }) {
  const { mine, open, activeLanes, openIssues, needs } = own
  const staleNames = new Set(stale.map((s) => s.name))
  const cand = []
  if (needs.length) {
    cand.push({
      colour: 'amber',
      key: 'needs',
      reason: `Waits for you: ${needs.length} ${needs.length === 1 ? 'question' : 'questions'}`,
      since: needs
        .map((n) => n.since)
        .filter(Boolean)
        .sort()[0]
    })
  }
  if (f.id !== 'unsorted') {
    for (const s of stale) {
      if (['github', 'ledger'].includes(s.name)) {
        cand.push({
          colour: 'amber',
          key: `stale:${s.name}`,
          reason: `Facts ${s.name === 'github' ? 'from GitHub' : 'about the agents'} ${s.why}`
        })
      }
    }
  }
  if (f.id === config.checks?.feature && requiredChecks.size && staleNames.has('checks')) {
    cand.push({
      colour: 'amber',
      key: 'stale:checks',
      reason: 'The required checks on the main branch could not be read'
    })
  }
  const haveWork = open.length > 0 || openIssues.length > 0
  if (
    f.id !== 'unsorted' &&
    haveWork &&
    activeLanes.length > 0 &&
    activeLanes.every((l) => l.word === 'idle')
  ) {
    cand.push({
      colour: 'amber',
      key: 'idle',
      reason: 'Work is assigned and every agent on it is idle'
    })
  }
  if (f.id === 'unsorted' && (mine.length || open.length || activeLanes.length)) {
    const n = mine.length + open.length + activeLanes.length
    cand.push({
      colour: 'amber',
      key: 'unsorted',
      reason: `${n} ${n === 1 ? 'item' : 'items'} match no feature yet`
    })
  }
  return cand
}

// what is in work, uncertain or done
function workReasons(own, { hasVersions }) {
  const { mine, waiting, shipped, open, activeLanes, openIssues, myBlockers } = own
  const cand = []
  const running = activeLanes.filter(
    (l) => l.word !== 'stopped' && (l.word === 'running' || l.working)
  ).length
  // work that is assigned to a stopped agent is still open, but nobody is working on it
  const halted = activeLanes.filter((l) => l.word === 'stopped' && (l.assigned || l.working)).length
  if (open.length || running || halted || waiting.length || openIssues.length) {
    const parts = []
    if (open.length) {
      parts.push(`${open.length} in review or in work`)
    }
    if (running) {
      parts.push(`${running} ${running === 1 ? 'agent' : 'agents'} working`)
    }
    if (halted) {
      parts.push(`${halted} ${halted === 1 ? 'agent' : 'agents'} with work, not running`)
    }
    if (waiting.length) {
      parts.push(`${waiting.length} merged, not published yet`)
    }
    if (!parts.length && openIssues.length) {
      parts.push(`${openIssues.length} open ${openIssues.length === 1 ? 'issue' : 'issues'}`)
    }
    cand.push({ colour: 'blue', key: 'work', reason: parts.join(', ') })
  }
  const uncertain = mine.filter((c) => c.uncertain)
  if (uncertain.length) {
    cand.push({
      colour: 'amber',
      key: 'release-unknown',
      reason: `Unsure: ${uncertain.length} merged ${uncertain.length === 1 ? 'change' : 'changes'} cannot be placed, the release history could not be read`
    })
  }
  if (
    shipped.length &&
    !uncertain.length &&
    !waiting.length &&
    !open.length &&
    !openIssues.length &&
    !running &&
    !halted &&
    !myBlockers.length
  ) {
    cand.push({
      colour: 'green',
      key: 'done',
      reason: `All ${shipped.length} changes are in a published version${hasVersions ? '' : ' (merging ships)'}`
    })
  }
  return cand
}

function colourOf(f, cand, { prev, now }) {
  const prevF = prev?.features ?? {}
  cand.sort((a, b) => RANK[a.colour] - RANK[b.colour])
  const top = cand[0]
  const more = cand.filter((c) => c.colour === top.colour).length - 1
  const reason = more > 0 ? `${top.reason} (and ${more} more)` : top.reason
  const p = prevF[f.id]
  // how long it has been so: the source's own time when it has one, else the first snapshot that saw it; the first page knows nothing
  const since =
    p && p.colour === top.colour && p.key === top.key
      ? p.since
      : top.since && top.colour !== 'blue' && top.colour !== 'green'
        ? top.since
        : prev
          ? now
          : null
  return { colour: top.colour, key: top.key, reason, since }
}

function featureRow(f, ctx) {
  const own = featureParts(f, ctx)
  const {
    mine,
    waiting,
    shipped,
    open,
    activeLanes,
    sleeping,
    openIssues,
    faults,
    myBlockers,
    needs
  } = own
  // candidate reasons, each { colour, key, reason }
  const cand = [...redReasons(f, own, ctx), ...amberReasons(f, own, ctx), ...workReasons(own, ctx)]
  if (!cand.length) {
    cand.push({
      colour: 'grey',
      key: 'asleep',
      reason:
        activeLanes.length === 0 && mine.length === 0 ? 'Asleep, nothing assigned' : 'Nothing open'
    })
  }
  const { colour, key, reason, since } = colourOf(f, cand, ctx)
  return {
    id: f.id,
    name: f.name,
    sentence: f.sentence,
    colour,
    key,
    reason,
    since,
    reasons: cand,
    waiting,
    shipped,
    open,
    lanes: activeLanes,
    sleeping,
    openIssues,
    faults,
    blockers: myBlockers,
    needs
  }
}

export function featureRows(ctx) {
  const { features } = ctx
  const rows = [
    ...features.map((f) => ({ ...f })),
    {
      id: 'unsorted',
      name: 'Not sorted',
      sentence:
        'Changes and agents that match no feature yet. The concertmaster sorts them in features.yaml.',
      issues: []
    }
  ]
  return rows.map((f) => featureRow(f, ctx))
}
