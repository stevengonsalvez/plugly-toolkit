// oxlint-disable max-lines -- one file of cases over one pure step and one page writer, on made-up data.
// Tests of the pure step and the page writer. Run: node --test .agents/skills/concertmaster/scripts/status/status.test.mjs
// Names here are made up (work-mac, cloud-1, Acme): a test never carries a real computer or project name.
import test from 'node:test'
import assert from 'node:assert/strict'
import {
  buildModel,
  cleanTitle,
  parseTitle,
  featureOf,
  versionOf,
  globToRe,
  cmpVersion
} from './model.mjs'
import { renderPage, renderChat, renderExplain } from './page.mjs'
import {
  readFileSync,
  writeFileSync,
  mkdtempSync,
  chmodSync,
  existsSync,
  readdirSync
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync, spawnSync } from 'node:child_process'
import { readPublished } from './publish.mjs'
import {
  changesIn,
  numbersIn,
  titleKey,
  plain,
  safeText,
  ownerWords,
  itemIdOf
} from './collect.mjs'

const NOW = '2027-01-10T12:00:00Z'
const ago = (h) => new Date(Date.parse(NOW) - h * 3600000).toISOString().replace(/\.\d+Z$/, 'Z')

const config = (over = {}) => ({
  project: { name: 'Acme', interval_minutes: 15, item_scope: 'github:acme/app' },
  versions: {
    tracks: [
      { id: 'desktop', name: 'Desktop' },
      { id: 'phone', name: 'Phone' }
    ]
  },
  checks: { required: ['build'], feature: 'apps' },
  faults: { labels: ['live-fault'] },
  technical: { types: ['chore', 'test'], scopes: ['ci'] },
  limits: { list: 10, versions_open: 3, blocks_per_section: 60, bytes: 46000 },
  features: [
    {
      id: 'apps',
      name: 'The apps',
      sentence: 'Desktop and phone.',
      issues: [10],
      scopes: ['app'],
      lanes: ['app-*'],
      blockers: ['build-farm']
    },
    {
      id: 'voice',
      name: 'Voice',
      sentence: 'Talking to it.',
      issues: [],
      scopes: ['voice'],
      lanes: ['voice-*'],
      blockers: ['build-farm']
    },
    {
      id: 'hub',
      name: 'Hub',
      sentence: 'The shared server.',
      issues: [20],
      scopes: ['hub'],
      words: ['hub server'],
      lanes: [],
      blockers: []
    },
    {
      id: 'app',
      name: 'The app itself',
      sentence: 'The rest.',
      fallback: true,
      issues: [30],
      scopes: ['mobile', 'chat'],
      lanes: [],
      blockers: []
    }
  ],
  ...over
})
const facts = (over = {}) => ({
  at: NOW,
  sources: { github: { ok: true, at: NOW }, ledger: { ok: true, at: NOW } },
  merged: [],
  open: [],
  issues: [],
  versions: [],
  cuts: [],
  notes: [],
  lanes: [],
  blockers: [],
  needs: [],
  hosts: [],
  main: null,
  ...over
})
const pr = (number, title, extra = {}) => ({
  number,
  title,
  mergedAt: ago(48),
  issues: [],
  lane: null,
  ...extra
})
const ver = (track, version, prs, h = 100) => ({ track, version, publishedAt: ago(h), prs })
const lane = (name, word, extra = {}) => ({
  name,
  lane: null,
  host: 'cloud-1',
  word,
  task: '',
  meaning: '',
  lastAt: ago(0.1),
  working: word === 'running',
  ...extra
})
const model = (f, c = config(), extra = {}) =>
  buildModel({ facts: facts(f), config: c, now: NOW, ...extra })
const feat = (m, id) => m.byId[id]

// ---------- colours ----------

test('green: every change of the feature is in a published version and nothing is open', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk')],
    versions: [ver('desktop', '1.0.0', [1])]
  })
  assert.equal(feat(m, 'voice').colour, 'green')
})

test('a merged change is never green: not in any published version means blue', () => {
  const m = model({ merged: [pr(1, 'feat(voice): talk')], versions: [ver('desktop', '1.0.0', [])] })
  assert.equal(feat(m, 'voice').colour, 'blue')
  assert.match(feat(m, 'voice').reason, /merged, not published/)
})

test('a cut version that is not published is still blue, never green', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk')],
    cuts: [{ track: 'desktop', version: '1.1.0', branch: 'release/1.1.0', prs: [1] }]
  })
  assert.equal(feat(m, 'voice').colour, 'blue')
  assert.equal(m.finished.cuts[0].version, '1.1.0')
  assert.equal(m.finished.noCut.length, 0)
})

test('a project without versions: a merge counts as shipped only when the config says merging ships', () => {
  const c = config()
  delete c.versions
  c.project.merge_ships = true
  const m = model({ merged: [pr(1, 'feat(voice): talk')] }, c)
  assert.equal(feat(m, 'voice').colour, 'green')
  assert.equal(m.hasVersions, false)
  const c2 = config()
  delete c2.versions
  assert.equal(
    feat(model({ merged: [pr(1, 'feat(voice): talk')] }, c2), 'voice').colour,
    'blue',
    'without the setting a merge is not evidence of release'
  )
  const page = renderPage(m, c).doc
  assert.ok(page.surface.sections.find((s) => s.id === 'finished'))
})

test('blue: an open change, or an agent working', () => {
  assert.equal(
    feat(model({ open: [{ number: 5, title: 'feat(voice): x', issues: [], failed: [] }] }), 'voice')
      .colour,
    'blue'
  )
  assert.equal(feat(model({ lanes: [lane('voice-1', 'running')] }), 'voice').colour, 'blue')
})

test('grey: asleep, nothing assigned', () => {
  const m = model({ lanes: [lane('voice-1', 'asleep')] })
  assert.equal(feat(m, 'voice').colour, 'grey')
  assert.equal(feat(m, 'voice').sleeping, 1)
})

test('red: a required check failed on an open change; a check that is not required does not count', () => {
  const open = (failed) => [{ number: 5, title: 'feat(app): x', issues: [], failed }]
  assert.equal(feat(model({ open: open(['build']) }), 'apps').colour, 'red')
  assert.equal(feat(model({ open: open(['lint']) }), 'apps').colour, 'blue')
})

test('red: a required check failed on the main branch turns the configured feature red', () => {
  assert.equal(feat(model({ main: { failed: ['build'] } }), 'apps').colour, 'red')
  assert.equal(feat(model({ main: { failed: ['lint'] } }), 'apps').colour, 'grey')
})

test('red: an open blocker, shown on every feature it holds, and drawn when it holds two', () => {
  const m = model({ blockers: [{ id: 'build-farm', what: 'no build machine', since: ago(5) }] })
  assert.equal(feat(m, 'apps').colour, 'red')
  assert.equal(feat(m, 'voice').colour, 'red')
  assert.equal(m.holdups.length, 1)
  const fig = renderPage(m, config())
    .doc.surface.sections.find((s) => s.id === 'finished')
    .blocks.find((b) => b.id === 'holdups')
  assert.ok(fig, 'the what-holds-up-what drawing is on the page')
  const one = model({ blockers: [{ id: 'other', what: 'x' }] })
  assert.equal(one.holdups.length, 0)
  assert.equal(
    one.features.some((f) => f.colour === 'red'),
    false,
    'a blocker no feature names colours nothing'
  )
  const none = renderPage(
    model(
      { blockers: [{ id: 'hub-thing', what: 'x' }] },
      config({
        features: config().features.map((f) => (f.id === 'hub' ? { ...f, blockers: ['hub-*'] } : f))
      })
    ),
    config()
  ).doc
  assert.equal(
    none.surface.sections.find((s) => s.id === 'finished').blocks.find((b) => b.id === 'holdups'),
    undefined,
    'one blocker holding one feature draws nothing'
  )
})

test('red: a live fault (an issue with the fault label) in a feature', () => {
  const m = model({
    issues: [
      { number: 20, title: 'Hub is down for everyone', labels: ['live-fault'], createdAt: ago(3) }
    ]
  })
  assert.equal(feat(m, 'hub').colour, 'red')
  assert.match(feat(m, 'hub').reason, /Live fault/)
  assert.equal(
    feat(model({ issues: [{ number: 20, title: 'x', labels: ['bug'], createdAt: ago(3) }] }), 'hub')
      .colour,
    'blue'
  )
})

test('red: an agent with work and no sign of life for two intervals; a quiet one without work is not red', () => {
  const dead = lane('app-1', 'stopped', { lastAt: ago(1), working: true })
  assert.equal(feat(model({ lanes: [dead] }), 'apps').colour, 'red')
  assert.notEqual(feat(model({ lanes: [{ ...dead, working: false }] }), 'apps').colour, 'red')
  assert.notEqual(feat(model({ lanes: [{ ...dead, lastAt: ago(0.1) }] }), 'apps').colour, 'red')
})

test('amber: waits for the owner', () => {
  const m = model({
    needs: [{ id: 'q1', kind: 'ask', text: 'Which logo?', since: ago(30), lane: 'voice-1' }]
  })
  assert.equal(feat(m, 'voice').colour, 'amber')
  assert.equal(m.needs[0].waitingMinutes, 30 * 60)
})

test('amber: facts missing or older than two intervals', () => {
  const failed = model({
    sources: { github: { ok: false, at: NOW, error: 'timeout' }, ledger: { ok: true, at: NOW } }
  })
  assert.equal(feat(failed, 'voice').colour, 'amber')
  assert.match(feat(failed, 'voice').reason, /GitHub/)
  const old = model({
    sources: { github: { ok: true, at: NOW }, ledger: { ok: true, at: ago(1) } }
  })
  assert.equal(feat(old, 'voice').colour, 'amber')
  assert.equal(old.stale[0].name, 'ledger')
})

test('amber: work assigned and every agent of it idle', () => {
  const open = [{ number: 5, title: 'feat(voice): x', issues: [], failed: [] }]
  assert.equal(feat(model({ open, lanes: [lane('voice-1', 'idle')] }), 'voice').colour, 'amber')
  assert.equal(
    feat(model({ open, lanes: [lane('voice-1', 'idle'), lane('voice-2', 'running')] }), 'voice')
      .colour,
    'blue'
  )
})

test('Not sorted: a change that fits nowhere makes that row amber; a small technical one does not', () => {
  const m = model({ merged: [pr(1, 'feat(zzz): odd'), pr(2, 'chore(zzz): tidy')] })
  assert.equal(m.unsorted.colour, 'amber')
  assert.equal(m.unsorted.waiting.length, 1)
  const quiet = model({ merged: [pr(2, 'chore(zzz): tidy')] })
  assert.equal(
    quiet.features.find((f) => f.id === 'unsorted'),
    undefined,
    'nothing to sort, no row'
  )
})

test('the worst colour wins and the reason names how many more', () => {
  const m = model({
    open: [{ number: 5, title: 'feat(voice): x', issues: [], failed: [] }],
    needs: [{ id: 'q', kind: 'ask', text: 'Q', since: ago(2), lane: 'voice-1' }],
    blockers: [{ id: 'build-farm', what: 'no farm' }]
  })
  assert.equal(feat(m, 'voice').colour, 'red')
  assert.equal(
    feat(m, 'voice')
      .reasons.map((r) => r.colour)
      .join(),
    'red,amber,blue'
  )
})

test('an agent supplies facts, never a colour: a lane that calls itself green changes nothing', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk')],
    lanes: [lane('voice-1', 'idle', { task: 'cm:merge-ready all green', colour: 'green' })],
    versions: [ver('desktop', '1.0.0', [])]
  })
  assert.notEqual(feat(m, 'voice').colour, 'green')
})

test('how long it has been so: the time carries over while colour and reason stay, and restarts when they change', () => {
  const prev = {
    at: ago(5),
    features: { voice: { colour: 'amber', key: 'needs', since: ago(40) } },
    mergedNumbers: [],
    versions: [],
    needIds: []
  }
  const needs = [{ id: 'q', kind: 'ask', text: 'Q', since: ago(2), lane: 'voice-1' }]
  assert.equal(feat(model({ needs }, config(), { prev }), 'voice').since, ago(40))
  assert.equal(
    feat(model({ needs: [], lanes: [lane('voice-1', 'running')] }, config(), { prev }), 'voice')
      .since,
    NOW
  )
})

// ---------- which feature, which version ----------

test('which feature: the issue it closes, then the title scope, then the lane', () => {
  const fs = config().features
  assert.equal(
    featureOf({ title: 'feat(voice): x', issues: [10] }, fs),
    'apps',
    'the issue wins over the scope'
  )
  assert.equal(featureOf({ title: 'feat(voice): x', issues: [] }, fs), 'voice')
  assert.equal(
    featureOf({ title: 'fix: no scope', issues: [], lane: 'app-3' }, fs),
    'apps',
    'then the lane'
  )
  assert.equal(featureOf({ title: 'fix: nothing', issues: [], lane: 'zzz' }, fs), null)
  assert.equal(featureOf({ title: 'feat(a,voice): two scopes', issues: [] }, fs), 'voice')
})

test('version lookup by tag: the first published version that holds the change, per track', () => {
  const vs = [
    ver('desktop', '1.0.1', [1, 2], 50),
    ver('desktop', '1.0.0', [1], 100),
    ver('phone', '2.0.0', [1, 2, 3], 10)
  ]
  assert.deepEqual(versionOf(1, vs), { desktop: '1.0.0', phone: '2.0.0' })
  assert.deepEqual(versionOf(2, vs), { desktop: '1.0.1', phone: '2.0.0' })
  assert.deepEqual(versionOf(9, vs), { desktop: null, phone: null })
})

const rec = (h, subject, body = '') => `${h}\x1f${subject}\x1f${body}\x1e`

test('squash merges, merge commits and release branches: a change is found by number, by commit, or by the same title', () => {
  const log = [
    rec('aaa1', 'feat(voice): squashed change (#11)'),
    rec('aaa2', 'Merge pull request #12 from x/y'),
    rec('aaa3', 'fix(app): copied onto a release branch without a number'),
    rec('aaa4', 'chore: something else (#99)')
  ].join('\n')
  const merged = [
    { number: 11, title: 'feat(voice): squashed change (#11)', oid: 'zzz' },
    { number: 13, title: 'feat(x): merged with a merge commit', oid: 'aaa2' },
    {
      number: 14,
      title: 'fix(app): copied onto a release branch without a number (#14)',
      oid: 'bbb'
    },
    { number: 15, title: 'feat: not in the build', oid: 'ccc' }
  ]
  assert.deepEqual(
    changesIn(log, merged).sort((a, b) => a - b),
    [11, 12, 13, 14, 99]
  )
  assert.deepEqual(
    numbersIn('fix (#1) and (#2)'),
    [2],
    'only the number that ends the subject is carried'
  )
  assert.equal(titleKey('Fix It (#7)'), 'fix it')
})

test('two changes with one title are told apart by number: the shipped one does not credit the unpublished one', () => {
  const log = rec('a1', 'fix(app): Reconnect (#41)')
  const merged = [
    { number: 41, title: 'fix(app): Reconnect (#41)', oid: 'x' },
    { number: 42, title: 'fix(app): Reconnect (#42)', oid: 'y' }
  ]
  assert.deepEqual(changesIn(log, merged), [41])
})

test('a commit that only mentions a number does not ship that change', () => {
  const log = rec('a1', 'fix(app): follow up on (#42) and more (#50)')
  assert.deepEqual(changesIn(log, [{ number: 42, title: 'feat(x): other (#42)', oid: 'y' }]), [50])
})

test('a cherry-pick made with -x is found by the original commit named in its body', () => {
  const log = rec(
    'r1',
    'fix(app): edited subject, no number',
    '(cherry picked from commit abc1234def)'
  )
  assert.deepEqual(
    changesIn(log, [{ number: 7, title: 'fix(app): the original (#7)', oid: 'abc1234def567' }]),
    [7]
  )
})

test('a change in two tracks is listed once, under the first track, and names the other version', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk'), pr(2, 'feat(voice): phone only later')],
    versions: [ver('desktop', '1.0.0', [1], 10), ver('phone', '2.0.0', [1, 2], 9)]
  })
  assert.equal(m.finished.versions.length, 2)
  const d = m.finished.versions.find((v) => v.track === 'desktop')
  assert.equal(d.changes.length, 1)
  assert.deepEqual(d.changes[0].alsoIn, ['Phone 2.0.0'])
  assert.match(JSON.stringify(renderPage(m, config()).doc), /\(#1, also in Phone 2\.0\.0\)/)
  assert.equal(m.finished.versions.find((v) => v.track === 'phone').changes[0].number, 2)
})

test('words: a title cleaned of feat(...) and numbers when there is no sentence; the stored sentence when there is', () => {
  assert.equal(
    cleanTitle('feat(voice)!: talk to the app from the phone (#1234)'),
    'Talk to the app from the phone'
  )
  assert.equal(
    cleanTitle('fix(x): drop the stale copy of #55 in caches'),
    'Drop the stale copy of in caches'
  )
  assert.deepEqual(parseTitle('fix(a,b): c'), { type: 'fix', scopes: ['a', 'b'], subject: 'c' })
  const base = {
    merged: [pr(7, 'feat(voice): talk (#7)')],
    versions: [ver('desktop', '1.0.0', [7])]
  }
  assert.equal(model(base).finished.versions[0].changes[0].sentence, 'Talk')
  const m = model(base, config(), {
    words: { 7: { sentence: 'Talk to the app out loud', try: 'Press the microphone.' } }
  })
  const md = JSON.stringify(renderPage(m, config()).doc)
  assert.match(md, /Talk to the app out loud \(#7\) Try it: Press the microphone\./)
})

test('version order is numeric', () =>
  assert.ok(cmpVersion('1.0.9', '1.0.10') < 0 && cmpVersion('1.0.20', '1.0.3') > 0))
test('a glob matches a whole name, case free', () =>
  assert.ok(globToRe('app-*').test('APP-12') && !globToRe('app-*').test('my-app-1')))

// ---------- the page ----------

const many = (n, start = 100) =>
  Array.from({ length: n }, (_, i) =>
    pr(start + i, `feat(voice): change number ${i} ${'x'.repeat(60)}`)
  )

test('lists stop at ten with a total, and say how many more', () => {
  const m = model({
    merged: many(25),
    versions: [
      ver(
        'desktop',
        '1.0.0',
        many(25).map((c) => c.number)
      )
    ]
  })
  const text = JSON.stringify(renderPage(m, config()).doc)
  assert.match(text, /and 15 more in this feature/)
  assert.equal((text.match(/change number \d+/g) ?? []).length <= 10 + 5 + 5 + 3, true)
})

test('the page stays inside 48 KiB and 64 blocks per section however much is merged, older versions fold', () => {
  const merged = many(600)
  const versions = Array.from({ length: 40 }, (_, i) =>
    ver(
      'desktop',
      `1.0.${i}`,
      merged.slice(0, (i + 1) * 15).map((c) => c.number),
      400 - i * 5
    )
  )
  const m = model({
    merged,
    versions,
    needs: many(30).map((c) => ({
      id: `n${c.number}`,
      kind: 'ask',
      text: c.title,
      since: ago(c.number)
    }))
  })
  const { doc } = renderPage(m, config())
  assert.ok(Buffer.byteLength(JSON.stringify(doc)) <= 256 * 1024, 'the page is under 256 KiB')
  for (const s of doc.surface.sections) {
    assert.ok(Buffer.byteLength(JSON.stringify(s)) <= 48 * 1024, `${s.id} is under 48 KiB`)
  }
  for (const s of doc.surface.sections) {
    const n = (s.blocks ?? []).reduce(
      (k, b) => k + 1 + (b.items ?? []).reduce((j, i) => j + (i.blocks?.length ?? 0), 0),
      0
    )
    assert.ok(n <= 64, `${s.id} has ${n} blocks`)
    for (const b of s.blocks) {
      if (b.type === 'table') {
        for (const r of b.rows) {
          for (const c of r) {
            assert.ok(String(c).length <= 200, 'a cell is at most 200 characters')
          }
        }
      }
    }
  }
  const fin = doc.surface.sections
    .find((s) => s.id === 'finished')
    .blocks.find((b) => b.type === 'accordion')
  assert.ok(
    fin.items.some((i) => i.id === 'older'),
    'older versions are folded into one line each'
  )
  const needs = doc.surface.sections.find((s) => s.id === 'needs').blocks[0]
  assert.equal(needs.rows.length, 10, 'needs-you stops at ten')
})

test('needs you comes first, oldest first; then news, features, finished work, where it runs', () => {
  const m = model({
    needs: [
      { id: 'b', kind: 'ask', text: 'newer', since: ago(1) },
      { id: 'a', kind: 'ask', text: 'older', since: ago(9) }
    ]
  })
  const { doc } = renderPage(m, config())
  assert.deepEqual(
    doc.surface.sections.map((s) => s.id),
    ['needs', 'news', 'features', 'finished', 'runs']
  )
  assert.equal(doc.surface.sections[0].blocks[0].rows[0][0], 'older')
})

test('a change is its words first, then its number; no codes and no legend words on the page', () => {
  const m = model({
    merged: [pr(7, 'feat(voice): Talk to it (#7)')],
    versions: [ver('desktop', '1.0.0', [7])]
  })
  const text = JSON.stringify(renderPage(m, config()).doc)
  assert.match(text, /Talk to it \(#7\)/)
  assert.doesNotMatch(text, /feat\(|\u2014/)
})

test('new since you looked: compared with the last snapshot; the first page looks back 24 hours', () => {
  const first = model({ merged: [pr(1, 'feat(voice): a')] })
  assert.equal(
    first.news[0].kind,
    'quiet',
    'the first page looks back 24 hours and there is nothing that new'
  )
  const prev = { at: ago(5), features: {}, mergedNumbers: [1], versions: [], needIds: [] }
  const m = model(
    {
      merged: [pr(1, 'feat(voice): a'), pr(2, 'feat(voice): b')],
      versions: [ver('desktop', '1.0.0', [1, 2])],
      needs: [{ id: 'q', kind: 'ask', text: 'A new question', since: ago(1) }]
    },
    config(),
    { prev }
  )
  assert.ok(m.news.some((n) => /1 new change merged/.test(n.text)))
  assert.ok(m.news.some((n) => /Desktop 1.0.0 is published/.test(n.text)))
  assert.ok(m.news.some((n) => /A new question/.test(n.text)))
  assert.equal(
    model({ merged: [pr(1, 'feat(voice): a')] }, config(), { prev }).news[0].kind,
    'quiet'
  )
})

test('where it runs: the version each computer reports; the phone says unknown when nothing reports it', () => {
  const m = model({
    versions: [ver('desktop', '1.0.0', []), ver('phone', '2.0.0', [])],
    hosts: [
      { name: 'work-mac', version: '1.0.0', ok: true, at: ago(0.1) },
      { name: 'cloud-2', version: null, ok: false, at: ago(0.1) }
    ]
  })
  const runs = renderPage(m, config()).doc.surface.sections.find((s) => s.id === 'runs')
  assert.deepEqual(
    runs.blocks[0].rows.map((r) => r[1]),
    ['1.0.0', 'unknown']
  )
  assert.match(JSON.stringify(runs), /unknown: nothing reports it/)
})

test('chat form: needs you, news, one line per feature', () => {
  const m = model({
    needs: [{ id: 'q', kind: 'ask', text: 'Which logo?', since: ago(3) }],
    merged: [pr(1, 'feat(voice): a')]
  })
  const t = renderChat(m, config())
  assert.match(t, /NEEDS YOU \(1\)\n- Which logo\? \(waiting 3 h\)/)
  assert.match(t, /NEW SINCE YOU LOOKED/)
  for (const f of m.features) {
    assert.ok(t.includes(f.name))
  }
})

test('explain: a page of its own with what it is, where it stands, how to use it, what is open', () => {
  const m = model(
    { merged: [pr(1, 'feat(voice): a (#1)')], versions: [ver('desktop', '1.0.0', [1])] },
    config(),
    { words: { 1: { sentence: 'Talk out loud', try: 'Press the microphone' } } }
  )
  const doc = renderExplain(m, 'voice', config())
  assert.deepEqual(
    doc.surface.sections.map((s) => s.id),
    ['what', 'stands', 'use', 'open']
  )
  assert.match(JSON.stringify(doc), /Press the microphone/)
  assert.throws(() => renderExplain(m, 'nope', config()), /no feature/)
})

test('blocks follow the rich item rules: text and accordion carry no id, a table has a title', () => {
  const doc = renderPage(
    model({ merged: many(3), needs: [{ id: 'q', kind: 'ask', text: 'Q', since: ago(1) }] }),
    config()
  ).doc
  const walk = (b) => {
    if (['text', 'accordion'].includes(b.type)) {
      assert.equal(b.id, undefined)
    }
    if (b.type === 'table') {
      assert.ok(b.title)
    }
    ;(b.items ?? []).forEach((i) => i.blocks.forEach(walk))
  }
  doc.surface.sections.forEach((s) => s.blocks.forEach(walk))
})

test('a text block never passes 8 KiB: a long group is split between paragraphs', () => {
  const features = Array.from({ length: 10 }, (_, i) => ({
    id: `f${i}`,
    name: `Feature ${i}`,
    sentence: 's',
    issues: [],
    scopes: [`s${i}`],
    lanes: [],
    blockers: []
  }))
  const merged = features.flatMap((f, i) =>
    Array.from({ length: 10 }, (_, j) =>
      pr(1000 + i * 100 + j, `feat(s${i}): ${'long words '.repeat(14)} ${j}`)
    )
  )
  const m = model(
    {
      merged,
      cuts: [{ track: 'desktop', version: '2.0.0', branch: 'r', prs: merged.map((c) => c.number) }]
    },
    config({ features })
  )
  const { doc } = renderPage(m, config({ features }))
  const texts = []
  const walk = (b) => {
    if (b.type === 'text') {
      texts.push(b.markdown)
    }
    ;(b.items ?? []).forEach((i) => i.blocks.forEach(walk))
  }
  doc.surface.sections.forEach((s) => s.blocks.forEach(walk))
  assert.ok(
    texts.every((t) => t.length <= 8192),
    'every text block fits 8 KiB'
  )
  assert.ok(
    texts.some((t) => t.includes('Feature 9')),
    'and nothing is dropped by the split'
  )
})

test('the first page knows nothing of how long a feature has been so; the next one starts counting from its snapshot', () => {
  const m = model({ merged: [pr(1, 'feat(voice): a')] })
  assert.equal(feat(m, 'voice').since, null)
  assert.match(renderChat(m, config()), /Voice: /.test ? /Voice/ : /Voice/)
  assert.equal(m.snapshot.features.voice.since, NOW)
  const m2 = model({ merged: [pr(1, 'feat(voice): a')] }, config(), {
    prev: { ...m.snapshot, at: ago(5) }
  })
  assert.equal(feat(m2, 'voice').since, NOW)
})

test("an agent's words for the owner carry no process ids and no internal tags", () => {
  assert.equal(
    plain('two copies are running here (pids 12, 34): pick one'),
    'two copies are running here: pick one'
  )
  assert.equal(plain('it asks: cm:blocked billing. cm:risk disk'), 'it asks: billing. disk')
})

test('the app itself takes what no feature claims, last: an issue, a title word or an agent of another feature wins over its scope', () => {
  const fs = config().features
  assert.equal(featureOf({ title: 'feat(mobile): plain phone change', issues: [] }, fs), 'app')
  assert.equal(
    featureOf({ title: 'feat(mobile): Hub server sign-in on the phone', issues: [] }, fs),
    'hub',
    'a word of the title first'
  )
  assert.equal(
    featureOf({ title: 'feat(mobile): phone thing', issues: [10] }, fs),
    'apps',
    'the issue first'
  )
  assert.equal(
    featureOf({ title: 'feat(mobile): phone thing', issues: [], lane: 'voice-2' }, fs),
    'voice',
    'an agent of another feature'
  )
  assert.equal(featureOf({ title: 'no scope at all', issues: [] }, fs), null)
})

test('a change with no scope takes the feature the model guessed, marked as guessed', () => {
  const m = model({ merged: [pr(1, 'fix: no scope here'), pr(2, 'fix: nor here')] }, config(), {
    words: {
      1: { sentence: 'Fixes a thing', feature: 'voice' },
      2: { sentence: 'Other', feature: 'nonsense' }
    }
  })
  assert.equal(m.byId.voice.waiting[0].guessed, true)
  assert.equal(m.unsorted.waiting.length, 1, 'an unknown guess is ignored')
  assert.match(
    JSON.stringify(renderPage(m, config()).doc),
    /Fixes a thing \(placed by a guess\) \(#1\)/
  )
})

test('a known fault listed as amber is amber, any other live fault is red', () => {
  const issues = [
    { number: 30, title: 'A disk is nearly full', labels: ['live-fault'], createdAt: ago(900) }
  ]
  assert.equal(
    feat(model({ issues }, config({ faults: { labels: ['live-fault'], amber: [30] } })), 'app')
      .colour,
    'amber'
  )
  assert.equal(feat(model({ issues }), 'app').colour, 'red')
})

test('a version that is skipped for good: its changes count for the next cut that holds them, in one block', () => {
  const merged = [pr(1, 'feat(voice): a'), pr(2, 'feat(voice): b')]
  const cuts = [
    { track: 'desktop', version: '1.0.19', branch: 'r19', prs: [1] },
    { track: 'desktop', version: '1.0.20', branch: 'r20', prs: [1, 2] }
  ]
  const m = model(
    { merged, cuts },
    config({ versions: { tracks: [{ id: 'desktop', name: 'Desktop' }], skipped: ['1.0.19'] } })
  )
  assert.deepEqual(
    m.finished.cuts.map((k) => k.version),
    ['1.0.20']
  )
  assert.equal(m.finished.cuts[0].changes.length, 2)
})

test('an agent the ledger knows but the health check does not find alive sets no colour and is named', () => {
  const m = model({
    lanes: [
      lane('voice-1', 'stuck', { working: true, lastAt: ago(900), dead: true }),
      lane('voice-2', 'idle')
    ]
  })
  assert.equal(feat(m, 'voice').lanes.length, 1)
  assert.notEqual(feat(m, 'voice').colour, 'red')
  assert.deepEqual(m.dead, ['voice-1'])
})

test('an agent working right now is blue even when its feature has shipped work and nothing is open', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): a')],
    versions: [ver('desktop', '1.0.0', [1])],
    lanes: [lane('voice-1', 'stuck', { working: true })]
  })
  assert.equal(feat(m, 'voice').colour, 'blue')
})

test('required-check data that cannot be read turns the checks feature amber, not green', () => {
  const m = model({
    merged: [pr(1, 'feat(app): a')],
    versions: [ver('desktop', '1.0.0', [1])],
    sources: {
      github: { ok: true, at: NOW },
      ledger: { ok: true, at: NOW },
      checks: { ok: false, at: NOW, error: 'x' }
    }
  })
  assert.equal(feat(m, 'apps').colour, 'amber')
})

test('the first page compares with the last 24 hours; "for how long" stays empty', () => {
  const m = model({
    merged: [
      pr(1, 'feat(voice): old', { mergedAt: ago(60) }),
      pr(2, 'feat(voice): fresh', { mergedAt: ago(3) })
    ],
    versions: [ver('desktop', '1.0.0', [2], 2)]
  })
  assert.match(m.news[0].text, /1 new change merged/)
  assert.ok(m.news.some((n) => /Desktop 1.0.0 is published/.test(n.text)))
  const page = JSON.stringify(renderPage(m, config()).doc)
  assert.match(page, /last 24 hours/)
  assert.doesNotMatch(page, /first page/)
  assert.equal(
    renderPage(m, config()).doc.surface.sections.find((s) => s.id === 'features').blocks[0]
      .rows[0][3],
    ''
  )
})

test('a sleeping agent count reads "2 asleep"; no line about open problems on computers', () => {
  const m = model({
    lanes: [lane('voice-1', 'running'), lane('voice-2', 'asleep'), lane('voice-3', 'asleep')],
    blockers: [{ id: 'unrelated', what: 'a note', since: ago(1) }]
  })
  const text = JSON.stringify(renderPage(m, config()).doc)
  assert.match(text, /and 2 asleep/)
  assert.doesNotMatch(text, /asleeps|Open problems/)
})

test('needs you shows a rich item by its start, and the waiting time', () => {
  const m = model({
    needs: [
      {
        id: 'n',
        kind: 'ledger',
        text: 'Read step 1',
        since: ago(2),
        item: '7a86726d-fe84-4a32-81b1-9ebc25d34c40'
      }
    ]
  })
  assert.equal(
    renderPage(m, config()).doc.surface.sections[0].blocks[0].rows[0][2],
    'the rich item 7a86726d'
  )
})

test('text that looks like a credential is withheld; an agent task is words, never a comment line', () => {
  assert.match(
    safeText('use token ghp_abcdefghijklmnopqrstuvwxyz0123456789 now'),
    /\(withheld\) now/
  )
  assert.match(
    safeText('use (ghp_abcdefghijklmnopqrstuvwxyz0123456789) now'),
    /\(\(withheld\)\)/,
    'inside brackets too'
  )
  assert.equal(safeText('Bearer abc.def.ghi'), 'Bearer (withheld)')
  assert.equal(safeText('Sign in to the tab'), 'Sign in to the tab')
  assert.equal(ownerWords('cm:aws-build done freed=4'), '')
  assert.equal(ownerWords('adopted at first boot'), '')
  assert.equal(
    ownerWords('cm:waiting release cut 1.0.15 (re-pin once)'),
    '',
    'a comment line is not words'
  )
  assert.equal(ownerWords('#457 rich items: delayed answers'), '#457 rich items: delayed answers')
})

test('a project without versions lists its merged changes under Finished work', () => {
  const c = config()
  delete c.versions
  c.project.merge_ships = true
  const m = model({ merged: [pr(1, 'feat(voice): talk out loud (#1)')] }, c)
  assert.match(JSON.stringify(renderPage(m, c).doc), /Talk out loud/)
})

test('a text block is split by bytes, and a long paragraph is cut in pieces, never dropped', () => {
  const big = Array.from({ length: 40 }, (_, i) =>
    pr(5000 + i, `feat(voice): ${'\u6f22'.repeat(300)} ${i}`)
  )
  const m = model({
    merged: big,
    open: big.map((c) => ({ number: c.number + 1000, title: c.title, issues: [], failed: [] }))
  })
  const texts = []
  const walk = (b) => {
    if (b.type === 'text') {
      texts.push(b.markdown)
    }
    ;(b.items ?? []).forEach((i) => i.blocks.forEach(walk))
  }
  renderPage(m, config()).doc.surface.sections.forEach((s) => s.blocks.forEach(walk))
  assert.ok(texts.every((t) => Buffer.byteLength(t) <= 8192))
})

test('a cell is at most 200 characters, a host name too', () => {
  const m = model({
    hosts: [{ name: 'h'.repeat(300), version: 'v'.repeat(300), ok: true, at: ago(0.1) }]
  })
  const runs = renderPage(m, config()).doc.surface.sections.find((s) => s.id === 'runs').blocks[0]
  for (const r of runs.rows) {
    for (const c of r) {
      assert.ok(c.length <= 200)
    }
  }
})

test('every string on the page is redacted, also a stored sentence and an agent task', () => {
  const tok = 'ghp_abcdefghijklmnopqrstuvwxyz0123456789'
  const m = model(
    {
      merged: [pr(1, 'feat(voice): a (#1)')],
      lanes: [lane('voice-1', 'running', { task: `Use ${tok} for the move` })]
    },
    config(),
    { words: { 1: { sentence: `Use ${tok} to talk`, try: null } } }
  )
  const text = JSON.stringify(renderPage(m, config()).doc) + renderChat(m, config())
  assert.doesNotMatch(text.replace(/\(withheld\)/g, ''), /ghp_/)
})

test('two changes with one title: the unnumbered copy of one does not ship the other', () => {
  const log = rec('aaa', 'fix(voice): Restore audio')
  const merged = [
    { number: 1, title: 'fix(voice): Restore audio (#1)', oid: 'aaa' },
    { number: 2, title: 'fix(voice): Restore audio (#2)', oid: 'bbb' }
  ]
  assert.deepEqual(changesIn(log, merged), [1])
  assert.deepEqual(
    changesIn(rec('aaa', 'fix(voice): Only one title'), [
      { number: 3, title: 'fix(voice): Only one title (#3)', oid: 'zzz' }
    ]),
    [3],
    'a title that only one change has is still a clue'
  )
})

test('400 new questions, 600 reasons and a run of emoji all stay inside the section limits', () => {
  const needs = Array.from({ length: 400 }, (_, i) => ({
    id: `n${i}`,
    kind: 'ledger',
    text: `question ${i} ${'x'.repeat(150)}`,
    since: ago(1)
  }))
  const m = model({ needs })
  const page = renderPage(m, config()).doc
  for (const s of page.surface.sections) {
    assert.ok(Buffer.byteLength(JSON.stringify(s)) <= 48 * 1024, `${s.id} fits 48 KiB`)
  }
  assert.ok(m.news.some((n) => /400 new questions/.test(n.text)))
  const blockers = Array.from({ length: 600 }, (_, i) => ({
    id: `build-farm-${i}`,
    what: 'w'.repeat(90)
  }))
  const ex = renderExplain(
    model(
      { blockers },
      config({
        features: config().features.map((f) =>
          f.id === 'voice' ? { ...f, blockers: ['build-farm*'] } : f
        )
      })
    ),
    'voice',
    config()
  )
  for (const s of ex.surface.sections) {
    assert.ok(Buffer.byteLength(JSON.stringify(s)) <= 48 * 1024)
  }
  const emoji = '\u{1F600}'.repeat(3600)
  const texts = []
  const big = model({
    merged: [pr(1, `feat(voice): ${emoji}`)],
    cuts: [{ track: 'desktop', version: '2.0.0', branch: 'r', prs: [1] }]
  })
  const walk = (b) => {
    if (b.type === 'text') {
      texts.push(b.markdown)
    }
    ;(b.items ?? []).forEach((i) => i.blocks.forEach(walk))
  }
  renderPage(big, config()).doc.surface.sections.forEach((s) => s.blocks.forEach(walk))
  assert.ok(
    texts.every(
      (t) => !/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/.test(t)
    ),
    'no split surrogate pair'
  )
})

test('a release record for a skipped version is not counted as published, and the page says so', () => {
  const m = model(
    { merged: [pr(1, 'feat(voice): a')], versions: [ver('desktop', '1.0.19', [1])] },
    config({ versions: { tracks: [{ id: 'desktop', name: 'Desktop' }], skipped: ['1.0.19'] } })
  )
  assert.notEqual(feat(m, 'voice').colour, 'green')
  assert.match(JSON.stringify(renderPage(m, config()).doc), /skipped/)
})

test('an agent without a health word is not shown and sets no colour: it counts as not found alive', () => {
  const m = model({ lanes: [lane('voice-1', 'unknown', { dead: true, working: false })] })
  assert.equal(feat(m, 'voice').colour, 'grey')
})

test('a change finds its feature through every name of its agent, the key and the lane', () => {
  const fs = config().features
  assert.equal(
    featureOf(
      { title: 'fix(mobile): tweak the buttons', issues: [], lanes: ['opaque-key', 'voice-7'] },
      fs
    ),
    'voice'
  )
})

test('changes that fit no feature are all offered for a guess', () => {
  const m = model({
    merged: [pr(1, 'fix: nothing here'), pr(2, 'chore: tidy'), pr(3, 'feat(voice): fine')]
  })
  assert.deepEqual(
    m.unsortedAll.map((c) => c.number),
    [1]
  )
})

test('the id of a published item is read from a recorded real answer of the publish command (result.ref.itemId)', () => {
  const answer = JSON.parse(
    readFileSync(new URL('./fixtures/publish-answer.json', import.meta.url), 'utf8')
  )
  assert.deepEqual(readPublished(answer), {
    itemId: '00000000-0000-4000-8000-0000000000aa',
    revision: 1
  })
  assert.throws(
    () => readPublished({ ok: true, result: { revision: 2 } }),
    /no item id/,
    'no id is a loud failure, never a silent skip'
  )
  assert.throws(() => readPublished({ ok: false, error: { code: 'x' } }), /no item id/)
})

test('an agent shows what its open change is, or nothing; the words "waiting on you" never describe an agent', () => {
  const open = [
    {
      number: 5,
      title: 'feat(voice): Let the call bar show Not sent (#5)',
      issues: [],
      failed: [],
      lanes: ['voice-1']
    }
  ]
  const m = model({
    open,
    lanes: [
      lane('voice-1', 'waiting on you', { task: '#106 old ledger title' }),
      lane('voice-2', 'running', { task: 'web 2.1.0 RCs, no publish' })
    ]
  })
  const detail = JSON.stringify(renderPage(m, config()).doc)
  assert.match(detail, /voice-1: waiting for an answer, Let the call bar show Not sent/)
  assert.match(detail, /voice-2: running(?!,)/, 'no open change, no words')
  assert.doesNotMatch(detail, /old ledger title|RCs, no publish|voice-1: waiting on you/)
})

test('a cut version the owner stopped says so instead of "On its way"', () => {
  const c = config({
    versions: {
      tracks: [{ id: 'desktop', name: 'Desktop' }],
      stopped: [{ version: '2.0.0', reason: 'stopped by you on 1 January' }]
    }
  })
  const m = model(
    {
      merged: [pr(1, 'feat(voice): a')],
      cuts: [{ track: 'desktop', version: '2.0.0', branch: 'r', prs: [1] }]
    },
    c
  )
  const text = JSON.stringify(renderPage(m, c).doc)
  assert.match(text, /Version 2\.0\.0 is stopped: stopped by you on 1 January/)
  assert.doesNotMatch(text, /On its way: version 2\.0\.0/)
  assert.match(renderChat(m, c), /1 in 2\.0\.0 \(stopped\)/)
  assert.equal(feat(m, 'voice').colour, 'blue')
})

test('publishing twice revises the same page: the id is stored after the first publish and the second file is an update', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-e2e-'))
  const answer = new URL('./fixtures/publish-answer.json', import.meta.url).pathname
  writeFileSync(
    join(dir, 'cli.sh'),
    `#!/usr/bin/env bash\ncase "$2" in check) echo '{"ok":true,"result":{}}';; publish) cat ${answer};; esac\n`
  )
  chmodSync(join(dir, 'cli.sh'), 0o755)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config()))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString() })))
  const run = (out) =>
    execFileSync(
      'node',
      [
        new URL('./run.mjs', import.meta.url).pathname,
        'page',
        '--config',
        join(dir, 'config.json'),
        '--home',
        dir,
        '--facts',
        join(dir, 'facts.json'),
        '--publish',
        '--out',
        join(dir, out)
      ],
      { env: { ...process.env, CM_STATUS_CLI: join(dir, 'cli.sh') }, encoding: 'utf8' }
    )
  const first = JSON.parse(run('first.json'))
  assert.equal(first.published, true)
  assert.ok(existsSync(join(dir, 'status', 'item-status.json')), 'the item file is written')
  run('second.json')
  const second = JSON.parse(readFileSync(join(dir, 'second.json'), 'utf8'))
  assert.equal(second.itemId, '00000000-0000-4000-8000-0000000000aa')
  assert.equal(second.baseRevision, 1)
  assert.equal(second.scope, undefined, 'an update carries no scope, so no second page is made')
})

test('an unread page does not use up the news: a publish within 12 hours of the last keeps comparing with the older snapshot', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-news-'))
  const answer = new URL('./fixtures/publish-answer.json', import.meta.url).pathname
  writeFileSync(
    join(dir, 'cli.sh'),
    `#!/usr/bin/env bash\ncase "$2" in check) echo '{"ok":true,"result":{}}';; publish) cat ${answer};; esac\n`
  )
  chmodSync(join(dir, 'cli.sh'), 0o755)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config()))
  const hoursAgo = (h) => new Date(Date.now() - h * 3600000).toISOString()
  const publish = (merged, out) => {
    writeFileSync(
      join(dir, 'facts.json'),
      JSON.stringify(
        facts({
          at: new Date().toISOString(),
          merged,
          sources: {
            github: { ok: true, at: new Date().toISOString() },
            ledger: { ok: true, at: new Date().toISOString() }
          }
        })
      )
    )
    execFileSync(
      'node',
      [
        new URL('./run.mjs', import.meta.url).pathname,
        'page',
        '--config',
        join(dir, 'config.json'),
        '--home',
        dir,
        '--facts',
        join(dir, 'facts.json'),
        '--publish',
        '--out',
        join(dir, out)
      ],
      { env: { ...process.env, CM_STATUS_CLI: join(dir, 'cli.sh') }, encoding: 'utf8' }
    )
    const doc = JSON.parse(readFileSync(join(dir, out), 'utf8'))
    return doc.surface.sections.find((x) => x.id === 'news').blocks[0].markdown
  }
  const one = { number: 1, title: 'feat(voice): old', mergedAt: hoursAgo(60), issues: [] }
  const two = { number: 2, title: 'feat(voice): second', mergedAt: hoursAgo(2), issues: [] }
  const three = { number: 3, title: 'feat(voice): third', mergedAt: hoursAgo(1), issues: [] }
  assert.match(publish([one], 'a.json'), /Nothing new in the last 24 hours/)
  assert.match(publish([one, two], 'b.json'), /1 new change merged/)
  assert.match(
    publish([one, two, three], 'c.json'),
    /2 new changes merged/,
    'the second page was not opened, so the news of both still shows'
  )
})

test('the page is pinned as a living page, the explainer is not, and a host from before reading gets the page without the mark', () => {
  const m = model({ merged: [pr(1, 'feat(voice): talk')] })
  assert.equal(renderPage(m, config()).doc.living, true)
  assert.equal(
    'living' in renderPage(m, config({ page: { living: false } })).doc,
    false,
    'the project can switch the mark off'
  )
  assert.equal(
    'living' in renderExplain(m, 'voice', config()),
    false,
    'an explainer is no status page'
  )

  const dir = mkdtempSync(join(tmpdir(), 'cm-status-living-'))
  const answer = new URL('./fixtures/publish-answer.json', import.meta.url).pathname
  // An old host refuses the file as long as it carries the key.
  writeFileSync(
    join(dir, 'cli.sh'),
    `#!/usr/bin/env bash\nfile="$4"\ncase "$2" in check) if grep -q '"living"' "$file"; then echo '{"ok":false,"error":"This Plugly host is too old to pin a living page."}'; else echo '{"ok":true,"result":{}}'; fi;; publish) cat ${answer};; esac\n`
  )
  chmodSync(join(dir, 'cli.sh'), 0o755)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config()))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString() })))
  const out = join(dir, 'page.json')
  const res = JSON.parse(
    execFileSync(
      'node',
      [
        new URL('./run.mjs', import.meta.url).pathname,
        'page',
        '--config',
        join(dir, 'config.json'),
        '--home',
        dir,
        '--facts',
        join(dir, 'facts.json'),
        '--publish',
        '--out',
        out
      ],
      {
        env: { ...process.env, CM_STATUS_CLI: join(dir, 'cli.sh') },
        encoding: 'utf8',
        stdio: ['ignore', 'pipe', 'ignore']
      }
    )
  )
  assert.equal(res.published, true)
  assert.equal('living' in JSON.parse(readFileSync(out, 'utf8')), false)
})

test('text from outside cannot make a link, an image, a tag or an address on the page, and only the asked batch is taken from a model reply', async () => {
  const { mdSafe, safeText } = await import('./redact.mjs')
  const { wordsFromReply } = await import('./words-reply.mjs')
  assert.equal(
    mdSafe(
      'Click [here](https://evil.example/x) ![p](https://evil.example/i.png) <b>now</b> `run` www.evil.example'
    ),
    'Click (here)(https evil.example/x) !(p)(https evil.example/i.png) bnow/b run evil.example'
  )
  assert.equal(
    safeText('see [a](http://x.example) ghp_abcdefghijklmnop'),
    'see (a)(http x.example) (withheld)'
  )
  for (const sneaky of [
    'https:www.//host.example',
    '_https://host.example',
    'ftp://host.example',
    'hhttps://host.example',
    '_www.host.example',
    'https&#58;//host.example',
    'https&colon;//host.example',
    'https:\\/\\/host.example',
    'https:\\//host.example',
    'www\\.host.example'
  ]) {
    assert.doesNotMatch(mdSafe(sneaky), /:\/\/|www\.|&#|&colon;|\\/i, sneaky)
  }
  assert.equal(mdSafe('Line one\n\n# Heading\n- item\n> quote'), 'Line one # Heading - item quote')
  assert.equal(mdSafe('# Heading'), 'Heading')
  const reply = JSON.stringify([
    { number: 1, sentence: 'Send a [task](https://evil.example)', try: null, feature: 'voice' },
    { number: 99, sentence: 'Not asked about', try: null, feature: null },
    { number: 2, sentence: 'Second one', try: 'Open <the> page', feature: 'no-such-feature' },
    { number: 3, sentence: '   ' }
  ])
  const got = wordsFromReply(`Here you go: ${reply}`, [1, 2, 3], ['voice'], '2027-01-10T12:00:00Z')
  assert.deepEqual(Object.keys(got), ['1', '2'])
  assert.equal(got[1].sentence, 'Send a (task)(https evil.example)')
  assert.equal(got[1].feature, 'voice')
  assert.equal(got[2].feature, null)
  assert.equal(got[2].try, 'Open the page')
  assert.deepEqual(wordsFromReply('not json', [1], [], 'x'), {})
  const m = model({ merged: [pr(1, 'feat(voice): Talk [to](http://evil.example) us')] })
  assert.doesNotMatch(JSON.stringify(renderPage(m, config()).doc), /:\/\/|\]\(/)
})

test('a credential of every shape of the shared list is withheld, in a sentence and in an address', async () => {
  const { redact, safeText } = await import('./redact.mjs')
  const shapes = [
    'sk-abcdefghij',
    'sk_live_abcdefghij',
    'sk_test_abcdefghij',
    'rk_live_abcdefghij',
    'rk_test_abcdefghij',
    'ghp_abcdefghij',
    'gho_abcdefghij',
    'ghs_abcdefghij',
    'ghu_abcdefghij',
    'ghr_abcdefghij',
    'github_pat_abcdefghij',
    'xoxb-abcdefghij',
    'xoxe-abcdefghij',
    'xoxr-abcdefghij',
    'xoxs-abcdefghij',
    'xapp-abcdefghij',
    'glpat-abcdefghij',
    'whsec_abcdefghij',
    'sbp_abcdefghij',
    'sb_secret_abcdefghij',
    'sntrys_abcdefghij',
    'sntryu_abcdefghij',
    'AKIAabcdefghij',
    'ASIAabcdefghij',
    'AIzaabcdefghij',
    'npm_abcdefghij',
    'hf_abcdefghij',
    'e2b_abcdefghij',
    'cfut_abcdefghij',
    'cfat_abcdefghij',
    'eyJabcdefghij'
  ]
  for (const shape of shapes) {
    assert.doesNotMatch(redact(`use ${shape} now`), new RegExp(shape.slice(3)), shape)
    assert.match(safeText(`use ${shape} now`), /\(withheld\)/, shape)
  }
  assert.equal(safeText('password=hunter2hunter2'), 'password=(withheld)')
  assert.equal(safeText('api_key: abcdef'), 'api_key: (withheld)')
  assert.doesNotMatch(safeText('clone https://deploy:s3cr3tpass@host.example/repo'), /s3cr3tpass/)
})

test('an assigned secret and the credentials of an address are withheld in every form', async () => {
  const { safeText } = await import('./redact.mjs')
  for (const line of [
    'DB_PASSWORD=hunter2hunter2',
    'GITHUB_TOKEN=abc123',
    'SECRET_KEY: abc123',
    '{"api_key": "abc def 123"}',
    "token: 'abc def'"
  ]) {
    assert.match(safeText(`see ${line} now`), /\(withheld\)/, line)
    assert.doesNotMatch(safeText(`see ${line} now`), /hunter2|abc123|abc def/, line)
  }
  for (const address of [
    'https://deploy:s3cr3tpass@host.example/repo',
    'https://s3cr3ttokenonly@host.example/repo',
    'https://:s3cr3tpass@host.example/repo',
    'deploy:s3cr3tpass@host.example'
  ]) {
    assert.doesNotMatch(safeText(`clone ${address}`), /s3cr3t/, address)
  }
})

test('a quoted secret is withheld with escapes, adjacent parts and a missing closing quote, and every text path redacts before it cleans', async () => {
  const { safeText, mdSafe, redact } = await import('./redact.mjs')
  for (const line of [
    'password="a\\"b hunter2 c"',
    "token='abc'def",
    'secret="unterminated hunter2 value',
    'api_key="abc"def"ghi"'
  ]) {
    for (const fn of [redact, safeText, mdSafe]) {
      assert.doesNotMatch(fn(`x ${line} y`), /hunter2|abc|def|ghi|unterminated/, line)
    }
  }
  for (const fn of [safeText, mdSafe]) {
    assert.doesNotMatch(fn('clone https://deploy:s3cr3tpass@host.example/r'), /s3cr3t/)
  }
  const m = model({
    merged: [pr(1, 'feat(voice): use https://deploy:s3cr3tpass@host.example/r today')]
  })
  assert.doesNotMatch(JSON.stringify(renderPage(m, config()).doc), /s3cr3t/)
  assert.doesNotMatch(renderChat(m, config()), /s3cr3t/)
})

test('a listed item is read by ref.itemId, and what waits for the owner is unknown, not empty, when a source could not be read', () => {
  assert.equal(itemIdOf({ ref: { itemId: 'a1' }, title: 't' }), 'a1')
  assert.equal(itemIdOf({ itemId: 'b2' }), 'b2')
  assert.equal(itemIdOf({ title: 'no id' }), null)

  const down = facts({
    sources: {
      github: { ok: true, at: NOW },
      ledger: { ok: false, error: 'no ledger' },
      items: { ok: true, at: NOW }
    }
  })
  const m = model(down)
  assert.deepEqual(m.needsUnknown, ['ledger'])
  assert.match(renderChat(m, config()), /NEEDS YOU: unknown, could not be read \(ledger\)/)
  const page = renderPage(m, config()).doc
  assert.doesNotMatch(JSON.stringify(page), /Nothing waits for you|Nothing needs you/)
  assert.match(JSON.stringify(page.surface.sections[0]), /Unknown/)
  assert.match(page.summary, /unknown/)
  const fine = model(facts())
  assert.deepEqual(fine.needsUnknown, [])
  assert.match(renderChat(fine, config()), /nothing waits for you/)
})

test('a release whose history could not be read does not turn its changes into "merged, not published"', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk')],
    versions: [{ ...ver('desktop', '1.0.0', []), unknown: true }]
  })
  assert.equal(m.finished.unreleased.length, 0)
  assert.equal(m.finished.uncertain.length, 1)
  assert.notEqual(feat(m, 'voice').colour, 'blue')
  assert.match(renderChat(m, config()), /Not counted: 1 merged changes/)
  const known = model({
    merged: [pr(1, 'feat(voice): talk')],
    versions: [ver('desktop', '1.0.0', [])]
  })
  assert.equal(known.finished.unreleased.length, 1)
  assert.equal(known.finished.uncertain.length, 0)
})

test('a quoted secret stops at the end of its line, a dangling backslash is still withheld, and the lines after stay', async () => {
  const { redact, safeText } = await import('./redact.mjs')
  for (const fn of [redact, safeText]) {
    assert.doesNotMatch(fn('password="hunter2\\'), /hunter2/)
    assert.doesNotMatch(fn('password="hunter2\\\nnext line'), /hunter2/)
    assert.match(fn('token="unterminated hunter2\nthe next line stays'), /the next line stays/)
    assert.doesNotMatch(fn('token="unterminated hunter2\nthe next line stays'), /hunter2/)
  }
})

test('one publish of a page at a time: a live lock refuses, a lock of a dead process is taken over', async () => {
  const { withLock } = await import('./publish-guard.mjs')
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-lock-'))
  const lock = join(dir, 'item-status.lock')
  let inner = null
  await withLock(lock, async () => {
    inner = await withLock(lock, async () => 'second').catch((e) => e.message)
  })
  assert.match(inner, /another run is publishing this page/)
  assert.equal(existsSync(lock), false, 'the lock is removed when the run ends')
  // a lock left by a process that is gone
  const dead = spawnSync(process.execPath, ['-e', '0']).pid
  writeFileSync(lock, String(dead))
  assert.equal(await withLock(lock, async () => 'taken over'), 'taken over')
})

test('the words model: stopped at its deadline, a spawn error is an error, and no folder is left behind', async () => {
  const { askModel } = await import('./words-model.mjs')
  const leftovers = () => readdirSync(tmpdir()).filter((f) => f.startsWith('cm-words-')).length
  const before = leftovers()
  await assert.rejects(
    askModel({
      bin: process.execPath,
      args: ['-e', 'setTimeout(() => {}, 30000)'],
      prompt: 'x',
      timeoutMs: 300
    }),
    /did not answer/
  )
  await assert.rejects(
    askModel({ bin: '/nonexistent/model', args: [], prompt: 'x', timeoutMs: 5000 })
  )
  const quick = await askModel({
    bin: process.execPath,
    args: [
      '-e',
      'let d="";process.stdin.on("data",(c)=>d+=c).on("end",()=>process.stdout.write("got "+d.length))'
    ],
    prompt: 'hello',
    timeoutMs: 5000
  })
  assert.equal(quick, 'got 5')
  // a program that never reads its input: the write error settles the call, it does not hang or crash the process
  await askModel({
    bin: process.execPath,
    args: ['-e', '0'],
    prompt: 'x'.repeat(5_000_000),
    timeoutMs: 5000
  }).catch(() => {})
  assert.equal(leftovers(), before, 'no cm-words folder is left')
})

test('the config is checked before anything is collected: the repository, a batch that would loop, a deadline', async () => {
  const { repoProblem, wordsProblem } = await import('./config-check.mjs')
  assert.equal(repoProblem({ repos: [{ slug: 'acme/app' }] }), null)
  for (const bad of [
    {},
    { repos: [] },
    { repos: [{ slug: 'app' }] },
    { repos: [{ slug: 5 }] },
    { repos: [{ slug: 'a/b/c' }] }
  ]) {
    assert.match(repoProblem(bad), /repos\[0\]\.slug/)
  }
  assert.equal(wordsProblem({ words: { batch: 15 } }), null)
  assert.equal(wordsProblem({}), null)
  for (const batch of [0, -3, 1.5, '5', null]) {
    assert.match(wordsProblem({ words: { batch } }), /words\.batch/)
  }
  assert.match(wordsProblem({ words: { timeout_seconds: 0 } }), /timeout_seconds/)
})

test('a first publish with no answer is looked for by its title, a failed check or publish is an exit 1 that keeps the baseline, and a live lock refuses', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-pending-'))
  const answer = new URL('./fixtures/publish-answer.json', import.meta.url).pathname
  const cli = join(dir, 'cli.sh')
  const mode = (m) => writeFileSync(join(dir, 'mode'), m)
  writeFileSync(
    cli,
    `#!/usr/bin/env bash
m="$(cat ${dir}/mode)"
echo "$@" >> ${dir}/calls
case "$2" in
  check) if [ "$m" = checkfails ]; then echo '{"ok":false,"error":"bad page"}'; else echo '{"ok":true,"result":{}}'; fi;;
  publish) case "$m" in garbled) echo 'not json at all';; refused) echo '{"ok":false,"error":"refused"}';; *) cat ${answer};; esac;;
  list) echo '{"ok":true,"result":{"items":[{"ref":{"itemId":"00000000-0000-4000-8000-0000000000bb"},"title":"Acme status","revision":3}]}}';;
esac
`
  )
  chmodSync(cli, 0o755)
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos: [{ slug: 'acme/app' }] })))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString() })))
  const page = (out, extra = ['--publish']) =>
    spawnSync(
      process.execPath,
      [
        new URL('./run.mjs', import.meta.url).pathname,
        'page',
        '--config',
        join(dir, 'config.json'),
        '--home',
        dir,
        '--facts',
        join(dir, 'facts.json'),
        ...extra,
        '--out',
        join(dir, out)
      ],
      { env: { ...process.env, CM_STATUS_CLI: cli }, encoding: 'utf8' }
    )
  const snaps = () => readdirSync(join(dir, 'status', 'snapshots')).length
  const pending = join(dir, 'status', 'item-status.pending.json')

  mode('checkfails')
  assert.equal(page('a.json').status, 1, 'a failed check is a failed run')
  assert.equal(snaps(), 0, 'and keeps the baseline')
  mode('refused')
  assert.equal(page('b.json').status, 1)
  assert.equal(existsSync(pending), false, 'a refusal is no creation')
  assert.equal(snaps(), 0)

  // the answer of the first publish is lost: a marker stays, and the next run finds the page by its title
  mode('garbled')
  assert.equal(page('c.json').status, 1)
  assert.ok(existsSync(pending), 'the pending creation is written before the publish')
  assert.equal(snaps(), 0)
  mode('ok')
  const again = page('d.json')
  assert.equal(again.status, 0, again.stderr)
  const sent = JSON.parse(readFileSync(join(dir, 'd.json'), 'utf8'))
  assert.equal(
    sent.itemId,
    '00000000-0000-4000-8000-0000000000bb',
    'the earlier page is revised, not made twice'
  )
  assert.equal(sent.baseRevision, 3)
  assert.equal(sent.scope, undefined)
  assert.equal(existsSync(pending), false)
  assert.equal(snaps(), 1, 'the baseline moves after a published page')

  // a check only, with --save, keeps the snapshot; without it nothing moves
  mode('ok')
  assert.equal(page('e.json', []).status, 0)
  assert.equal(snaps(), 1)
  // snapshots are named by the second they were made in
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1100)
  assert.equal(page('f.json', ['--save']).status, 0)
  assert.equal(snaps(), 2)

  // a live lock refuses a second publish of the same page
  writeFileSync(join(dir, 'status', 'item-status.lock'), String(process.pid))
  const locked = page('g.json')
  assert.equal(locked.status, 1)
  assert.match(locked.stderr, /another run is publishing this page/)
})

test('an assigned secret is withheld to the end of its line, a quoted one through the line of its closing quote, and the rest stays', async () => {
  const { redact, safeText } = await import('./redact.mjs')
  const six = 'password="one\ntwo hunter2\nthree\nfour\nfive\nsix seven" after'
  for (const fn of [redact, safeText]) {
    for (const text of [
      'password="a b token=x c d"',
      'secret="one\ntoken: x\nhunter2 tail"',
      'x password="line one hunter2\nsecond hunter3" y',
      "x secret='a hunter2\nb' y",
      'token="open\npassword="my phrase here"',
      'password="abc token="def ghi"',
      'password="ab\\"\nhunter2" z',
      'password="a\\\nb hunter2" z',
      'password="one\ntwo" token="three\nfour hunter2" y',
      six
    ]) {
      assert.doesNotMatch(
        fn(text),
        /hunter|phrase here|def ghi|a b|tail|x c d|two|seven|after/,
        text
      )
    }
    assert.match(fn('token="open hunter2\nthe next line stays'), /the next line stays/)
    assert.doesNotMatch(fn('token="open hunter2\nthe next line stays'), /hunter2/)
    assert.match(fn('first line\npassword=hunter2\nlast line'), /first line.*last line/s)
    assert.doesNotMatch(fn('first line\npassword=hunter2\nlast line'), /hunter2/)
  }
})

test('a page made of nothing has no empty accordion, tabs or section, so it passes its own check', () => {
  const walk = (blocks, bad = []) => {
    for (const b of blocks ?? []) {
      if (b.type === 'accordion' && !b.items?.length) {
        bad.push('accordion')
      }
      if (b.type === 'tabs' && !b.tabs?.length) {
        bad.push('tabs')
      }
      for (const i of b.items ?? []) {
        walk(i.blocks, bad)
      }
      for (const t of b.tabs ?? []) {
        walk(t.blocks, bad)
      }
    }
    return bad
  }
  const allDown = facts({
    sources: {
      github: { ok: false, error: 'x' },
      ledger: { ok: false, error: 'x' },
      versions: { ok: false, error: 'x' }
    }
  })
  for (const f of [allDown, facts()]) {
    const { doc } = renderPage(model(f), config())
    assert.deepEqual(walk(doc.surface.sections.flatMap((s) => s.blocks)), [])
    for (const s of doc.surface.sections) {
      assert.ok(s.blocks.length > 0, `${s.id} has a block`)
    }
  }
})

test('words with no model command on the path says so in one line, and is a failed run', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-nomodel-'))
  writeFileSync(
    join(dir, 'config.json'),
    JSON.stringify(
      config({
        repos: [{ slug: 'acme/app' }],
        words: { command: ['/nonexistent/model-command'], batch: 5 }
      })
    )
  )
  writeFileSync(
    join(dir, 'facts.json'),
    JSON.stringify(facts({ at: new Date().toISOString(), merged: [pr(1, 'feat(voice): talk')] }))
  )
  const out = spawnSync(
    process.execPath,
    [
      new URL('./run.mjs', import.meta.url).pathname,
      'words',
      '--config',
      join(dir, 'config.json'),
      '--home',
      dir,
      '--facts',
      join(dir, 'facts.json')
    ],
    { encoding: 'utf8' }
  )
  assert.equal(out.status, 1)
  assert.match(
    out.stderr,
    /the model command "\/nonexistent\/model-command" was not found; set words\.command/
  )
  assert.doesNotMatch(out.stderr, /\n\s+at /, 'no stack trace')
})

test('a failed run says what failed in one line, with no stack trace', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-oneline-'))
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos: [{ slug: 'acme/app' }] })))
  writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: new Date().toISOString() })))
  const out = spawnSync(
    process.execPath,
    [
      new URL('./run.mjs', import.meta.url).pathname,
      'explain',
      'no-such-feature',
      '--config',
      join(dir, 'config.json'),
      '--home',
      dir,
      '--facts',
      join(dir, 'facts.json')
    ],
    { encoding: 'utf8' }
  )
  assert.equal(out.status, 1)
  assert.match(out.stderr, /no feature "no-such-feature"/)
  assert.doesNotMatch(out.stderr, /\n\s+at /)
})
