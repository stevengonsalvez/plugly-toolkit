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
  assert.match(news, /1 new change merged/)
  assert.match(news, /two#1/)
  assert.doesNotMatch(news, /\(#1\)/)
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
    prs: { 'two#5': { repo: 'Acme/Two', number: 5, driver: 'w-b' } }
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
