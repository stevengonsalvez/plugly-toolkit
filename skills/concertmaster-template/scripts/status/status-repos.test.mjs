// Several repositories (#505). Run: node --test .agents/skills/concertmaster/scripts/status/
// Two made-up repositories: acme/app (the first one) and acme/two.
import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, chmodSync, readdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, delimiter } from 'node:path'
import { ledgerLanes } from './collect-ledger.mjs'
import { repoProblem } from './config-check.mjs'
import { keyOf, refOf, storedKey } from './keys.mjs'
import { renderPage, renderChat } from './page.mjs'
import { featureOf } from './titles.mjs'
import { NOW, ago, config, facts, pr, ver, model, feat } from './test-kit.mjs'
import { oneRepoInput, oneRepo } from './one-repo-data.mjs'
import { buildModel } from './model.mjs'

const FIRST = 'acme/app'
const TWO = 'acme/two'
const repos = [
  { id: 'main', slug: FIRST, branch: 'main' },
  { id: 'two', slug: TWO, branch: 'trunk' }
]
/** The test-kit project over two repositories; `named` is the feature that names acme/two. */
const two = (named = 'voice', over = {}) => {
  const c = config({ repos, ...over })
  c.features = c.features.map((f) => (f.id === named ? { ...f, repos: [TWO] } : f))
  return c
}
const inTwo = (number, title, extra = {}) => pr(number, title, { repo: TWO, ...extra })
const ok = { ok: true, at: NOW }

test('a project with one repository gives the same page as before', () => {
  const m = buildModel(oneRepoInput)
  const got = { page: renderPage(m, oneRepo).doc, chat: renderChat(m, oneRepo) }
  const held = JSON.parse(readFileSync(new URL('./fixtures/one-repo-page.json', import.meta.url), 'utf8'))
  assert.deepEqual(JSON.parse(JSON.stringify(got)), held)
})

test('the config check reads every entry of repos and the repos a feature names', () => {
  assert.equal(repoProblem(two()), null)
  assert.match(repoProblem({ repos: [repos[0], { slug: 'nope' }] }), /repos\[1\]\.slug/)
  assert.match(repoProblem({ repos: [repos[0], { slug: 'Acme/App' }] }), /twice/)
  assert.match(repoProblem({ repos, features: [{ id: 'x', repos: ['acme/three'] }] }), /feature x/)
  assert.match(repoProblem({ repos: [{ slug: FIRST, required_checks: 'build' }] }), /required_checks/)
})

test('every key holds the repository, and what was stored without one is of the first', () => {
  assert.equal(keyOf({ number: 7 }, FIRST), 'acme/app#7')
  assert.equal(keyOf({ number: 7, repo: TWO }, FIRST), 'acme/two#7')
  assert.equal(storedKey(7, FIRST), 'acme/app#7')
  assert.equal(storedKey('fault:7', FIRST), 'fault:acme/app#7')
  assert.equal(storedKey('fault:acme/two#7', FIRST), 'fault:acme/two#7')
  assert.equal(refOf({ number: 7 }), '#7')
  assert.equal(refOf({ number: 7, repo: TWO }), 'two#7')
})

test('a feature takes the changes of a repository it names before scopes; issue numbers count per repository', () => {
  const f = two('voice').features
  assert.equal(featureOf({ repo: TWO, title: 'feat(hub): x', issues: [] }, f, FIRST), 'voice')
  assert.equal(featureOf({ title: 'feat(hub): x', issues: [] }, f, FIRST), 'hub')
  assert.equal(featureOf({ title: 'x', issues: [10] }, f, FIRST), 'apps')
  assert.equal(featureOf({ repo: TWO, title: 'x', issues: [10] }, f, FIRST), 'voice', 'issue 10 of two is not issue 10 of app')
  assert.equal(featureOf({ repo: TWO, title: 'x', issues: [20] }, two('apps').features, FIRST), 'apps')
})

test('the same number in both repositories is two changes, and the page says which is which', () => {
  const c = two()
  const m = model(
    {
      merged: [pr(1, 'feat(hub): first side'), inTwo(1, 'feat: second side')],
      versions: [ver('desktop', '1.0.0', [1])]
    },
    c,
    { words: { 'acme/two#1': { sentence: 'Second side' }, 1: { sentence: 'First side' } } }
  )
  assert.equal(feat(m, 'hub').shipped.length, 1)
  assert.equal(feat(m, 'voice').shipped.length, 0, 'the version of the first repository holds its own #1 only')
  assert.equal(feat(m, 'hub').shipped[0].sentence, 'First side')
  assert.equal(feat(m, 'voice').waiting[0].sentence, 'Second side')
  assert.match(JSON.stringify(renderPage(m, c).doc), /Second side \(two#1\)/)
  assert.match(JSON.stringify(renderPage(m, c).doc), /First side \(#1\)/)
  assert.deepEqual([...m.snapshot.mergedNumbers].sort(), ['acme/app#1', 'acme/two#1'])
})

test('a repository with no version track follows merge_ships on its own; one with versions does not', () => {
  const c = two('voice', { project: { name: 'Acme', interval_minutes: 15, merge_ships: true } })
  const m = model({ merged: [pr(1, 'feat(hub): a'), inTwo(2, 'feat: b')] }, c)
  assert.equal(feat(m, 'voice').colour, 'green')
  assert.equal(feat(m, 'hub').colour, 'blue', 'merged, not published')
})

test('numbers stored before the repository was in the key are of the first repository', () => {
  const m = model({ merged: [pr(1, 'feat(hub): a'), inTwo(1, 'feat: b')] }, two(), {
    prev: { at: ago(30), mergedNumbers: [1], versions: [], needIds: [], features: {} }
  })
  const news = JSON.stringify(m.news)
  assert.doesNotMatch(news, /\(#1\)/)
  assert.deepEqual([...m.snapshot.mergedNumbers].sort(), ['acme/app#1', 'acme/two#1'])
})

test('a repository that cannot be read is named as unknown, and only its own part is unsure', () => {
  const sources = { github: ok, ledger: ok, 'github acme/two': { ok: false, at: NOW, error: 'x' } }
  const c = two()
  const m = model({ sources, merged: [pr(1, 'feat(hub): a')], versions: [ver('desktop', '1.0.0', [1])] }, c)
  assert.equal(feat(m, 'voice').colour, 'amber')
  assert.match(feat(m, 'voice').reason, /acme\/two/)
  assert.equal(feat(m, 'hub').colour, 'green')
  assert.match(renderChat(m, c), /github acme\/two could not be read/)
})

test('unreadable versions or checks of one repository make only its own part unsure', () => {
  const sources = { github: ok, ledger: ok, versions: ok, 'checks acme/two': { ok: false, at: NOW } }
  const m = model({ sources, merged: [pr(1, 'feat(hub): a')], versions: [ver('desktop', '1.0.0', [1])] }, two())
  assert.equal(feat(m, 'voice').colour, 'amber')
  assert.equal(feat(m, 'hub').colour, 'green')
})

test('a failed required check and a live fault of the second repository reach the feature that names it', () => {
  const m = model(
    {
      repoMain: [{ repo: TWO, failed: ['build'] }],
      issues: [{ repo: TWO, number: 10, title: 'Crash', labels: ['live-fault'], createdAt: ago(2) }]
    },
    two()
  )
  assert.equal(feat(m, 'voice').colour, 'red')
  assert.match(feat(m, 'voice').reasons.map((r) => r.reason).join(' | '), /main branch of acme\/two/)
  assert.ok(feat(m, 'voice').reasons.some((r) => r.key === 'fault:acme/two#10'))
  assert.equal(feat(m, 'apps').faults.length, 0, 'issue 10 of two is not issue 10 of app')
})

test('the collector reads every repository on its own main branch and goes on when one cannot be read', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-repos-'))
  mkdirSync(join(dir, 'bin'))
  const gh = join(dir, 'bin', 'gh')
  // acme/two answers a merged change on `trunk` only; acme/gone answers nothing
  writeFileSync(
    gh,
    `#!/usr/bin/env node
const argv = process.argv.slice(2)
const repo = argv[argv.indexOf('-R') + 1]
const out = (v) => process.stdout.write(JSON.stringify(v))
if (repo === 'acme/gone') { process.stderr.write('not found'); process.exit(1) }
if (argv[0] === 'pr' && argv.includes('merged')) {
  const base = argv[argv.indexOf('--base') + 1]
  out(base === (repo === 'acme/two' ? 'trunk' : 'main') ? [{ number: 1, title: 'feat: ' + repo, mergedAt: '${NOW}' }] : [])
} else out([])
`
  )
  chmodSync(gh, 0o755)
  const c = config({ repos: [...repos, { id: 'gone', slug: 'acme/gone' }], versions: undefined, checks: undefined })
  writeFileSync(join(dir, 'config.json'), JSON.stringify(c))
  execFileSync(
    process.execPath,
    [new URL('./collect.mjs', import.meta.url).pathname, '--config', join(dir, 'config.json'), '--home', dir, '--out', join(dir, 'facts.json'), '--no-fetch'],
    { env: { ...process.env, PATH: `${join(dir, 'bin')}${delimiter}${process.env.PATH}` }, stdio: 'pipe' }
  )
  const facts = JSON.parse(readFileSync(join(dir, 'facts.json'), 'utf8'))
  assert.deepEqual(facts.merged.map((p) => [p.repo, p.number]), [[undefined, 1], [TWO, 1]])
  assert.equal(facts.sources.github.ok, true)
  assert.equal(facts.sources['github acme/gone'].ok, false)
})

const temp = () => mkdtempSync(join(tmpdir(), 'cm-status-repos-'))
const script = (name) => new URL(name, import.meta.url).pathname
const ghOnPath = (dir, body) => {
  mkdirSync(join(dir, 'bin'), { recursive: true })
  writeFileSync(join(dir, 'bin', 'gh'), `#!/usr/bin/env node\n${body}`)
  chmodSync(join(dir, 'bin', 'gh'), 0o755)
  return { ...process.env, PATH: `${join(dir, 'bin')}${delimiter}${process.env.PATH}` }
}

test('each repository has its own versions, read from its own checkout, and its own required checks', () => {
  const dir = temp()
  const git = (cwd, ...args) =>
    execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false', ...args], { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim()
  const checkout = (name) => {
    const at = join(dir, name)
    mkdirSync(at)
    git(at, 'init', '-q', '-b', 'main')
    git(at, 'commit', '-q', '--allow-empty', '-m', `feat: ${name} (#1)`)
    return { at, sha: git(at, 'rev-parse', 'HEAD') }
  }
  const app = checkout('app')
  const other = checkout('two')
  const env = ghOnPath(
    dir,
    `const argv = process.argv.slice(2)
const repo = argv.includes('-R') ? argv[argv.indexOf('-R') + 1] : ''
const out = (v) => process.stdout.write(JSON.stringify(v))
if (argv[0] === 'api') process.stdout.write(JSON.stringify({ name: 'build', conclusion: argv.join(' ').includes('acme/two/commits/trunk') ? 'failure' : 'success' }))
else if (argv[0] === 'pr' && argv.includes('merged')) out([{ number: 1, title: 'feat: x', mergedAt: '${NOW}' }])
else if (argv[0] === 'release' && argv[1] === 'list') out([{ tagName: repo === 'acme/two' ? 'v2.0.0' : 'v1.0.0', publishedAt: '${NOW}' }])
else if (argv[0] === 'release') out({ body: 'sha ' + (repo === 'acme/two' ? '${other.sha}' : '${app.sha}'), url: 'https://example.com/' + repo })
else out([])
`
  )
  const track = (id, repo) => ({ id, name: id, repo, tag: '^v(.*)$', built_from: 'sha (\\w+)' })
  const c = config({
    repos: [{ ...repos[0], checkout: app.at }, { ...repos[1], checkout: other.at }],
    versions: { tracks: [track('desktop', FIRST), track('service', TWO)] }
  })
  writeFileSync(join(dir, 'config.json'), JSON.stringify(c))
  const read = (cfg) => {
    writeFileSync(join(dir, 'config.json'), JSON.stringify(cfg))
    execFileSync(process.execPath, [script('./collect.mjs'), '--config', join(dir, 'config.json'), '--home', dir, '--out', join(dir, 'facts.json'), '--no-fetch'], { env, stdio: 'pipe' })
    return JSON.parse(readFileSync(join(dir, 'facts.json'), 'utf8'))
  }
  const got = read(c)
  assert.deepEqual(got.versions.map((v) => [v.repo, v.track, v.version, v.prs, v.url]), [
    [undefined, 'desktop', '1.0.0', [1], 'https://example.com/acme/app'],
    [TWO, 'service', '2.0.0', [1], 'https://example.com/acme/two']
  ])
  assert.deepEqual(got.main, { failed: [] })
  assert.deepEqual(got.repoMain, [{ repo: TWO, failed: ['build'] }])
  const blind = read({ ...c, repos: [c.repos[0], repos[1]] })
  assert.equal(blind.sources.versions.ok, true)
  assert.match(blind.sources['versions acme/two'].error, /no checkout is set for acme\/two/)
})

test('a ledger row works in the repository its pull request names', () => {
  const made = facts()
  const row = { host: 'cloud-1', state: 'running', health: { word: 'running' }, updatedAt: NOW }
  const ledger = {
    workers: { 'w-a': { ...row, pr: 5 }, 'w-b': { ...row, pr: 5 } },
    prs: {
      'app#5': { repo: 'Acme/App', number: 5, driver: 'w-a' },
      'two#5': { repo: 'Acme/Two', number: 5, driver: 'w-b' }
    }
  }
  const lanes = ledgerLanes(ledger, made, Date.parse(NOW), repos)
  assert.deepEqual(lanes.get(5).names, ['w-a'])
  assert.deepEqual(lanes.get('acme/two#5').names, ['w-b'])
  assert.deepEqual(made.lanes.map((l) => l.repo), [undefined, TWO])
})

test('sentences are asked per repository and stored with it; a sentence stored by number is not asked again', () => {
  const dir = temp()
  const seen = join(dir, 'gh.log')
  const env = ghOnPath(
    dir,
    `require('node:fs').appendFileSync(${JSON.stringify(seen)}, process.argv.slice(2).join(' ') + '\\n')
process.stdout.write('{"body":"text"}')`
  )
  const words = join(dir, 'model.mjs')
  writeFileSync(words, `process.stdin.resume(); process.stdout.write(JSON.stringify([{ number: 2, sentence: 'A sentence', try: null, feature: null }]))`)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos, words: { command: [process.execPath, words] } })))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString(), merged: [pr(1, 'feat(hub): a'), pr(2, 'feat(hub): b'), inTwo(2, 'feat: c')] })))
  const run = () =>
    spawnSync(process.execPath, [script('./run.mjs'), 'words', '--config', join(dir, 'config.json'), '--home', dir, '--facts', join(dir, 'facts.json')], { encoding: 'utf8', env })
  mkdirSync(join(dir, 'status'))
  assert.equal(run().status, 0)
  const file = () => join(dir, 'status', readdirSync(join(dir, 'status')).find((f) => /^words-.*\.json$/.test(f)))
  assert.deepEqual(Object.keys(JSON.parse(readFileSync(file(), 'utf8'))).sort(), ['acme/app#2', 'acme/two#2'])
  assert.match(readFileSync(seen, 'utf8'), /pr view 2 -R acme\/two/)
  // what a one-repository project stored before: bare numbers
  writeFileSync(file(), JSON.stringify({ 1: { sentence: 'Old', feature: null }, 2: { sentence: 'Old', feature: null }, 'acme/two#2': { sentence: 'Kept', feature: null } }))
  writeFileSync(seen, '')
  assert.equal(run().status, 0)
  assert.equal(readFileSync(seen, 'utf8'), '')
})

// ---- the twelve points of the review of the first head (p1 to p12) ----

const withVersions = (c) => ({ ...c, versions: { tracks: [{ id: 'desktop', name: 'Desktop', repo: FIRST }] } })
const page = (m, c) => JSON.stringify(renderPage(m, c).doc)

test('p1: what merging ships in a repository with no track is listed, and each change says how it shipped', () => {
  const c = withVersions(two('voice', { project: { name: 'Acme', interval_minutes: 15, merge_ships: true } }))
  const m = model({ merged: [pr(1, 'feat(hub): a'), inTwo(2, 'feat: b')], versions: [ver('desktop', '1.0.0', [1])] }, c)
  const finished = renderPage(m, c).doc.surface.sections.find((x) => x.id === 'finished')
  assert.match(JSON.stringify(finished), /two#2/)
  assert.match(feat(m, 'voice').reason, /merging ships/)
  assert.doesNotMatch(feat(m, 'hub').reason, /merging/)
  const dir = temp()
  const words = join(dir, 'model.mjs')
  writeFileSync(words, `process.stdin.resume(); process.stdout.write(JSON.stringify([{ number: 2, sentence: 'Shipped by merge', try: null, feature: null }]))`)
  writeFileSync(join(dir, 'config.json'), JSON.stringify({ ...c, words: { command: [process.execPath, words] } }))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString(), merged: [inTwo(2, 'feat: b')] })))
  mkdirSync(join(dir, 'status'))
  const env = ghOnPath(dir, `process.stdout.write('{}')`)
  spawnSync(process.execPath, [script('./run.mjs'), 'words', '--config', join(dir, 'config.json'), '--home', dir, '--facts', join(dir, 'facts.json')], { env })
  const stored = readdirSync(join(dir, 'status')).find((f) => /^words-.*\.json$/.test(f))
  assert.ok(stored && 'acme/two#2' in JSON.parse(readFileSync(join(dir, 'status', stored), 'utf8')), 'its sentence is asked for')
})

test('p2: a repository that cannot be read keeps what was seen, says unknown, and gives no false news after', () => {
  const c = two()
  const prev = { at: ago(2), read: [FIRST, TWO], mergedNumbers: ['acme/app#1', 'acme/two#5'], versions: [], needIds: [], features: {} }
  const sources = { github: ok, ledger: ok, 'github acme/two': { ok: false, at: NOW } }
  const blind = model({ sources, merged: [pr(1, 'feat(hub): a')] }, c, { prev })
  assert.match(JSON.stringify(blind.news), /unknown for acme\/two/)
  assert.ok(blind.snapshot.mergedNumbers.includes('acme/two#5'))
  const back = model({ merged: [pr(1, 'feat(hub): a'), inTwo(5, 'feat: b')] }, c, { prev: blind.snapshot })
  assert.doesNotMatch(JSON.stringify(back.news), /new change/)
})

test('p2: a repository the snapshot never had is compared with the last 24 hours', () => {
  const prev = { at: ago(2), mergedNumbers: [1], versions: [], needIds: [], features: {} }
  const m = model({ merged: [pr(1, 'feat(hub): a'), inTwo(1, 'feat: old'), inTwo(2, 'feat: fresh', { mergedAt: ago(2) })] }, two(), { prev })
  const news = JSON.stringify(m.news)
  assert.match(news, /1 new change merged/)
  assert.match(news, /two#2/)
})

test('p3: a skipped or stopped version and a release note belong to one repository', () => {
  const tracks = [{ id: 'desktop', name: 'Desktop', repo: FIRST }, { id: 'service', name: 'Service', repo: TWO }]
  const c = two('voice', { versions: { tracks, skipped: ['1.2.0'], notes_issue: { repo: FIRST } } })
  const of = (repo, v) => ({ ...v, ...(repo && { repo }) })
  const f = { merged: [inTwo(2, 'feat: b')], versions: [of(TWO, ver('service', '1.2.0', [2]))] }
  assert.equal(feat(model(f, c), 'voice').shipped.length, 1, 'a bare skipped entry is of the first repository')
  const named = { ...c, versions: { ...c.versions, skipped: ['service:1.2.0'] } }
  assert.equal(feat(model(f, named), 'voice').shipped.length, 0)
  const noted = model({ ...f, notes: [{ version: '1.2.0', number: 40, url: 'https://example.com/40' }] }, { ...c, versions: { ...c.versions, skipped: [] } })
  assert.equal(noted.finished.versions[0].note, null, 'a note of the first repository is not one of the second')
  const cut = { merged: [inTwo(3, 'feat: c')], cuts: [of(TWO, { track: 'service', version: '1.3.0', prs: [3] })] }
  const stopped = model(cut, { ...c, versions: { ...c.versions, skipped: [], stopped: [{ version: '1.3.0', reason: 'no' }] } })
  assert.equal(stopped.finished.cuts[0].stopped, null)
})

test('p4: sentences and snapshots stored by number are rewritten once, so a new order of repos keeps them', () => {
  const dir = temp()
  mkdirSync(join(dir, 'status'))
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos })))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString(), merged: [pr(1, 'feat(hub): a')] })))
  // the page check of the fleet command, answered by a stub
  writeFileSync(join(dir, 'cli.sh'), `#!/usr/bin/env bash\necho '{"ok":true,"result":{}}'\n`)
  chmodSync(join(dir, 'cli.sh'), 0o755)
  const env = { ...process.env, CM_STATUS_CLI: join(dir, 'cli.sh') }
  const run = (...args) => execFileSync(process.execPath, [script('./run.mjs'), ...args, '--config', join(dir, 'config.json'), '--home', dir, '--facts', join(dir, 'facts.json')], { encoding: 'utf8', stdio: 'pipe', env })
  run('page', '--save', '--out', join(dir, 'page.json'))
  const status = join(dir, 'status')
  const hash = readdirSync(status).find((f) => f.startsWith('snapshots-')).slice('snapshots-'.length)
  const words = join(status, `words-${hash}.json`)
  const snaps = join(status, `snapshots-${hash}`)
  const snap = join(snaps, '2000-01-01T000000Z.json')
  writeFileSync(snap, readFileSync(join(snaps, readdirSync(snaps)[0]), 'utf8'))
  writeFileSync(words, JSON.stringify({ 1: { sentence: 'Stored before' } }))
  writeFileSync(snap, JSON.stringify({ ...JSON.parse(readFileSync(snap, 'utf8')), mergedNumbers: [1], features: { hub: { colour: 'red', key: 'fault:9', since: NOW } } }))
  run('page', '--save', '--out', join(dir, 'page.json'))
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos, words: { command: ['true'] } })))
  run('words')
  assert.deepEqual(Object.keys(JSON.parse(readFileSync(words, 'utf8'))), ['acme/app#1'])
  assert.deepEqual(JSON.parse(readFileSync(snap, 'utf8')).mergedNumbers, ['acme/app#1'])
  assert.equal(JSON.parse(readFileSync(snap, 'utf8')).features.hub.key, 'fault:acme/app#9')
})

test('p5: a lane shows the task of the pull request in its own repository', () => {
  const row = { name: 'voice-1', lane: null, word: 'running', working: true, lastAt: NOW, repo: TWO }
  const open = (number, title, repo) => ({ number, title, issues: [], failed: [], lanes: ['voice-1'], ...(repo && { repo }) })
  const m = model({ open: [open(3, 'feat: first side'), open(4, 'feat: second side', TWO)], lanes: [{ ...row, pr: null }] }, two())
  assert.equal(feat(m, 'voice').lanes[0].doing, 'Second side')
})

test('p6: the newest change comes first whatever the order of repos', () => {
  const dir = temp()
  const env = ghOnPath(dir, `const argv = process.argv.slice(2)
const repo = argv[argv.indexOf('-R') + 1]
process.stdout.write(argv.includes('merged') ? JSON.stringify([{ number: 1, title: 'feat: x', mergedAt: repo === 'acme/two' ? '${ago(1)}' : '${ago(9)}' }]) : '[]')`)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos, versions: undefined, checks: undefined })))
  execFileSync(process.execPath, [script('./collect.mjs'), '--config', join(dir, 'config.json'), '--home', dir, '--out', join(dir, 'facts.json'), '--no-fetch'], { env, stdio: 'pipe' })
  assert.deepEqual(JSON.parse(readFileSync(join(dir, 'facts.json'), 'utf8')).merged.map((p) => p.repo), [TWO, undefined])
})

test('p7: a lane is tied to the one pull request entry of its number, and to none when that is not certain', () => {
  const row = { host: 'cloud-1', state: 'running', health: { word: 'running' }, updatedAt: NOW, pr: 5 }
  const entry = (repo, driver) => ({ repo, number: 5, driver })
  const of = (workers, prs, list = repos) => {
    const made = facts()
    const lanes = ledgerLanes({ workers, prs }, made, Date.parse(NOW), list)
    return { lanes, repo: made.lanes.map((l) => l.repo) }
  }
  assert.deepEqual(of({ 'w-a': row }, { a: entry('acme/two', 'w-z') }).repo, [TWO])
  const unsure = of({ 'w-a': row }, { a: entry('acme/two', 'w-y'), b: entry('acme/app', 'w-z') })
  assert.deepEqual([unsure.repo, unsure.lanes.size], [[null], 0])
  const shared = [{ slug: 'acme/tool' }, { slug: 'other/tool' }]
  assert.deepEqual(of({ 'w-a': row }, { a: entry('tool', 'w-a') }, shared).repo, [null])
})

test('p8: a question for the owner does not land on the feature that names the first repository', () => {
  const c = config({ repos })
  c.features = c.features.map((f) => (f.id === 'voice' ? { ...f, repos: [FIRST] } : f))
  const m = model({ needs: [{ id: 'q', text: 'Which colour?', since: ago(1), issues: [] }] }, c)
  assert.notEqual(m.needs[0].feature, 'voice')
})

test('p9: repository names are compared and stored in lower case', () => {
  const dir = temp()
  const env = ghOnPath(dir, `process.stdout.write(process.argv.includes('merged') ? JSON.stringify([{ number: 1, title: 'feat: x', mergedAt: '${NOW}' }]) : '[]')`)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos: [repos[0], { slug: 'Acme/Two' }], versions: undefined, checks: undefined })))
  execFileSync(process.execPath, [script('./collect.mjs'), '--config', join(dir, 'config.json'), '--home', dir, '--out', join(dir, 'facts.json'), '--no-fetch'], { env, stdio: 'pipe' })
  assert.ok(JSON.parse(readFileSync(join(dir, 'facts.json'), 'utf8')).merged.some((p) => p.repo === TWO))
  assert.equal(keyOf({ number: 3 }, 'x/y'), 'x/y#3')
  const c = config({ repos: [{ slug: 'Acme/App' }, { slug: 'Acme/Two' }], faults: { labels: ['live-fault'], amber: ['ACME/Two#10'] } })
  c.features = c.features.map((f) => (f.id === 'voice' ? { ...f, repos: ['Acme/Two'] } : f))
  const m = model({ merged: [pr(1, 'feat(hub): a')], issues: [{ repo: TWO, number: 10, title: 'Crash', labels: ['live-fault'], createdAt: ago(2) }] }, c)
  assert.equal(feat(m, 'voice').colour, 'amber')
  assert.deepEqual(m.snapshot.mergedNumbers, ['acme/app#1'])
})

test('p10: two tracks with one id are refused', () => {
  const track = { id: 'web', repo: FIRST }
  assert.match(repoProblem({ repos, versions: { tracks: [track, { ...track, repo: TWO }] } }), /track web/)
})

test('p11: two repositories of one name are written with their owner', () => {
  const c = config({ repos: [{ slug: 'acme/tool' }, { slug: 'other/tool' }], versions: undefined })
  const m = model({ merged: [{ ...pr(2, 'feat(hub): b'), repo: 'other/tool' }] }, c)
  assert.match(page(m, c), /\(other\/tool#2\)/)
})

test('p12: required_checks of an entry replaces checks.required for that repository', () => {
  const c = two()
  c.repos = [repos[0], { ...repos[1], required_checks: ['lint'] }]
  const red = (name) => feat(model({ repoMain: [{ repo: TWO, failed: [name] }] }, c), 'voice').colour
  assert.deepEqual([red('lint'), red('build') === 'red'], ['red', false])
})

test('p12: a failed versions read of the second repository only makes only its changes unsure', () => {
  const tracks = [{ id: 'desktop', name: 'Desktop', repo: FIRST }, { id: 'service', name: 'Service', repo: TWO }]
  const c = two('voice', { versions: { tracks } })
  const sources = { github: ok, ledger: ok, versions: ok, 'versions acme/two': { ok: false, at: NOW } }
  const m = model({ sources, merged: [pr(1, 'feat(hub): a'), inTwo(2, 'feat: b')], versions: [ver('desktop', '1.0.0', [1])] }, c)
  assert.equal(feat(m, 'voice').colour, 'amber')
  assert.equal(feat(m, 'hub').colour, 'green')
  assert.equal(m.finished.uncertain.length, 1)
})

test('p12: an issue of another repository that a change closes is not one of its own', () => {
  const dir = temp()
  const env = ghOnPath(dir, `const argv = process.argv.slice(2)
const repo = argv[argv.indexOf('-R') + 1]
const ref = (n, of) => ({ number: n, url: 'https://github.com/' + of + '/issues/' + n })
process.stdout.write(argv.includes('merged') ? JSON.stringify([{ number: 1, title: 'feat: x', mergedAt: '${NOW}', closingIssuesReferences: [ref(10, 'acme/app'), ref(11, repo)] }]) : '[]')`)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos, versions: undefined, checks: undefined })))
  execFileSync(process.execPath, [script('./collect.mjs'), '--config', join(dir, 'config.json'), '--home', dir, '--out', join(dir, 'facts.json'), '--no-fetch'], { env, stdio: 'pipe' })
  const got = JSON.parse(readFileSync(join(dir, 'facts.json'), 'utf8')).merged
  assert.deepEqual(got.find((p) => p.repo === TWO).issues, [11])
})

// ---- the four faults of the second review (f1 to f4) ----

/** A project of two repositories on disk, with one page saved, and what the runs need. */
const project = (over = {}) => {
  const dir = temp()
  writeFileSync(join(dir, 'cli.sh'), `#!/usr/bin/env bash\necho '{"ok":true,"result":{}}'\n`)
  chmodSync(join(dir, 'cli.sh'), 0o755)
  const env = { ...ghOnPath(dir, `process.stdout.write('{}')`), CM_STATUS_CLI: join(dir, 'cli.sh') }
  const put = (cfg) => writeFileSync(join(dir, 'config.json'), JSON.stringify(cfg))
  put(config({ repos, ...over }))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString(), merged: [pr(1, 'feat(hub): a'), pr(2, 'feat(hub): b')] })))
  const run = (...args) => execFileSync(process.execPath, [script('./run.mjs'), ...args, '--config', join(dir, 'config.json'), '--home', dir, '--facts', join(dir, 'facts.json')], { encoding: 'utf8', stdio: 'pipe', env })
  run('page', '--save', '--out', join(dir, 'page.json'))
  const status = join(dir, 'status')
  const hash = readdirSync(status).find((f) => f.startsWith('snapshots-')).slice('snapshots-'.length)
  const words = join(status, `words-${hash}.json`)
  const snaps = join(status, `snapshots-${hash}`)
  const first = join(snaps, '2000-01-01T000000Z.json')
  writeFileSync(first, readFileSync(join(snaps, readdirSync(snaps)[0]), 'utf8'))
  const old = { ...JSON.parse(readFileSync(first, 'utf8')), mergedNumbers: [1] }
  writeFileSync(first, JSON.stringify(old))
  writeFileSync(words, JSON.stringify({ 1: { sentence: 'Stored before', feature: null } }))
  return { dir, put, run, status, words, first }
}

test('f1: chat and a page write neither the words file nor, unless they save, an old snapshot', () => {
  const p = project()
  const held = [readFileSync(p.words, 'utf8'), readFileSync(p.first, 'utf8')]
  assert.match(p.run('chat'), /Acme status/)
  p.run('page', '--out', join(p.dir, 'page.json'))
  assert.deepEqual([readFileSync(p.words, 'utf8'), readFileSync(p.first, 'utf8')], held)
  p.run('page', '--save', '--out', join(p.dir, 'page.json'))
  assert.equal(readFileSync(p.words, 'utf8'), held[0])
  assert.deepEqual(JSON.parse(readFileSync(p.first, 'utf8')).mergedNumbers, ['acme/app#1'])
})

test('f1: words reads the file again right before it writes, so a sentence stored meanwhile stays', () => {
  const p = project()
  const model = join(p.dir, 'model.mjs')
  // while the model answers, another words run stores a sentence
  writeFileSync(model, `import { writeFileSync } from 'node:fs'
process.stdin.resume()
writeFileSync(${JSON.stringify(p.words)}, JSON.stringify({ 1: { sentence: 'Stored before', feature: null }, 'acme/two#9': { sentence: 'Stored meanwhile', feature: null } }))
process.stdout.write(JSON.stringify([{ number: 2, sentence: 'New one', try: null, feature: null }]))`)
  p.put(config({ repos, words: { command: [process.execPath, model] } }))
  p.run('words')
  assert.deepEqual(Object.keys(JSON.parse(readFileSync(p.words, 'utf8'))).sort(), ['acme/app#1', 'acme/app#2', 'acme/two#9'])
  assert.deepEqual(readdirSync(p.status).filter((f) => f.endsWith('.tmp')), [])
})

const serviceTracks = [{ id: 'desktop', name: 'Desktop', repo: FIRST }, { id: 'service', name: 'Service', repo: TWO }]

test('f2: a repository whose versions were not read yet is compared with the last 24 hours for them', () => {
  const c = two('voice', { versions: { tracks: serviceTracks } })
  const prev = { at: ago(3), read: [FIRST], versionsRead: [FIRST], mergedNumbers: [], versions: [], needIds: [], features: {} }
  const sources = { github: ok, ledger: ok, versions: ok, 'versions acme/two': { ok: false, at: NOW } }
  const first = model({ sources }, c, { prev })
  const got = model({ versions: [{ repo: TWO, ...ver('service', '1.0.0', []) }, { repo: TWO, ...ver('service', '2.0.0', [], 2) }] }, c, { prev: first.snapshot })
  const news = JSON.stringify(got.news)
  assert.doesNotMatch(news, /Service 1\.0\.0 is published/)
  assert.match(news, /Service 2\.0\.0 is published/)
})

test('f3: a snapshot with no list of repositories takes them from its keys, whatever is first now', () => {
  const c = config({ repos: [repos[1], repos[0]], versions: undefined })
  const prev = { at: ago(2), mergedNumbers: ['acme/app#1'], versions: [], needIds: [], features: {} }
  const m = model({ merged: [pr(1, 'feat: of the new first one'), { ...pr(1, 'feat: seen before'), repo: FIRST }] }, c, { prev })
  assert.doesNotMatch(JSON.stringify(m.news), /new change/)
})

test('f4: a release note of the second repository is written with its repository', () => {
  const c = two('voice', { versions: { tracks: serviceTracks, notes_issue: { repo: TWO } } })
  const note = (number) => ({ version: '1.2.0', number, url: 'https://example.com/' + number })
  const m = model({ merged: [inTwo(2, 'feat(voice): b')], versions: [{ repo: TWO, ...ver('service', '1.2.0', [2]) }], notes: [note(40), note(41)] }, c)
  const text = page(m, c)
  assert.match(text, /in issue two#40/)
  assert.match(text, /two#40, two#41/)
})

test('f5: a version the earlier snapshot holds is never news, also when its repository was not read then', () => {
  const c = two('voice', { versions: { tracks: serviceTracks } })
  const prev = { at: ago(13), read: [FIRST, TWO], versionsRead: [], mergedNumbers: [], versions: ['service:2.0.0'], needIds: [], features: {} }
  const m = model({ versions: [{ repo: TWO, ...ver('service', '2.0.0', [], 16) }] }, c, { prev })
  assert.doesNotMatch(JSON.stringify(m.news), /Service 2\.0\.0/)
})
