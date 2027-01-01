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
//     blockers[], needs[], hosts[], main }
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { redact, safeText } from './redact.mjs'

const sh = promisify(execFile)
const arg = (n, d = null) => {
  const i = process.argv.indexOf(`--${n}`)
  return i > 0 ? process.argv[i + 1] : d
}
const flag = (n) => process.argv.includes(`--${n}`)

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

export async function collect({
  config,
  home,
  checkout,
  fetchGit = true,
  cli = process.env.CM_STATUS_CLI || config.cli || 'plugly'
}) {
  const now = new Date()
  const sources = {}
  const main = config.repos?.[0]
  const slug = main?.slug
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
    lanes: [],
    blockers: [],
    needs: [],
    hosts: [],
    main: null,
    cuts: []
  }

  // ---- ledger: lanes, blockers, asks ----
  const ledger = await source(sources, 'ledger', async () => {
    const path = join(home, 'ledger.json')
    if (!existsSync(path)) {
      throw new Error('no ledger in the state directory')
    }
    const l = JSON.parse(readFileSync(path, 'utf8'))
    sources.ledgerAt = l.health?.checkedAt ?? null
    return l
  })
  const prLane = new Map()
  if (ledger) {
    const quiet = new Set(['retired', 'done', 'torn-down', 'teardown', 'gone'])
    const toPr = [] // [pr, names, alive]
    for (const [key, w] of Object.entries(ledger.workers ?? {})) {
      const known = !(quiet.has(w.state) || w.kind === 'retired' || !(w.host ?? ''))
      // an agent counts only with a positive health word; none, or one the check does not know, means not found alive
      const word = w.health?.word ?? null
      const lastAt = w.live?.lastTranscriptAt ?? w.lastOutputAt ?? w.updatedAt ?? null
      const found = ['running', 'idle', 'waiting on you', 'stuck', 'asleep'].includes(word)
      const silent = word !== 'asleep' && (!lastAt || now - Date.parse(lastAt) > 7 * 86400000)
      if (w.pr != null) {
        toPr.push([Number(w.pr), [key, w.lane].filter(Boolean), known && found && !silent])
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
        task: safeText(ownerWords(w.task)),
        meaning: safeText(plain(w.health?.meaning)).slice(0, 200),
        dead: !found || silent,
        lastAt,
        working: w.state === 'running' && ['running', 'stuck'].includes(word)
      })
    }
    // a change belongs to the agent that is alive now; a dead one is only the fallback
    for (const [n, names, alive] of toPr) {
      if (!prLane.has(n) || (alive && !prLane.get(n).alive)) {
        prLane.set(n, { names, alive })
      }
    }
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

  // ---- GitHub ----
  const gh = (a, o) => json('gh', a, o)
  const checkoutDir = checkout ?? main?.checkout ?? null
  const mergedP = source(sources, 'github', async () => {
    const [merged, open, issues] = await Promise.all([
      gh([
        'pr',
        'list',
        '-R',
        slug,
        '--state',
        'merged',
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
    facts.merged = merged.map((p) => ({
      number: p.number,
      title: redact(p.title),
      mergedAt: p.mergedAt,
      oid: p.mergeCommit?.oid ?? null,
      issues: (p.closingIssuesReferences ?? []).map((i) => i.number),
      lane: prLane.get(p.number)?.names[0] ?? null,
      lanes: prLane.get(p.number)?.names ?? []
    }))
    facts.open = open.map((p) => ({
      number: p.number,
      title: redact(p.title),
      draft: p.isDraft,
      createdAt: p.createdAt,
      updatedAt: p.updatedAt,
      issues: (p.closingIssuesReferences ?? []).map((i) => i.number),
      lane: prLane.get(p.number)?.names[0] ?? null,
      lanes: prLane.get(p.number)?.names ?? [],
      failed: (p.statusCheckRollup ?? [])
        .filter((c) => ['FAILURE', 'TIMED_OUT', 'ERROR'].includes(c.conclusion ?? c.state))
        .map((c) => c.name ?? c.context)
    }))
    facts.issues = issues.map((i) => ({
      number: i.number,
      title: redact(i.title),
      labels: (i.labels ?? []).map((l) => l.name),
      createdAt: i.createdAt
    }))
  })

  // ---- required checks on the main branch (only when the config names any) ----
  const checksP = source(sources, 'checks', async () => {
    const required = config.checks?.required ?? []
    if (!required.length) {
      return
    }
    const pages = await run(
      'gh',
      [
        'api',
        '--paginate',
        `repos/${slug}/commits/${main.branch ?? 'main'}/check-runs?per_page=100`,
        '--jq',
        '.check_runs[] | {name, conclusion}'
      ],
      { timeout: 60000 }
    )
    const runs = pages
      .split('\n')
      .filter(Boolean)
      .map((l) => JSON.parse(l))
    const missing = required.filter((n) => !runs.some((r) => r.name === n))
    if (missing.length) {
      throw new Error(`no result for the required check ${missing.join(', ')}`)
    }
    facts.main = {
      failed: runs.filter((r) => ['failure', 'timed_out'].includes(r.conclusion)).map((r) => r.name)
    }
  })

  // ---- published versions, and the changes each holds ----
  const versionsP = source(sources, 'versions', async () => {
    const tracks = config.versions?.tracks ?? []
    if (!tracks.length) {
      return
    }
    await mergedP
    if (fetchGit && checkoutDir !== undefined) {
      await run(
        'git',
        ['fetch', '--quiet', '--tags', 'origin', '+refs/heads/*:refs/remotes/origin/*'],
        { cwd: checkoutDir ?? undefined, timeout: 90000 }
      ).catch(() => {})
    }
    const hist = String(config.versions?.history ?? 3000)
    for (const t of tracks) {
      const tagRe = new RegExp(t.tag)
      const fromRe = new RegExp(t.built_from)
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
      const got = await Promise.all(
        mine.map(async (r) => {
          const rel = await gh(['release', 'view', r.tagName, '-R', t.repo, '--json', 'body,url'])
          const sha = fromRe.exec(rel.body ?? '')?.[1] ?? null
          let prs = []
          // Release membership is unknown until a commit log was read: an empty one is not "no changes".
          let unknown = true
          if (sha) {
            let log = ''
            try {
              log = await run('git', ['log', '--format=%H%x1f%s%x1f%b%x1e', '-n', hist, sha], {
                cwd: checkoutDir ?? undefined
              })
            } catch {
              await run('git', ['fetch', '--quiet', 'origin', sha], {
                cwd: checkoutDir ?? undefined,
                timeout: 60000
              }).catch(() => {})
              log = await run('git', ['log', '--format=%H%x1f%s%x1f%b%x1e', '-n', hist, sha], {
                cwd: checkoutDir ?? undefined
              }).catch(() => '')
            }
            unknown = log.trim() === ''
            prs = changesIn(log, facts.merged)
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
        })
      )
      facts.versions.push(...got)
    }
    // a version that is cut on a branch but not published yet: its changes are on their way
    const cuts = config.versions?.cuts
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
        }).catch(() => '')
        facts.cuts.push({
          track: cuts.track,
          version: m[1],
          branch: ref.replace(/^origin\//, ''),
          prs: changesIn(log, facts.merged)
        })
      }
    }
  })

  // ---- the notes and try-out issue of each version ----
  const notesP = source(sources, 'notes', async () => {
    const n = config.versions?.notes_issue
    if (!n) {
      return
    }
    const re = new RegExp(n.title)
    const list = await gh([
      'issue',
      'list',
      '-R',
      n.repo,
      '--state',
      'all',
      '--search',
      n.search,
      '--limit',
      '40',
      '--json',
      'number,title,state,url'
    ])
    for (const i of list) {
      const m = re.exec(i.title)
      if (m) {
        facts.notes.push({
          version: m.groups?.version ?? m[1],
          number: i.number,
          state: i.state,
          url: i.url,
          title: i.title
        })
      }
    }
  })

  // ---- paired computers: the version each reports now ----
  const hostsP = source(sources, 'hosts', async () => {
    if (config.hosts?.source !== 'plugly') {
      return
    }
    const list =
      (await json(cli, ['host', 'list', '--json'], { timeout: 30000 })).result?.hosts ?? []
    const alias = config.hosts.alias ?? {}
    const { here, envs, localName } = hostsToAsk(list, config)
    const ask = async (h, args) => {
      try {
        const s = (await json(cli, ['status', '--json', ...args], { timeout: 25000 })).result
          ?.runtime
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
    const res = await Promise.all([
      ...(here ? [ask({ name: localName, platform: here.platform }, [])] : []),
      ...envs.map((h) => ask(h, ['--environment', h.name]))
    ])
    facts.hosts.push(
      ...res.map((r) => ({
        ...r,
        name: alias[r.name] ?? (r.name === localName ? 'This computer' : r.name)
      }))
    )
  })

  // ---- rich items that wait for the owner ----
  const itemsP = source(sources, 'items', async () => {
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
  })

  await Promise.all([mergedP, checksP, versionsP, notesP, hostsP, itemsP])
  // A release whose commit history could not be read says nothing about which changes it holds.
  const unreadable = facts.versions.filter((v) => v.unknown).map((v) => v.tag)
  if (unreadable.length && sources.versions?.ok) {
    sources.versions = {
      ...sources.versions,
      ok: false,
      error: `release history could not be read for ${unreadable.join(', ')}`
    }
  }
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
