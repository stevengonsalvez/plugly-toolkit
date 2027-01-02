// Several repositories (#505). Run: node --test .agents/skills/concertmaster/scripts/status/
// Two made-up repositories: acme/app (the first one) and acme/two.
import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, chmodSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, delimiter } from 'node:path'
import { repoProblem } from './config-check.mjs'
import { keyOf, refOf, storedKey } from './keys.mjs'
import { renderPage, renderChat } from './page.mjs'
import { featureOf } from './titles.mjs'
import { NOW, ago, config, pr, ver, model, feat } from './test-kit.mjs'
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
  assert.match(renderChat(m, c), /two#1/)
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
  const news = m.news.map((n) => n.text).join(' ')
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
