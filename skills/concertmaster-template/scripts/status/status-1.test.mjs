// Part 1 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { cleanTitle, parseTitle, featureOf, versionOf, globToRe, cmpVersion } from './model.mjs'
import { renderPage, renderChat, renderExplain } from './page.mjs'
import { changesIn, numbersIn, titleKey } from './collect.mjs'
import { NOW, ago, config, pr, ver, lane, model, feat, rec } from './test-kit.mjs'

// Made-up secrets are built at run time, so no scanner reads one out of this file.
const SHORT_KEY = ['abc', '123'].join('')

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
    `(cherry picked from commit ${SHORT_KEY}4def)`
  )
  assert.deepEqual(
    changesIn(log, [{ number: 7, title: 'fix(app): the original (#7)', oid: `${SHORT_KEY}4def567` }]),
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
