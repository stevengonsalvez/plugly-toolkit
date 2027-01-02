// model.mjs: the pure step of /cm-status. Facts in, colours out. No network, no clock (the caller passes `now`), no
// project names: everything about a project comes in through `config` (features.yaml as JSON).
//
//   buildModel({ facts, config, words, prev, now }) -> model
//
// `facts` is what collect.mjs wrote (see its header). `words` maps a change number to { sentence, try }. `prev` is the
// last snapshot (or null). The model is plain data; page.mjs turns it into a page, a chat text or an explainer.

import { keyOf, mainRepo, refOf, requiredOf, sharedNames, sourceName, storedKey, trackRepo } from './keys.mjs'
import { asLines, blockerFeatures, featureRows, minutes } from './model-features.mjs'
import { mdSafe, redact } from './redact.mjs'
import { cleanTitle, featureOf, laneFeature, ms, parseTitle, versionOf } from './titles.mjs'

export { globToRe, parseTitle, cleanTitle, featureOf, laneFeature, versionOf } from './titles.mjs'

export const COLOURS = ['red', 'amber', 'blue', 'green', 'grey']
function staleSources({ facts, conflicts, interval, nowMs }) {
  // --- sources: missing or out of date ---
  const stale = []
  for (const [name, s] of Object.entries(facts.sources ?? {})) {
    const age = s.at ? minutes(ms(s.at), nowMs) : Infinity
    if (s.ok === false || age > 2 * interval) {
      stale.push({
        name,
        why:
          s.ok === false
            ? 'could not be read'
            : s.at
              ? `is ${age} minutes old`
              : 'has no time of its last check',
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
  return stale
}

/** `fullName` for an item of a repository whose short name another entry has too. */
const named = (config, item) =>
  item.repo && sharedNames(config).has(item.repo.split('/')[1]) ? { fullName: true } : {}

/**
 * `versions.skipped` and `versions.stopped` name a version, or `track:version`. A bare one is of the first repository,
 * whose releases and cuts carry no `repo`.
 */
const versionEntry = (tracks, value) => {
  const text = String(value)
  const at = text.indexOf(':')
  const track = at > 0 ? tracks.find((t) => t.id === text.slice(0, at)) : null
  return track ? { track: track.id, version: text.slice(at + 1) } : { version: text }
}
const isEntry = (entry, v) =>
  String(v.version) === entry.version && (entry.track ? v.track === entry.track : !v.repo)

function sortChanges({ facts, config, words, features, allVersions, factCuts, hasVersions }) {
  const techTypes = new Set((config.technical?.types ?? []).map((s) => s.toLowerCase()))
  const techScopes = new Set((config.technical?.scopes ?? []).map((s) => s.toLowerCase()))
  const main = mainRepo(config)
  const tracked = new Set((config.versions?.tracks ?? []).map((t) => trackRepo(config, t)))
  // A release of unknown content can only hold what was merged before it was published: only that is unknowable, and
  // only for a change found in no other. When the list of releases itself could not be read, nothing is known.
  const releaseUnknown = (c) =>
    allVersions.some(
      (v) => v.repo === c.repo && v.unknown && !(ms(c.mergedAt) > ms(v.publishedAt))
    ) || facts.sources?.[sourceName('versions', c.repo)]?.ok === false
  return (facts.merged ?? []).map((c) => {
    // a repository with no version track follows merge_ships on its own
    const versioned = hasVersions && tracked.has(c.repo)
    const stored = words[keyOf(c, main)] ?? (c.repo ? undefined : words[c.number])
    const pt = parseTitle(c.title)
    let feature = featureOf({ ...c, scopes: pt.scopes }, features, main)
    const guess = stored?.feature
    const guessed = !feature && Boolean(guess) && features.some((f) => f.id === guess)
    if (guessed) {
      feature = guess
    }
    const technical =
      (pt.type && techTypes.has(pt.type)) || pt.scopes.some((s) => techScopes.has(s))
    const versions = versioned
      ? versionOf(c.number, allVersions.filter((v) => v.repo === c.repo))
      : {}
    const inVersion = versioned
      ? Object.values(versions).some(Boolean)
      : Boolean(config.project?.merge_ships)
    const cut = !inVersion
      ? (factCuts
          .filter((k) => k.repo === c.repo && (k.prs ?? []).includes(c.number))
          .map((k) => k.version)
          .sort(cmpVersion)[0] ?? null)
      : null
    const w = stored ?? null
    return {
      ...(c.repo && { repo: c.repo }),
      ...named(config, c),
      ...(!versioned && inVersion && { byMerge: true }),
      number: c.number,
      title: c.title,
      mergedAt: c.mergedAt,
      feature,
      guessed,
      technical,
      versions,
      inVersion,
      uncertain: versioned && releaseUnknown(c) && !inVersion,
      cut,
      sentence: mdSafe(w?.sentence ?? cleanTitle(redact(c.title))),
      hasWords: Boolean(w?.sentence),
      try: w?.try == null ? null : mdSafe(w.try)
    }
  })
}

function openChanges({ facts, config, features }) {
  return (facts.open ?? []).map((p) => {
    const pt = parseTitle(p.title)
    const required = new Set(requiredOf(config, p.repo))
    const failed = (p.failed ?? []).filter((n) => required.has(n))
    return {
      ...p,
      ...named(config, p),
      feature: featureOf({ ...p, scopes: pt.scopes }, features, mainRepo(config)),
      sentence: mdSafe(cleanTitle(redact(p.title))),
      failed
    }
  })
}

function liveLanes({ facts, openPrs, features, many }) {
  const openBy = (l) => {
    // only a pull request of the lane's own repository; with several, the one with its number before one with its name
    const mine = openPrs.filter((p) => p.repo === l.repo)
    const exact = (p) => l.pr != null && p.number === Number(l.pr)
    const byName = (p) =>
      (p.lanes ?? []).includes(l.name) || (l.lane && (p.lanes ?? []).includes(l.lane))
    return many
      ? (mine.find(exact) ?? mine.find(byName))
      : mine.find((p) => exact(p) || byName(p))
  }
  const shownWord = (w) => (w === 'waiting on you' ? 'waiting for an answer' : w)
  return (facts.lanes ?? [])
    .filter((l) => !l.dead)
    .map((l) => ({
      ...l,
      doing: openBy(l)?.sentence ?? '',
      word: shownWord(l.word),
      feature: laneFeature(l.name, features) ?? (l.lane ? laneFeature(l.lane, features) : null)
    }))
}

/** A ledger question that names an item is that item: shown once, with the ledger's words, feature and time. */
function oncePerItem(needs) {
  const listed = needs.filter((n) => n.kind === 'item')
  const asked = new Set()
  // the ledger may name an item by the first characters of its id, as the chat form shows it: only an id that fits
  // one item names it, else both are shown
  const itemOf = (id) => {
    const exact = listed.find((i) => i.ref === id)
    const starting = id.length >= 8 ? listed.filter((i) => String(i.ref).startsWith(id)) : []
    return exact ?? (starting.length === 1 ? starting[0] : null)
  }
  const rest = needs
    .filter((n) => n.kind !== 'item')
    .map((n) => {
      const item = itemOf(String(n.item ?? ''))
      if (!item) {
        return n
      }
      asked.add(item.ref)
      // the item's own id is kept too: when the ledger entry goes, the item that still waits is not new
      return { ...n, item: item.ref, also: item.id, since: n.since ?? item.since }
    })
  return [...rest, ...listed.filter((i) => !asked.has(i.ref))]
}

function placedNeeds({ facts, config, features }) {
  return oncePerItem(facts.needs ?? []).map((n) => ({
    ...n,
    feature:
      n.feature ??
      featureOf(
        { question: true, issues: n.issues, title: n.text, lane: n.lane, scopes: [] },
        features,
        mainRepo(config)
      )
  }))
}

function placedFaults({ facts, config, features }) {
  const faultLabels = new Set((config.faults?.labels ?? []).map((s) => s.toLowerCase()))
  return (facts.issues ?? [])
    .filter((i) => (i.labels ?? []).some((l) => faultLabels.has(String(l).toLowerCase())))
    .map((i) => ({
      ...i,
      feature: featureOf(
        { repo: i.repo, issues: [i.number], title: i.title, scopes: [] },
        features,
        mainRepo(config)
      )
    }))
}

function needsByAge(needsAll, nowMs) {
  return needsAll
    .map((n) => ({ ...n, waitingMinutes: n.since ? minutes(ms(n.since), nowMs) : null }))
    .sort((a, b) => (ms(a.since) || Infinity) - (ms(b.since) || Infinity))
}

// groups the changes by the first track that published them; marks each with it
function publishedVersions({ facts, config, changes, tracks, allVersions }) {
  // a release note is of the repository that holds the notes issue
  const noteRepo = trackRepo(config, config.versions?.notes_issue ?? {})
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
      note:
        trackRepo(config, tracks.find((t) => t.id === track) ?? {}) === noteRepo
          ? ((facts.notes ?? []).filter((n) => n.version === version).map(noteRef(config))[0] ??
            null)
          : null
    })
  }
  finishedVersions.sort((x, y) => ms(y.publishedAt) - ms(x.publishedAt))
  return finishedVersions
}

/** A release note with the repository that holds the notes issue, so that it is written with it. */
const noteRef = (config) => {
  const repo = trackRepo(config, config.versions?.notes_issue ?? {})
  return (note) => (repo ? { ...note, repo, ...named(config, { repo }) } : note)
}

/** What the owner is told about release notes the page did not take as they came. */
function noteProblems(facts, config) {
  // an issue of the notes repository is written like a change of it
  const of = noteRef(config)
  const byVersion = new Map()
  for (const n of facts.notes ?? []) {
    byVersion.set(n.version, [...(byVersion.get(n.version) ?? []), refOf(of(n))])
  }
  const problems = [...byVersion]
    .filter(([, issues]) => issues.length > 1)
    .map(
      ([version, issues]) =>
        `Several issues match version ${mdSafe(version)}: ${issues.slice(0, 10).join(', ')}. The page uses ${issues[0]}.`
    )
  const leftOut = facts.notesLeftOut ?? []
  if (leftOut.length) {
    problems.push(
      `Left out of the release notes, because the author is not the owner, a member or a collaborator: ${leftOut
        .slice(0, 10)
        .map((number) => refOf(of({ number })))
        .join(', ')}${leftOut.length > 10 ? ` and ${leftOut.length - 10} more` : ''}.`
    )
  }
  return problems
}

function finishedWork({ facts, config, changes, tracks, allVersions, factCuts, hasVersions }) {
  const finishedVersions = publishedVersions({ facts, config, changes, tracks, allVersions })
  const unreleased = changes.filter((c) => !c.inVersion && !c.uncertain)
  const uncertain = changes.filter((c) => c.uncertain && !c.technical)
  const stopped = (config.versions?.stopped ?? []).map((x) => ({
    ...versionEntry(tracks, x.version),
    reason: x.reason ?? 'stopped'
  }))
  const cuts = factCuts
    .map((k) => ({
      ...k,
      stopped: stopped.find((e) => isEntry(e, k))?.reason ?? null,
      changes: unreleased.filter((c) => c.cut === k.version && !c.technical),
      technicalCount: unreleased.filter((c) => c.cut === k.version && c.technical).length
    }))
    .filter((k) => k.changes.length || k.technicalCount)
    .sort((a, b) => cmpVersion(a.version, b.version))
  const noteRepo = trackRepo(config, config.versions?.notes_issue ?? {})
  const nextNote =
    (facts.notes ?? []).find(
      (n) => !allVersions.some((v) => v.version === n.version && v.repo === noteRepo)
    ) ?? null
  const byMerge = hasVersions ? changes.filter((c) => c.byMerge) : []
  return {
    merged: hasVersions ? [] : changes.filter((c) => !c.technical),
    mergedTechnical: hasVersions ? 0 : changes.filter((c) => c.technical).length,
    byMerge: byMerge.filter((c) => !c.technical),
    byMergeTechnical: byMerge.filter((c) => c.technical).length,
    unreleased,
    uncertain,
    cuts,
    noCut: unreleased.filter((c) => !c.cut),
    versions: finishedVersions,
    nextNote,
    noteProblems: noteProblems(facts, config),
    gaps: gaps({ facts, tracks, allVersions }),
    // while some change cannot be placed, or the merged ones were not read, a count of what is unpublished may be short
    partial: changes.some((c) => c.uncertain) || sourceFailed(facts, 'github')
  }
}

const sourceFailed = (facts, kind) =>
  Object.entries(facts.sources ?? {}).some(
    ([name, s]) => (name === kind || name.startsWith(`${kind} `)) && s.ok === false
  )

/** What of the releases and release branches is unknown, each named on its own. */
function gaps({ facts, tracks, allVersions }) {
  const branches = (facts.unreadBranches ?? []).map(
    (b) =>
      `The release branch ${mdSafe(b)} could not be read, so what it holds is unknown. A change shown as in no version may be on it.`
  )
  if (sourceFailed(facts, 'branches')) {
    branches.push(
      'The release branches were not read, so a change shown as in no version may be on one of them.'
    )
  }
  const releases = allVersions
    .filter((v) => v.unknown)
    .slice(0, 10)
    .map(
      (v) =>
        `What ${tracks.find((t) => t.id === v.track)?.name ?? v.track} ${mdSafe(v.version)} holds is unknown: its text names no commit whose history could be read.`
    )
  return [...branches, ...releases]
}

function whereItRuns({ facts, tracks, allVersions, nowMs }) {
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
  return { runs, latest, desktopLatest }
}

/**
 * With several repositories, which of them this page could not read (their merged changes, or their versions). With one,
 * nothing is recorded and the news stay as they were.
 */
function readOf({ config, facts, main }) {
  const slugs = (config.repos ?? []).map((r) => String(r.slug).toLowerCase())
  if (slugs.length < 2) {
    return null
  }
  const failed = (kind) =>
    slugs.filter((s) => facts.sources?.[sourceName(kind, s === main ? undefined : s)]?.ok === false)
  const unread = failed('github')
  const unversioned = failed('versions')
  // a repository with no version track had no versions to read
  const tracked = new Set((config.versions?.tracks ?? []).map((t) => trackRepo(config, t) ?? main))
  return {
    read: slugs.filter((s) => !unread.includes(s)),
    unread,
    unversioned,
    versionsRead: slugs.filter((s) => tracked.has(s) && !unversioned.includes(s))
  }
}

/** The repositories an earlier page read. One that does not say (a page of one repository): those its keys name. */
const readIn = (snap, main) =>
  new Set(snap.read ?? (snap.mergedNumbers ?? []).map((k) => storedKey(k, main).split('#')[0]))
const versionsReadIn = (snap, config, main) =>
  new Set(
    snap.versionsRead ??
      (snap.versions ?? []).flatMap((k) => {
        const track = config.versions?.tracks?.find((t) => t.id === String(k).split(':')[0])
        return track ? [trackRepo(config, track) ?? main] : []
      })
  )

function newSince({ cmp, nowMs, changes, allVersions, tracks, needs, rows, main, seen, config }) {
  // no earlier page: compare with the last 24 hours
  const cutoff = nowMs - 86400000
  const prevMerged = cmp
    ? new Set((cmp.mergedNumbers ?? []).map((k) => storedKey(k, main)))
    : new Set(changes.filter((c) => ms(c.mergedAt) < cutoff).map((c) => keyOf(c, main)))
  const prevVersions = cmp
    ? new Set(cmp.versions ?? [])
    : new Set(
        allVersions.filter((v) => ms(v.publishedAt) < cutoff).map((v) => `${v.track}:${v.version}`)
      )
  const prevNeeds = cmp
    ? new Set(cmp.needIds ?? [])
    : new Set(needs.filter((n) => ms(n.since) < cutoff).map((n) => n.id))
  const news = []
  // a repository the earlier page never read is compared with the last 24 hours, not with an empty list
  const had = seen && cmp ? readIn(cmp, main) : null
  const before = (item) => !had || had.has(item.repo ?? main)
  const hadVersions = seen && cmp ? versionsReadIn(cmp, config, main) : null
  const fresh = changes.filter((c) =>
    before(c) ? !prevMerged.has(keyOf(c, main)) : ms(c.mergedAt) >= cutoff
  )
  if (fresh.length) {
    news.push({
      kind: 'merged',
      text: `${fresh.length} new ${fresh.length === 1 ? 'change' : 'changes'} merged`,
      items: fresh
        .filter((c) => !c.technical)
        .slice(0, 5)
        .map((c) => `${c.sentence} (${refOf(c)})`)
    })
  }
  for (const slug of seen?.unread ?? []) {
    news.push({ kind: 'unknown', text: `What is new is unknown for ${slug}: it could not be read` })
  }
  const newVersions = allVersions.filter(
    (x) =>
      !prevVersions.has(`${x.track}:${x.version}`) &&
      (!hadVersions || hadVersions.has(x.repo ?? main) || ms(x.publishedAt) >= cutoff)
  )
  for (const v of newVersions) {
    news.push({
      kind: 'version',
      text: `${tracks.find((t) => t.id === v.track)?.name ?? v.track} ${v.version} is published`
    })
  }
  const newNeeds = needs.filter((x) => !prevNeeds.has(x.id) && !prevNeeds.has(x.also))
  if (newNeeds.length > 3) {
    news.push({ kind: 'need', text: `${newNeeds.length} new questions for you, see Needs you` })
  } else {
    for (const n of newNeeds) {
      news.push({ kind: 'need', text: `New question for you: ${asLines(n.text, 120)}` })
    }
  }
  if (cmp) {
    for (const f of rows) {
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
  return news
}

/** What the next page compares with: what this one saw, and what was seen before of a repository it could not read. */
function snapshotOf({ now, changes, allVersions, needs, rows, main, seen, earlier, tracks, config }) {
  const kept = (list) => earlier.flatMap((s) => s?.[list] ?? []).map(String)
  const ofUnread = (k) => seen.unread.some((slug) => storedKey(k, main).startsWith(`${slug}#`))
  const ofUnversioned = (k) => {
    const track = tracks.find((t) => t.id === k.slice(0, k.indexOf(':')))
    return Boolean(track) && seen.unversioned.includes(trackRepo(config, track) ?? main)
  }
  const merged = changes.map((c) => keyOf(c, main))
  const versions = allVersions.map((v) => `${v.track}:${v.version}`)
  const pages = earlier.filter(Boolean)
  const readBefore = new Set(pages.flatMap((s) => [...readIn(s, main)]))
  const versionsBefore = new Set(pages.flatMap((s) => [...versionsReadIn(s, config, main)]))
  return {
    at: now,
    ...(seen && {
      read: [...seen.read, ...seen.unread.filter((slug) => readBefore.has(slug))],
      versionsRead: [
        ...seen.versionsRead,
        ...seen.unversioned.filter((slug) => versionsBefore.has(slug))
      ]
    }),
    mergedNumbers: seen
      ? [...new Set([...merged, ...kept('mergedNumbers').filter(ofUnread).map((k) => storedKey(k, main))])]
      : merged,
    versions: seen
      ? [...new Set([...versions, ...kept('versions').filter(ofUnversioned)])]
      : versions,
    needIds: needs.flatMap((n) => (n.also ? [n.id, n.also] : [n.id])),
    features: Object.fromEntries(
      rows.map((f) => [f.id, { colour: f.colour, key: f.key, since: f.since ?? now }])
    )
  }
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
  const main = mainRepo(config)
  const requiredChecks = new Set(requiredOf(config))
  const nowMs = ms(now)
  const skipped = (config.versions?.skipped ?? []).map((x) => versionEntry(tracks, x))
  const isSkipped = (v) => skipped.some((e) => isEntry(e, v))
  const allVersions = (facts.versions ?? []).filter((v) => !isSkipped(v))
  const conflicts = (facts.versions ?? []).filter(isSkipped)
  const factCuts = (facts.cuts ?? []).filter((k) => !isSkipped(k))
  const stale = staleSources({ facts, conflicts, interval, nowMs })
  const changes = sortChanges({
    facts,
    config,
    words,
    features,
    allVersions,
    factCuts,
    hasVersions
  })
  const openPrs = openChanges({ facts, config, features })
  const lanes = liveLanes({ facts, openPrs, features, many: (config.repos?.length ?? 0) > 1 })
  const blockers = facts.blockers ?? []
  const needsAll = placedNeeds({ facts, config, features })
  const faultIssues = placedFaults({ facts, config, features })
  const mainFailed = (facts.main?.failed ?? []).filter((n) => requiredChecks.has(n))
  const repoFailed = (facts.repoMain ?? []).map((r) => ({
    repo: r.repo,
    failed: r.failed.filter((n) => requiredOf(config, r.repo).includes(n))
  }))

  const out = featureRows({
    facts,
    config,
    features,
    changes,
    openPrs,
    lanes,
    blockers,
    needsAll,
    faultIssues,
    mainFailed,
    repoFailed,
    stale,
    requiredChecks,
    hasVersions,
    interval,
    prev,
    now,
    nowMs
  })
  const byId = Object.fromEntries(out.map((f) => [f.id, f]))
  const unsorted = byId.unsorted
  const shownRows = out.filter((f) => f.id !== 'unsorted' || f.colour !== 'grey')
  const needs = needsByAge(needsAll, nowMs)
  const finished = finishedWork({
    facts,
    config,
    changes,
    tracks,
    allVersions,
    factCuts,
    hasVersions
  })
  const { unreleased } = finished
  const { runs, latest, desktopLatest } = whereItRuns({ facts, tracks, allVersions, nowMs })
  // --- what holds up what: a blocker that holds at least two features ---
  const holdups = blockers
    .map((b) => ({ blocker: b, features: blockerFeatures(b, features) }))
    .filter((h) => h.features.length >= 2)

  const seen = readOf({ config, facts, main })
  const news = newSince({
    cmp,
    nowMs,
    changes,
    allVersions,
    tracks,
    needs,
    rows: out,
    main,
    seen,
    config
  })
  const snapshot = snapshotOf({
    now,
    changes,
    allVersions,
    needs,
    rows: out,
    main,
    seen,
    earlier: [prev, cmp],
    tracks,
    config
  })

  return {
    at: now,
    project: config.project?.name ?? '',
    timezone: config.project?.timezone,
    hasVersions,
    tracks: tracks.map((t) => ({ id: t.id, name: t.name })),
    features: shownRows,
    byId,
    unsorted,
    needs,
    news,
    firstPage: !cmp,
    sincePrev: cmp?.at ?? null,
    finished,
    unsortedAll: changes.filter((c) => !c.feature && !c.technical),
    runs,
    latest,
    desktopLatest,
    holdups,
    dead: (facts.lanes ?? []).filter((l) => l.dead).map((l) => l.name),
    stale,
    // what waits for the owner is unknown, not empty, while the ledger or the items could not be read
    needsUnknown: stale.filter((s) => ['ledger', 'items'].includes(s.name)).map((s) => s.name),
    snapshot,
    counts: {
      colours: Object.fromEntries(
        COLOURS.map((c) => [c, shownRows.filter((f) => f.colour === c).length])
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
