// model.mjs: the pure step of /cm-status. Facts in, colours out. No network, no clock (the caller passes `now`), no
// project names: everything about a project comes in through `config` (features.yaml as JSON).
//
//   buildModel({ facts, config, words, prev, now }) -> model
//
// `facts` is what collect.mjs wrote (see its header). `words` maps a change number to { sentence, try }. `prev` is the
// last snapshot (or null). The model is plain data; page.mjs turns it into a page, a chat text or an explainer.

import { mdSafe } from './redact.mjs'

export const COLOURS = ['red', 'amber', 'blue', 'green', 'grey']
const RANK = { red: 0, amber: 1, blue: 2, green: 3, grey: 4 }

// ---------- small helpers ----------

export function globToRe(glob) {
  const esc = String(glob)
    .replace(/[.+^${}()|[\]\\]/g, '\\$&')
    .replace(/\*/g, '.*')
    .replace(/\?/g, '.')
  return new RegExp(`^${esc}$`, 'i')
}

const minutes = (a, b) => Math.round((b - a) / 60000)
const ms = (iso) => (iso ? Date.parse(iso) : Number.NaN)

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

const asLines = (s, n = 200) => (String(s).length > n ? `${String(s).slice(0, n - 1)}…` : String(s))

// ---------- which feature ----------

const words = (title) => String(title ?? '').toLowerCase()
const hasWord = (title, w) =>
  new RegExp(
    `(^|[^a-z0-9])${String(w)
      .toLowerCase()
      .replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}($|[^a-z0-9])`
  ).test(words(title))

/**
 * Order: the issue a change closes; the title scope of a feature; a word of its title; its agent; last, the scope of a
 * fallback feature (the app itself). Else null (Not sorted).
 */
export function featureOf(item, features) {
  const issues = item.issues ?? []
  for (const f of features) {
    if (issues.some((n) => (f.issues ?? []).includes(n))) {
      return f.id
    }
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
    if (scopes.some((s) => (f.scopes ?? []).map((x) => x.toLowerCase()).includes(s))) {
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

// ---------- the model ----------

export function buildModel({ facts, config, words = {}, prev = null, base, now }) {
  // `prev` is the last snapshot (how long a feature has been so). `base` is what "new since you looked" compares with:
  // the same by default, null for the last 24 hours, or an older snapshot when the last page was not opened yet.
  const cmp = base === undefined ? prev : base
  const features = config.features ?? []
  const interval = config.project?.interval_minutes ?? 15
  const hasVersions = Boolean(config.versions?.tracks?.length)
  const tracks = config.versions?.tracks ?? []
  const techTypes = new Set((config.technical?.types ?? []).map((s) => s.toLowerCase()))
  const techScopes = new Set((config.technical?.scopes ?? []).map((s) => s.toLowerCase()))
  const faultLabels = new Set((config.faults?.labels ?? []).map((s) => s.toLowerCase()))
  const requiredChecks = new Set(config.checks?.required ?? [])
  const nowMs = ms(now)
  const skipped0 = new Set((config.versions?.skipped ?? []).map(String))
  const allVersions = (facts.versions ?? []).filter((v) => !skipped0.has(String(v.version)))
  const conflicts = (facts.versions ?? []).filter((v) => skipped0.has(String(v.version)))
  const skipped = new Set((config.versions?.skipped ?? []).map(String))
  const factCuts = (facts.cuts ?? []).filter((k) => !skipped.has(String(k.version)))

  // --- sources: missing or out of date ---
  const stale = []
  for (const [name, s] of Object.entries(facts.sources ?? {})) {
    const age = s.at ? minutes(ms(s.at), nowMs) : Infinity
    if (s.ok === false || age > 2 * interval) {
      stale.push({
        name,
        why: s.ok === false ? 'could not be read' : `is ${age} minutes old`,
        error: s.error ?? null
      })
    }
  }
  for (const v of conflicts) {
    stale.push({
      name: 'versions',
      why: `holds a release record for ${v.version}, which the config says is skipped; it is not counted as published`,
      error: null
    })
  }
  const staleNames = new Set(stale.map((s) => s.name))

  // --- changes: sorted, versioned ---
  // A release of unknown content makes "merged, not published" unknowable for every change not found in another.
  const releaseUnknown = hasVersions && allVersions.some((v) => v.unknown)
  const changes = (facts.merged ?? []).map((c) => {
    const pt = parseTitle(c.title)
    let feature = featureOf({ ...c, scopes: pt.scopes }, features)
    const guess = words[c.number]?.feature
    const guessed = !feature && Boolean(guess) && features.some((f) => f.id === guess)
    if (guessed) {
      feature = guess
    }
    const technical =
      (pt.type && techTypes.has(pt.type)) || pt.scopes.some((s) => techScopes.has(s))
    const versions = hasVersions ? versionOf(c.number, allVersions) : {}
    const inVersion = hasVersions
      ? Object.values(versions).some(Boolean)
      : Boolean(config.project?.merge_ships)
    const cut = !inVersion
      ? (factCuts
          .filter((k) => (k.prs ?? []).includes(c.number))
          .map((k) => k.version)
          .sort(cmpVersion)[0] ?? null)
      : null
    const w = words[c.number] ?? null
    return {
      number: c.number,
      title: c.title,
      mergedAt: c.mergedAt,
      feature,
      guessed,
      technical,
      versions,
      inVersion,
      uncertain: releaseUnknown && !inVersion,
      cut,
      sentence: mdSafe(w?.sentence ?? cleanTitle(c.title)),
      hasWords: Boolean(w?.sentence),
      try: w?.try == null ? null : mdSafe(w.try)
    }
  })

  const openPrs = (facts.open ?? []).map((p) => {
    const pt = parseTitle(p.title)
    const failed = (p.failed ?? []).filter((n) =>
      requiredChecks.size === 0 ? false : requiredChecks.has(n)
    )
    return {
      ...p,
      feature: featureOf({ ...p, scopes: pt.scopes }, features),
      sentence: mdSafe(cleanTitle(p.title)),
      failed
    }
  })

  const openBy = (l) =>
    openPrs.find(
      (p) =>
        (l.pr != null && p.number === Number(l.pr)) ||
        (p.lanes ?? []).includes(l.name) ||
        (l.lane && (p.lanes ?? []).includes(l.lane))
    )
  const shownWord = (w) => (w === 'waiting on you' ? 'waiting for an answer' : w)
  const lanes = (facts.lanes ?? [])
    .filter((l) => !l.dead)
    .map((l) => ({
      ...l,
      doing: openBy(l)?.sentence ?? '',
      word: shownWord(l.word),
      feature: laneFeature(l.name, features) ?? (l.lane ? laneFeature(l.lane, features) : null)
    }))
  const blockers = facts.blockers ?? []
  const blockerFeatures = (b) =>
    features.filter((f) => (f.blockers ?? []).some((g) => globToRe(g).test(b.id))).map((f) => f.id)

  const needsAll = (facts.needs ?? []).map((n) => ({
    ...n,
    feature:
      n.feature ??
      featureOf({ issues: n.issues, title: n.text, lane: n.lane, scopes: [] }, features)
  }))
  const faultIssues = (facts.issues ?? [])
    .filter((i) => (i.labels ?? []).some((l) => faultLabels.has(String(l).toLowerCase())))
    .map((i) => ({
      ...i,
      feature: featureOf({ issues: [i.number], title: i.title, scopes: [] }, features)
    }))
  const mainFailed = (facts.main?.failed ?? []).filter((n) => requiredChecks.has(n))

  // --- per feature ---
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
  const prevF = prev?.features ?? {}
  const out = rows.map((f) => {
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
    const myBlockers = blockers.filter((b) => blockerFeatures(b).includes(f.id))
    const needs = needsAll.filter((n) => (n.feature ?? 'unsorted') === f.id)

    // candidate reasons, each { colour, key, reason }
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
        reason: `Live fault: ${asLines(mdSafe(cleanTitle(i.title)), 80)}`,
        since: i.createdAt
      })
    }
    for (const l of activeLanes) {
      const quiet = l.lastAt ? minutes(ms(l.lastAt), nowMs) : Infinity
      const hasWork = l.working || (l.pr && openPrs.some((p) => p.number === Number(l.pr)))
      if (hasWork && ['stopped', 'stuck'].includes(l.word) && quiet > 2 * interval) {
        cand.push({
          colour: 'red',
          key: `silent:${l.name}`,
          reason: `${l.name} has work and shows no sign of life`,
          since: l.lastAt
        })
      }
    }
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
    const running = activeLanes.filter((l) => l.word === 'running' || l.working).length
    if (open.length || running || waiting.length || openIssues.length) {
      const parts = []
      if (open.length) {
        parts.push(`${open.length} in review or in work`)
      }
      if (running) {
        parts.push(`${running} ${running === 1 ? 'agent' : 'agents'} working`)
      }
      if (waiting.length) {
        parts.push(`${waiting.length} merged, not published yet`)
      }
      if (!parts.length && openIssues.length) {
        parts.push(`${openIssues.length} open ${openIssues.length === 1 ? 'issue' : 'issues'}`)
      }
      cand.push({ colour: 'blue', key: 'work', reason: parts.join(', ') })
    }
    if (
      shipped.length &&
      !waiting.length &&
      !open.length &&
      !openIssues.length &&
      !running &&
      !myBlockers.length
    ) {
      cand.push({
        colour: 'green',
        key: 'done',
        reason: `All ${shipped.length} changes are in a published version${hasVersions ? '' : ' (merging ships)'}`
      })
    }
    if (!cand.length) {
      cand.push({
        colour: 'grey',
        key: 'asleep',
        reason:
          activeLanes.length === 0 && mine.length === 0
            ? 'Asleep, nothing assigned'
            : 'Nothing open'
      })
    }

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
    return {
      id: f.id,
      name: f.name,
      sentence: f.sentence,
      colour: top.colour,
      key: top.key,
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
  })

  const byId = Object.fromEntries(out.map((f) => [f.id, f]))
  const unsorted = byId.unsorted
  const featureRows = out.filter((f) => f.id !== 'unsorted' || f.colour !== 'grey')

  // --- needs you ---
  const needs = needsAll
    .map((n) => ({ ...n, waitingMinutes: n.since ? minutes(ms(n.since), nowMs) : null }))
    .sort((a, b) => (ms(a.since) || Infinity) - (ms(b.since) || Infinity))

  // --- finished work by version ---
  // A change is listed once, under the first track that published it (the first track in the config); the other
  // tracks' versions are named on its line. A change only a later track has is listed under that track.
  const finishedVersions = []
  const trackName = (id) => tracks.find((t) => t.id === id)?.name ?? id
  const groups = new Map()
  for (const c of changes) {
    const order = tracks.map((t) => t.id).filter((id) => c.versions[id])
    if (!order.length) {
      continue
    }
    c.primary = { track: order[0], version: c.versions[order[0]] }
    c.alsoIn = order.slice(1).map((id) => `${trackName(id)} ${c.versions[id]}`)
    const key = `${c.primary.track}:${c.primary.version}`
    if (!groups.has(key)) {
      groups.set(key, [])
    }
    groups.get(key).push(c)
  }
  for (const [key, mine] of groups) {
    const [track, version] = [key.slice(0, key.indexOf(':')), key.slice(key.indexOf(':') + 1)]
    const pub = allVersions.find((v) => v.track === track && v.version === version)
    finishedVersions.push({
      track,
      tracks: [track],
      trackName: trackName(track),
      label: `${trackName(track)} ${version}`,
      version,
      publishedAt: pub?.publishedAt ?? null,
      url: pub?.url ?? null,
      changes: mine.filter((c) => !c.technical),
      technicalCount: mine.filter((c) => c.technical).length,
      note: (facts.notes ?? []).find((n) => n.version === version) ?? null
    })
  }
  finishedVersions.sort((x, y) => ms(y.publishedAt) - ms(x.publishedAt))
  const unreleased = changes.filter((c) => !c.inVersion && !c.uncertain)
  const uncertain = changes.filter((c) => c.uncertain && !c.technical)
  const stoppedBy = new Map(
    (config.versions?.stopped ?? []).map((x) => [String(x.version), x.reason ?? 'stopped'])
  )
  const cuts = factCuts
    .map((k) => ({
      ...k,
      stopped: stoppedBy.get(String(k.version)) ?? null,
      changes: unreleased.filter((c) => c.cut === k.version && !c.technical),
      technicalCount: unreleased.filter((c) => c.cut === k.version && c.technical).length
    }))
    .filter((k) => k.changes.length || k.technicalCount)
    .sort((a, b) => cmpVersion(a.version, b.version))
  const nextNote =
    (facts.notes ?? []).find((n) => !allVersions.some((v) => v.version === n.version)) ?? null

  // --- where it runs ---
  const runs = (facts.hosts ?? []).map((h) => ({
    ...h,
    ageMinutes: h.at ? minutes(ms(h.at), nowMs) : null
  }))
  const latest = {}
  for (const t of tracks) {
    const list = allVersions
      .filter((v) => v.track === t.id)
      .sort((a, b) => ms(b.publishedAt) - ms(a.publishedAt))
    latest[t.id] = list[0] ?? null
  }
  const desktopLatest = latest[tracks[0]?.id]?.version ?? null

  // --- what holds up what: a blocker that holds at least two features ---
  const holdups = blockers
    .map((b) => ({ blocker: b, features: blockerFeatures(b) }))
    .filter((h) => h.features.length >= 2)

  // --- new since the last snapshot ---
  // no earlier page: compare with the last 24 hours
  const cutoff = nowMs - 86400000
  const prevMerged = cmp
    ? new Set(cmp.mergedNumbers ?? [])
    : new Set(changes.filter((c) => ms(c.mergedAt) < cutoff).map((c) => c.number))
  const prevVersions = cmp
    ? new Set(cmp.versions ?? [])
    : new Set(
        allVersions.filter((v) => ms(v.publishedAt) < cutoff).map((v) => `${v.track}:${v.version}`)
      )
  const prevNeeds = cmp
    ? new Set(cmp.needIds ?? [])
    : new Set(needs.filter((n) => ms(n.since) < cutoff).map((n) => n.id))
  const news = []
  const fresh = changes.filter((c) => !prevMerged.has(c.number))
  if (fresh.length) {
    news.push({
      kind: 'merged',
      text: `${fresh.length} new ${fresh.length === 1 ? 'change' : 'changes'} merged`,
      items: fresh
        .filter((c) => !c.technical)
        .slice(0, 5)
        .map((c) => `${c.sentence} (#${c.number})`)
    })
  }
  for (const v of allVersions.filter((x) => !prevVersions.has(`${x.track}:${x.version}`))) {
    news.push({
      kind: 'version',
      text: `${tracks.find((t) => t.id === v.track)?.name ?? v.track} ${v.version} is published`
    })
  }
  const newNeeds = needs.filter((x) => !prevNeeds.has(x.id))
  if (newNeeds.length > 3) {
    news.push({ kind: 'need', text: `${newNeeds.length} new questions for you, see Needs you` })
  } else {
    for (const n of newNeeds) {
      news.push({ kind: 'need', text: `New question for you: ${asLines(n.text, 120)}` })
    }
  }
  if (cmp) {
    for (const f of out) {
      const was = (cmp.features ?? {})[f.id]
      if (was && was.colour !== f.colour && (f.colour === 'red' || f.colour === 'green')) {
        news.push({ kind: 'colour', text: `${f.name} is now ${f.colour}: ${f.reason}` })
      }
    }
  }
  if (!news.length) {
    news.push({
      kind: 'quiet',
      text: cmp ? 'Nothing new since the last page.' : 'Nothing new in the last 24 hours.'
    })
  }

  const snapshot = {
    at: now,
    mergedNumbers: changes.map((c) => c.number),
    versions: allVersions.map((v) => `${v.track}:${v.version}`),
    needIds: needs.map((n) => n.id),
    features: Object.fromEntries(
      out.map((f) => [f.id, { colour: f.colour, key: f.key, since: f.since ?? now }])
    )
  }

  return {
    at: now,
    project: config.project?.name ?? '',
    hasVersions,
    tracks: tracks.map((t) => ({ id: t.id, name: t.name })),
    features: featureRows,
    byId,
    unsorted,
    needs,
    news,
    firstPage: !cmp,
    sincePrev: cmp?.at ?? null,
    finished: {
      merged: hasVersions ? [] : changes.filter((c) => !c.technical),
      unreleased,
      uncertain,
      cuts,
      noCut: unreleased.filter((c) => !c.cut),
      versions: finishedVersions,
      nextNote
    },
    unsortedAll: changes.filter((c) => !c.feature && !c.technical),
    runs,
    latest,
    desktopLatest,
    holdups,
    dead: (facts.lanes ?? []).filter((l) => l.dead).map((l) => l.name),
    stale,
    // what waits for the owner is unknown, not empty, while the ledger or the items could not be read
    needsUnknown: stale
      .filter((s) => ['ledger', 'items'].includes(s.name) && s.why === 'could not be read')
      .map((s) => s.name),
    snapshot,
    counts: {
      colours: Object.fromEntries(
        COLOURS.map((c) => [c, featureRows.filter((f) => f.colour === c).length])
      ),
      unreleased: unreleased.length,
      openPrs: openPrs.length,
      lanes: lanes.length
    }
  }
}

export const cmpVersion = (a, b) => String(a).localeCompare(String(b), 'en', { numeric: true })

export const ageWords = (mins) => {
  if (mins == null || !Number.isFinite(mins)) {
    return 'unknown'
  }
  if (mins < 60) {
    return `${Math.max(mins, 1)} min`
  }
  if (mins < 2880) {
    return `${Math.round(mins / 60)} h`
  }
  return `${Math.round(mins / 1440)} days`
}
