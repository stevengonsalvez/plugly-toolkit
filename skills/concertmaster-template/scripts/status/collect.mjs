#!/usr/bin/env node
// collect.mjs: the collector of /cm-status. It reads facts and writes them to ONE json file. It decides nothing:
// no colour, no feature, no wording (model.mjs and page.mjs do that). Every source is asked once, in parallel, each
// with its own time limit, and a source that fails is recorded as failed, never skipped silently.
//
//   node collect.mjs --config <features.json> --home <state dir> --out <facts.json> [--checkout <git dir>] [--no-fetch]
//
// Reads: the ledger ($home/ledger.json), GitHub through `gh`, git history of a local clone, the Plugly CLI (paired
// computers and the awaiting rich items). Nothing here knows a project: repositories, tags, labels and hosts come
// from the config file. Facts file shape (all lists may be empty):
//   { schema, at, sources: {name: {ok, at, error?}}, merged[], open[], issues[], versions[], notes[], lanes[],
//     blockers[], needs[], hosts[], main, unreadBranches[], repoMain[] }
// Every entry of `repos` is read. What is not of the first one carries `repo: owner/name` (see keys.mjs).
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { ledgerBlockers, ledgerLanes, ledgerNeeds, readLedger } from './collect-ledger.mjs'
import { requiredOf, sourceName, tagOf, trackRepo } from './keys.mjs'
import { redact, safeText } from './redact.mjs'

const sh = promisify(execFile)
const arg = (n, d = null) => {
  const i = process.argv.indexOf(`--${n}`)
  return i > 0 ? process.argv[i + 1] : d
}
const flag = (n) => process.argv.includes(`--${n}`)

export { plain, ownerWords } from './collect-ledger.mjs'

export const run = async (cmd, args, { cwd, timeout = 60000 } = {}) => {
  const { stdout } = await sh(cmd, args, {
    cwd,
    timeout,
    maxBuffer: 64 * 1024 * 1024,
    env: process.env
  })
  return stdout
}
const json = async (cmd, args, o) => JSON.parse(await run(cmd, args, o))
const iso = (d = new Date()) => d.toISOString().replace(/\.\d+Z$/, 'Z')

/** The change a commit carries: the `(#123)` that ends its subject, or "Merge pull request #123". A mention in the middle of a subject is not a carry. */
export const numbersIn = (subject) => {
  const out = []
  const end = /\(#(\d+)\)\s*$/.exec(String(subject))
  if (end) {
    out.push(Number(end[1]))
  }
  const mg = /^Merge pull request #(\d+)/.exec(subject)
  if (mg) {
    out.push(Number(mg[1]))
  }
  return out
}
/** A title without its number and case: a clue to find the same change copied onto a release branch without a number. */
export const titleKey = (t) =>
  String(t)
    .replace(/\s*\(#\d+\)\s*$/, '')
    .replace(/\s+/g, ' ')
    .trim()
    .toLowerCase()

/**
 * The changes a build commit contains. Proof, in order: the number that ends a commit subject; the merge commit itself;
 * the original commit named by `git cherry-pick -x`. The same title is only a clue and only counts for a commit that
 * carries no number of its own (two changes with one title are told apart by their numbers).
 * `log` is `git log --format=%H%x1f%s%x1f%b%x1e`.
 */
export function changesIn(log, merged) {
  const hashes = new Set()
  const nums = new Set()
  const keys = new Set()
  for (const rec of String(log).split('\x1e')) {
    const [h, subject = '', body = ''] = rec.replace(/^\n/, '').split('\x1f')
    if (!h) {
      continue
    }
    hashes.add(h.trim())
    for (const m of body.matchAll(/cherry picked from commit ([0-9a-f]{7,40})/g)) {
      hashes.add(m[1])
    }
    const carried = numbersIn(subject)
    for (const n of carried) {
      nums.add(n)
    }
    if (!carried.length) {
      keys.add(titleKey(subject))
    }
  }
  const has = (oid) =>
    oid && [...hashes].some((x) => x === oid || (x.length < 40 && oid.startsWith(x)))
  // the same title is a clue, and only when no other change has that title
  const titleCount = new Map()
  for (const c of merged) {
    titleCount.set(titleKey(c.title), (titleCount.get(titleKey(c.title)) ?? 0) + 1)
  }
  for (const c of merged) {
    if (nums.has(c.number)) {
      continue
    }
    if (has(c.oid)) {
      nums.add(c.number)
    } else if (keys.has(titleKey(c.title)) && titleCount.get(titleKey(c.title)) === 1) {
      nums.add(c.number)
    }
  }
  return [...nums]
}

export { safeText }

/**
 * Which computers are asked for their version: the paired ones not skipped, and the local one unless skipped (by its name,
 * its machine name or `local`). The local computer is named only when the config aliases it.
 */
export function hostsToAsk(list, config) {
  const skip = new Set(config.hosts?.skip ?? [])
  const here0 = list.find((h) => h.kind === 'local')
  const localName = here0?.machineName ?? here0?.name
  return {
    here:
      here0 && ![here0.name, here0.machineName, 'local'].some((n) => n && skip.has(n))
        ? here0
        : null,
    envs: list.filter((h) => h.kind === 'environment' && !skip.has(h.name)),
    localName
  }
}

/** What the owner's items wait for, from the answer of `item list`. An answer that is not a list of items with ids was not read. */
export function needsFromItems(answer) {
  if (!Array.isArray(answer?.result?.items)) {
    throw new Error('the item list came back without a list of items')
  }
  return answer.result.items.map((i) => {
    const id = itemIdOf(i)
    if (!id) {
      throw new Error('the item list holds an item without an id')
    }
    return {
      id: `item:${id}`,
      kind: 'item',
      text: safeText(String(i.title ?? i.summary ?? id)).slice(0, 200),
      since: i.updatedAt ?? i.createdAt ?? null,
      ref: id
    }
  })
}

/**
 * The ledger is as fresh as its last health check. A ledger that says when it was checked has that time; one that does
 * not has none, and a source with no time is unknown, never current.
 */
export function stampLedger(sources) {
  if (sources.ledger?.ok) {
    sources.ledger.at = sources.ledgerAt ?? null
  }
  delete sources.ledgerAt
}

/** The id of a listed item: `plugly item list` answers it as `ref.itemId`. */
export const itemIdOf = (i) => i?.ref?.itemId ?? i?.itemId ?? i?.id ?? null

const source = async (sources, name, fn) => {
  const t0 = Date.now()
  try {
    const v = await fn()
    sources[name] = { ok: true, at: iso(), ms: Date.now() - t0 }
    return v
  } catch (e) {
    sources[name] = {
      ok: false,
      at: iso(),
      ms: Date.now() - t0,
      error: String(e.message ?? e)
        .split('\n')[0]
        .slice(0, 200)
    }
    return null
  }
}

// ---- GitHub ----
const gh = (a, o) => json('gh', a, o)

async function collectGithub({ slug, branch, tag, many, limits, prLane }) {
  const [merged, open, issues] = await Promise.all([
    gh([
      'pr',
      'list',
      '-R',
      slug,
      '--state',
      'merged',
      // a change merged into another branch has not shipped
      '--base',
      branch,
      '--limit',
      String(limits.merged_window ?? 400),
      '--json',
      'number,title,mergedAt,mergeCommit,closingIssuesReferences'
    ]),
    gh([
      'pr',
      'list',
      '-R',
      slug,
      '--state',
      'open',
      '--limit',
      '200',
      '--json',
      'number,title,isDraft,createdAt,updatedAt,closingIssuesReferences,statusCheckRollup'
    ]),
    gh([
      'issue',
      'list',
      '-R',
      slug,
      '--state',
      'open',
      '--limit',
      '500',
      '--json',
      'number,title,labels,createdAt'
    ])
  ])
  // issue numbers count per repository: an issue of another one that a change closes is not one of these
  const closed = (p) =>
    (p.closingIssuesReferences ?? [])
      .filter((i) => !many || !i.url || i.url.toLowerCase().includes(`/${slug.toLowerCase()}/issues/`))
      .map((i) => i.number)
  const laneNames = (n) => prLane.get(tag ? `${tag}#${n}` : n)?.names ?? []
  const of = tag ? { repo: tag } : {}
  const found = {}
  found.merged = merged.map((p) => ({
    ...of,
    number: p.number,
    title: redact(p.title),
    mergedAt: p.mergedAt,
    oid: p.mergeCommit?.oid ?? null,
    issues: closed(p),
    lane: laneNames(p.number)[0] ?? null,
    lanes: laneNames(p.number)
  }))
  found.open = open.map((p) => ({
    ...of,
    number: p.number,
    title: redact(p.title),
    draft: p.isDraft,
    createdAt: p.createdAt,
    updatedAt: p.updatedAt,
    issues: closed(p),
    lane: laneNames(p.number)[0] ?? null,
    lanes: laneNames(p.number),
    failed: (p.statusCheckRollup ?? [])
      .filter((c) => ['FAILURE', 'TIMED_OUT', 'ERROR'].includes(c.conclusion ?? c.state))
      .map((c) => c.name ?? c.context)
  }))
  found.issues = issues.map((i) => ({
    ...of,
    number: i.number,
    title: redact(i.title),
    labels: (i.labels ?? []).map((l) => l.name),
    createdAt: i.createdAt
  }))
  return found
}

// ---- required checks on the main branch (only when the config names any) ----
async function collectChecks(facts, { slug, branch, tag, required }) {
  if (!required.length) {
    return
  }
  const pages = await run(
    'gh',
    [
      'api',
      '--paginate',
      `repos/${slug}/commits/${branch}/check-runs?per_page=100`,
      '--jq',
      '.check_runs[] | {name, conclusion}'
    ],
    { timeout: 60000 }
  )
  const runs = pages
    .split('\n')
    .filter(Boolean)
    .map((l) => JSON.parse(l))
  // a failure that was read stays, also when another required check has no result
  const failed = runs
    .filter((r) => ['failure', 'timed_out'].includes(r.conclusion))
    .map((r) => r.name)
  if (tag) {
    ;(facts.repoMain ??= []).push({ repo: tag, failed })
  } else {
    facts.main = { failed }
  }
  const missing = required.filter((n) => !runs.some((r) => r.name === n))
  if (missing.length) {
    throw new Error(`no result for the required check ${missing.join(', ')}`)
  }
}

// ---- published versions, and the changes each holds ----
async function commitLog(sha, { hist, checkoutDir, fetchGit }) {
  let log = ''
  try {
    log = await run('git', ['log', '--format=%H%x1f%s%x1f%b%x1e', '-n', hist, sha], {
      cwd: checkoutDir ?? undefined
    })
  } catch {
    if (!fetchGit) {
      return ''
    }
    await run('git', ['fetch', '--quiet', 'origin', sha], {
      cwd: checkoutDir ?? undefined,
      timeout: 60000
    }).catch(() => {})
    log = await run('git', ['log', '--format=%H%x1f%s%x1f%b%x1e', '-n', hist, sha], {
      cwd: checkoutDir ?? undefined
    }).catch(() => '')
  }
  return log
}

/**
 * The commit a release tag points to, as the repository of the releases answers it; null when it cannot say. The local
 * clone is not asked: its tag of that name may be old, or of another repository.
 */
async function taggedCommit(repo, tag) {
  const ref = tag.split('/').map(encodeURIComponent).join('/')
  const sha = (
    await run('gh', ['api', `repos/${repo}/commits/tags/${ref}`, '--jq', '.sha'], {
      timeout: 60000
    }).catch(() => '')
  ).trim()
  return /^[0-9a-f]{40}$/.test(sha) ? sha : null
}

async function releaseOf(r, { t, tagRe, fromRe, hist, checkoutDir, fetchGit, merged }) {
  const rel = await gh(['release', 'view', r.tagName, '-R', t.repo, '--json', 'body,url'])
  // A track that says how the release text names the commit is held to it; one that does not takes the tag's commit.
  const sha = fromRe ? (fromRe.exec(rel.body ?? '')?.[1] ?? null) : await taggedCommit(t.repo, r.tagName)
  let prs = []
  // Release membership is unknown until a commit log was read: an empty one is not "no changes".
  let unknown = true
  if (sha) {
    const log = await commitLog(sha, { hist, checkoutDir, fetchGit })
    unknown = log.trim() === ''
    prs = changesIn(log, merged)
  }
  return {
    track: t.id,
    version: tagRe.exec(r.tagName)?.[1] ?? r.tagName,
    tag: r.tagName,
    publishedAt: r.publishedAt,
    url: rel.url ?? null,
    builtFrom: sha,
    prs,
    unknown
  }
}

async function trackVersions(t, { hist, checkoutDir, fetchGit, merged }) {
  const tagRe = new RegExp(t.tag)
  const fromRe = t.built_from ? new RegExp(t.built_from) : null
  const list = await gh([
    'release',
    'list',
    '-R',
    t.repo,
    '--limit',
    '60',
    '--json',
    'tagName,publishedAt,isPrerelease,isDraft'
  ])
  const mine = list.filter((r) => !r.isDraft && !r.isPrerelease && tagRe.test(r.tagName))
  return Promise.all(mine.map((r) => releaseOf(r, { t, tagRe, fromRe, hist, checkoutDir, fetchGit, merged })))
}

// a version that is cut on a branch but not published yet: its changes are on their way
/** Answers the release branches whose history could not be read: they are left out, never counted as empty. */
async function collectCuts(facts, { config, hist, checkoutDir }) {
  const cuts = config.versions?.cuts
  const unread = []
  if (cuts) {
    const re = new RegExp(cuts.branch)
    const published = new Set(
      facts.versions.filter((v) => v.track === cuts.track).map((v) => v.version)
    )
    const refs = (
      await run('git', ['for-each-ref', '--format=%(refname:short)', 'refs/remotes/origin'], {
        cwd: checkoutDir ?? undefined
      })
    )
      .split('\n')
      .filter(Boolean)
    for (const ref of refs) {
      const m = re.exec(ref.replace(/^origin\//, ''))
      if (!m || published.has(m[1])) {
        continue
      }
      const log = await run('git', ['log', '--format=%H%x1f%s%x1f%b%x1e', '-n', hist, ref], {
        cwd: checkoutDir ?? undefined
      }).catch(() => null)
      if (log === null) {
        unread.push(ref.replace(/^origin\//, ''))
        continue
      }
      facts.cuts.push({
        track: cuts.track,
        version: m[1],
        branch: ref.replace(/^origin\//, ''),
        prs: changesIn(log, facts.merged)
      })
    }
  }
  return unread
}

async function collectVersions(facts, { config, checkoutDir, fetchGit }) {
  const tracks = config.versions?.tracks ?? []
  if (!tracks.length) {
    return
  }
  let fetchError = null
  if (fetchGit) {
    await run(
      'git',
      ['fetch', '--quiet', '--prune', 'origin', '+refs/heads/*:refs/remotes/origin/*'],
      { cwd: checkoutDir ?? undefined, timeout: 90000 }
    ).catch((e) => {
      fetchError = e
    })
  }
  const hist = String(config.versions?.history ?? 3000)
  for (const t of tracks) {
    const opts = { hist, checkoutDir, fetchGit, merged: facts.merged }
    facts.versions.push(...(await trackVersions(t, opts)))
  }
  const unread = await collectCuts(facts, { config, hist, checkoutDir })
  // Release branches are read from the clone: after a failed fetch they may be old, so the source is not current.
  if (fetchError && config.versions?.cuts) {
    throw new Error('git fetch failed, so the release branches may be out of date')
  }
  // an unread branch is named on its own: the published versions and the other branches are complete
  facts.unreadBranches.push(...unread)
}

// ---- the notes and try-out issue of each version ----
// Anyone can open an issue on a public repository: only these authors speak for a release.
const NOTE_AUTHORS = ['OWNER', 'MEMBER', 'COLLABORATOR']

/** The search answer's issues whose title names a version, split by whether their author may write release notes. */
export function sortNotes(items, title) {
  const re = new RegExp(title)
  const notes = []
  const leftOut = []
  for (const i of items) {
    const m = re.exec(i.title)
    if (!m) {
      continue
    }
    if (!NOTE_AUTHORS.includes(i.author_association)) {
      leftOut.push(i.number)
      continue
    }
    notes.push({
      version: m.groups?.version ?? m[1],
      number: i.number,
      state: String(i.state).toUpperCase(),
      url: i.html_url,
      title: i.title
    })
  }
  return { notes, leftOut }
}

async function collectNotes(facts, { config }) {
  const n = config.versions?.notes_issue
  if (!n) {
    return
  }
  // `gh issue list` cannot say who an author is to the repository; the search API can.
  const { items } = await gh([
    'api',
    '-X',
    'GET',
    'search/issues',
    '-f',
    `q=repo:${n.repo} is:issue ${n.search}`,
    '-f',
    'sort=created',
    '-f',
    'per_page=40'
  ])
  const { notes, leftOut } = sortNotes(items, n.title)
  facts.notes.push(...notes)
  facts.notesLeftOut.push(...leftOut)
}

// ---- paired computers: the version each reports now ----
const askHost = async (cli, h, args) => {
  try {
    const s = (await json(cli, ['status', '--json', ...args], { timeout: 25000 })).result?.runtime
    return {
      name: h.name,
      platform: h.platform ?? null,
      version: s?.appVersion ?? null,
      ok: Boolean(s?.reachable),
      at: iso()
    }
  } catch (e) {
    return {
      name: h.name,
      platform: h.platform ?? null,
      version: null,
      ok: false,
      at: iso(),
      error: String(e.message).split('\n')[0].slice(0, 120)
    }
  }
}

async function collectHosts(facts, { config, cli }) {
  if (config.hosts?.source !== 'plugly') {
    return
  }
  const list = (await json(cli, ['host', 'list', '--json'], { timeout: 30000 })).result?.hosts ?? []
  const alias = config.hosts.alias ?? {}
  const { here, envs, localName } = hostsToAsk(list, config)
  const res = await Promise.all([
    ...(here ? [askHost(cli, { name: localName, platform: here.platform }, [])] : []),
    ...envs.map((h) => askHost(cli, h, ['--environment', h.name]))
  ])
  facts.hosts.push(
    ...res.map((r) => ({
      ...r,
      name: alias[r.name] ?? (r.name === localName ? 'This computer' : r.name)
    }))
  )
}

// ---- rich items that wait for the owner ----
async function collectItems(facts, { config, cli }) {
  // Without the project id, or without a list in the answer, nothing was read: that is not "no items".
  if (!config.project?.item_scope) {
    throw new Error(
      'project.item_scope is not set, so the items that wait for the owner were not read'
    )
  }
  const r = await json(
    cli,
    [
      'item',
      'list',
      '--state',
      'awaiting',
      '--project',
      config.project.item_scope,
      '--json',
      '--limit',
      '50'
    ],
    { timeout: 30000 }
  )
  facts.needs.push(...needsFromItems(r))
}

function markUnreadableReleases(facts, sources) {
  // A release whose commit history could not be read says nothing about which changes it holds.
  for (const repo of new Set(facts.versions.map((v) => v.repo))) {
    const unreadable = facts.versions.filter((v) => v.repo === repo && v.unknown).map((v) => v.tag)
    const name = sourceName('versions', repo)
    if (unreadable.length && sources[name]?.ok) {
      sources[name] = {
        ...sources[name],
        ok: false,
        error: `release history could not be read for ${unreadable.join(', ')}`
      }
    }
  }
}

/** The versions of one repository: its tracks, read from its own checkout against its own merged changes. */
async function repoVersions(part, { config, tag, checkoutDir, fetchGit }) {
  const tracks = (config.versions?.tracks ?? []).filter((t) => trackRepo(config, t) === tag)
  if (tag && tracks.length && !checkoutDir) {
    throw new Error(`no checkout is set for ${tag}, so its release history is not read`)
  }
  const cuts = tracks.some((t) => t.id === config.versions?.cuts?.track) ? config.versions.cuts : undefined
  const versions = { ...config.versions, tracks, cuts }
  await collectVersions(part, { config: { versions }, checkoutDir, fetchGit })
}

export async function collect({
  config,
  home,
  checkout,
  fetchGit = true,
  cli = process.env.CM_STATUS_CLI || config.cli || 'plugly'
}) {
  const now = new Date()
  const sources = {}
  const repos = config.repos?.length ? config.repos : [{}]
  const limits = config.limits ?? {}
  const facts = {
    schema: 'concertmaster.status.facts/v1',
    at: iso(now),
    sources,
    merged: [],
    open: [],
    issues: [],
    versions: [],
    notes: [],
    notesLeftOut: [],
    lanes: [],
    blockers: [],
    needs: [],
    hosts: [],
    main: null,
    cuts: [],
    unreadBranches: []
  }

  // ---- ledger: lanes, blockers, asks ----
  const ledger = await source(sources, 'ledger', async () => readLedger(home, sources))
  let prLane = new Map()
  if (ledger) {
    prLane = ledgerLanes(ledger, facts, now, repos)
    ledgerBlockers(ledger, facts)
    ledgerNeeds(ledger, facts, config)
  }

  const reads = repos.map((r, n) => {
    const tag = n ? tagOf(config, r.slug) : undefined
    const branch = r.branch ?? 'main'
    const checkoutDir = (n ? r.checkout : (checkout ?? r.checkout)) ?? null
    const part = { merged: [], versions: [], cuts: [], unreadBranches: [] }
    const githubP = source(sources, sourceName('github', tag), () =>
      collectGithub({ slug: r.slug, branch, tag, many: repos.length > 1, limits, prLane })
    )
    const checksP = source(sources, sourceName('checks', tag), () =>
      collectChecks(facts, { slug: r.slug, branch, tag, required: requiredOf(config, tag) })
    )
    const tracked = (config.versions?.tracks ?? []).some((t) => trackRepo(config, t) === tag)
    const versionsP =
      tag && !tracked
        ? null
        : source(sources, sourceName('versions', tag), async () => {
            part.merged = (await githubP)?.merged ?? []
            await repoVersions(part, { config, tag, checkoutDir, fetchGit })
          })
    return { tag, part, githubP, checksP, versionsP }
  })
  const notesP = source(sources, 'notes', () => collectNotes(facts, { config }))
  const hostsP = source(sources, 'hosts', () => collectHosts(facts, { config, cli }))
  const itemsP = source(sources, 'items', () => collectItems(facts, { config, cli }))

  const found = await Promise.all(reads.map((r) => r.githubP))
  await Promise.all([...reads.flatMap((r) => [r.checksP, r.versionsP]), notesP, hostsP, itemsP])
  for (const kind of ['merged', 'open', 'issues']) {
    facts[kind] = found.flatMap((f) => f?.[kind] ?? [])
  }
  // one list of several repositories: the newest first, so no limit hides it behind an older one of an earlier entry
  if (repos.length > 1) {
    facts.merged.sort((a, b) => String(b.mergedAt).localeCompare(String(a.mergedAt)))
  }
  for (const { tag, part } of reads) {
    const of = tag ? { repo: tag } : {}
    facts.versions.push(...part.versions.map((v) => ({ ...of, ...v })))
    facts.cuts.push(...part.cuts.map((k) => ({ ...of, ...k })))
    facts.unreadBranches.push(...part.unreadBranches.map((b) => (tag ? `${b} of ${tag}` : b)))
  }
  markUnreadableReleases(facts, sources)
  // the ledger is as fresh as its last health check: that is what "older than two intervals" is measured on
  stampLedger(sources)
  return facts
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const config = JSON.parse(readFileSync(arg('config'), 'utf8'))
  const out = arg('out')
  const facts = await collect({
    config,
    home: arg('home'),
    checkout: arg('checkout'),
    fetchGit: !flag('no-fetch')
  })
  mkdirSync(dirname(out), { recursive: true })
  writeFileSync(out, JSON.stringify(facts))
  const bad = Object.entries(facts.sources).filter(([, s]) => !s.ok)
  const dead = facts.lanes.filter((l) => l.dead).map((l) => l.name)
  if (dead.length) {
    process.stderr.write(
      `dead agents (in the ledger, not found alive or silent for 7 days; not shown, no colour): ${dead.join(', ')}\n`
    )
  }
  process.stderr.write(
    `collect: ${facts.merged.length} merged, ${facts.open.length} open, ${facts.versions.length} versions, ${facts.lanes.length} lanes, ${facts.needs.length} needs${bad.length ? `; FAILED: ${bad.map(([n, s]) => `${n} (${s.error})`).join('; ')}` : ''}\n`
  )
}
