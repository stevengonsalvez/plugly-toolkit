// Part 2 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { featureOf } from './model.mjs'
import { renderPage, renderChat, renderExplain } from './page.mjs'
import { readFileSync, writeFileSync, mkdtempSync, chmodSync, readdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { readPublished } from './publish.mjs'
import { changesIn, plain, safeText, ownerWords } from './collect.mjs'
import { NOW, ago, config, facts, pr, ver, lane, model, feat, rec } from './test-kit.mjs'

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
    safeText('use token gh' + 'p_abcdefghijklmnopqrstuvwxyz0123456789 now'),
    /\(withheld\) now/
  )
  assert.match(
    safeText('use (gh' + 'p_abcdefghijklmnopqrstuvwxyz0123456789) now'),
    /\(\(withheld\)\)/,
    'inside brackets too'
  )
  assert.equal(safeText('Bearer ' + ['abc', 'def', 'ghi'].join('.')), 'Bearer (withheld)')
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
  const tok = 'gh' + 'p_abcdefghijklmnopqrstuvwxyz0123456789'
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
  assert.ok(
    readdirSync(join(dir, 'status')).some((f) => /^item-status-[0-9a-f]{8}\.json$/.test(f)),
    'the item file is written, named for the project'
  )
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
