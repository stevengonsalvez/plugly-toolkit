// model-features.mjs: the per-feature step of model.mjs: the reasons of a feature and its colour. Pure.
import { keyOf, mainRepo, namesRepo, storedKey } from './keys.mjs'
import { mdSafe, redact } from './redact.mjs'
import { cleanTitle, globToRe, ms, ownsIssuesOf } from './titles.mjs'

const RANK = { red: 0, amber: 1, blue: 2, green: 3, grey: 4 }

export const minutes = (a, b) => Math.round((b - a) / 60000)

export const asLines = (s, n = 200) =>
  String(s).length > n ? `${String(s).slice(0, n - 1)}…` : String(s)

export const blockerFeatures = (b, features) =>
  features.filter((f) => (f.blockers ?? []).some((g) => globToRe(g).test(b.id))).map((f) => f.id)

function featureParts(
  f,
  { changes, openPrs, lanes, facts, faultIssues, blockers, needsAll, features, config }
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
  const openIssues = (facts.issues ?? []).filter(
    (i) => ownsIssuesOf(f, i, mainRepo(config)) && (f.issues ?? []).includes(i.number)
  )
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

// A required check of another repository than the first one belongs to the features that name it, else to the checks feature.
const checksOf = (f, repo, { config, features }) =>
  features.some((x) => namesRepo(x, repo))
    ? namesRepo(f, repo)
    : f.id === config.checks?.feature

// A repository that could not be read makes its own features unsure: those that name it; and those that name none, when
// it is the first repository or no feature names it (its changes may then belong to any of them).
const drawsFrom = (f, repo, { config, features }) =>
  namesRepo(f, repo) ||
  (!f.repos?.length &&
    (repo === mainRepo(config) || !features.some((x) => namesRepo(x, repo))))

// what is broken or held up
function redReasons(f, own, ctx) {
  const { config, openPrs, mainFailed, repoFailed = [], interval, nowMs } = ctx
  const main = mainRepo(config)
  const { open, activeLanes, faults, myBlockers } = own
  const cand = []
  for (const p of open.filter((x) => x.failed.length)) {
    cand.push({
      colour: 'red',
      key: `check:${keyOf(p, main)}`,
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
  for (const r of repoFailed.filter((x) => x.failed.length && checksOf(f, x.repo, ctx))) {
    cand.push({
      colour: 'red',
      key: `main:${r.repo}`,
      reason: `A required check failed on the main branch of ${r.repo}`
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
      colour: (config.faults?.amber ?? []).some(
        (a) => String(a).toLowerCase() === keyOf(i, main) || (!i.repo && a === i.number)
      )
        ? 'amber'
        : 'red',
      key: `fault:${keyOf(i, main)}`,
      reason: `Live fault: ${asLines(mdSafe(cleanTitle(redact(i.title))), 80)}`,
      since: i.createdAt
    })
  }
  for (const l of activeLanes) {
    const quiet = l.lastAt ? minutes(ms(l.lastAt), nowMs) : Infinity
    const hasWork =
      l.working ||
      l.assigned ||
      (l.pr && openPrs.some((p) => p.number === Number(l.pr) && p.repo === l.repo))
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
function amberReasons(f, own, ctx) {
  const { config, stale, requiredChecks } = ctx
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
      // a source of another repository than the first one is named `github owner/name`
      const [source, repo] = s.name.split(' ')
      if (source === 'ledger' || (source === 'github' && drawsFrom(f, repo ?? mainRepo(config), ctx))) {
        const from = source === 'github' ? `from GitHub${repo ? ` (${repo})` : ''}` : 'about the agents'
        cand.push({ colour: 'amber', key: `stale:${s.name}`, reason: `Facts ${from} ${s.why}` })
      }
    }
  }
  for (const s of stale.filter((x) => x.name.startsWith('checks '))) {
    const repo = s.name.split(' ')[1]
    if (checksOf(f, repo, ctx)) {
      cand.push({
        colour: 'amber',
        key: `stale:${s.name}`,
        reason: `The required checks on the main branch of ${repo} could not be read`
      })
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
function workReasons(own) {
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
    const merged = shipped.filter((c) => c.byMerge).length
    const how =
      merged === 0
        ? 'are in a published version'
        : merged === shipped.length
          ? 'are in a published version (merging ships)'
          : `are shipped, ${merged} of them by merging`
    cand.push({ colour: 'green', key: 'done', reason: `All ${shipped.length} changes ${how}` })
  }
  return cand
}

function colourOf(f, cand, { prev, now, config }) {
  const full = (k) => storedKey(k, mainRepo(config))
  const prevF = prev?.features ?? {}
  cand.sort((a, b) => RANK[a.colour] - RANK[b.colour])
  const top = cand[0]
  const more = cand.filter((c) => c.colour === top.colour).length - 1
  const reason = more > 0 ? `${top.reason} (and ${more} more)` : top.reason
  const p = prevF[f.id]
  // how long it has been so: the source's own time when it has one, else the first snapshot that saw it; the first page knows nothing
  const since =
    p && p.colour === top.colour && full(p.key) === full(top.key)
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
    // merged changes of this feature that no release is known to hold or not to hold
    unsure: mine.filter((c) => c.uncertain).length,
    // a repository it draws from was not read: its counts are unknown, never 0
    unread: Object.entries(ctx.facts.sources ?? {}).some(([name, source]) => {
      const [kind, repo] = name.split(' ')
      return kind === 'github' && source.ok === false && drawsFrom(f, repo ?? mainRepo(ctx.config), ctx)
    }),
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
