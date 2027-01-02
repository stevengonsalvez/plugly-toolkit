// Part 4 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { renderPage, renderChat } from './page.mjs'
import {
  readFileSync,
  writeFileSync,
  mkdtempSync,
  chmodSync,
  existsSync,
  readdirSync,
  rmSync,
  mkdirSync
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawnSync } from 'node:child_process'
import { needsFromItems, stampLedger } from './collect.mjs'
import { NOW, ago, config, facts, pr, ver, model, feat } from './test-kit.mjs'

// Made-up secrets are built at run time, so no scanner reads one out of this file.
const SHORT_PW = ['secret', 'pw'].join('')
const WORD_PW = ['word', '1234'].join('')
const DEMO_PW = ['de', 'mo123'].join('')
const KEY_WORD = ['abc', 'def'].join('')

test('an item list that is not a list of items with ids was not read, and what waits is never empty because of it', () => {
  assert.equal(
    needsFromItems({ result: { items: [{ ref: { itemId: 'a1' }, title: 'Ask' }] } })[0].id,
    'item:a1'
  )
  assert.deepEqual(needsFromItems({ result: { items: [] } }), [])
  for (const bad of [
    {},
    { result: {} },
    { result: { items: 'x' } },
    { result: { items: [{ title: 'no id' }] } }
  ]) {
    assert.throws(() => needsFromItems(bad), /item list/)
  }
})

test('a change is never green beside one that cannot be placed, and a failed release list makes nothing unpublished', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk'), pr(2, 'feat(voice): more')],
    versions: [ver('desktop', '1.0.0', [1]), { ...ver('desktop', '0.9.0', [], 1), unknown: true }]
  })
  assert.notEqual(feat(m, 'voice').colour, 'green')
  assert.match(feat(m, 'voice').reason, /cannot be placed/)
  const down = model({
    merged: [pr(1, 'feat(voice): talk')],
    versions: [],
    sources: {
      github: { ok: true, at: NOW },
      ledger: { ok: true, at: NOW },
      versions: { ok: false, error: 'x' }
    }
  })
  assert.equal(down.finished.unreleased.length, 0)
  assert.equal(down.finished.uncertain.length, 1)
})

test('a ledger that is old is unknown too, and a title is cleaned only after its secrets are out', () => {
  const old = facts({
    sources: {
      github: { ok: true, at: NOW },
      ledger: { ok: true, at: ago(5) }
    }
  })
  const m = model(old)
  assert.deepEqual(m.needsUnknown, ['ledger'])
  assert.doesNotMatch(renderChat(m, config()), /no question to this session/)
  const secret = model({
    merged: [pr(1, `password: ${DEMO_PW}`)],
    open: [{ ...pr(2, `password: ${DEMO_PW}`), draft: false, failed: [] }],
    issues: [{ number: 3, title: `password: ${DEMO_PW}`, labels: ['live-fault'], createdAt: NOW }]
  })
  const text = JSON.stringify(renderPage(secret, config()).doc) + renderChat(secret, config())
  assert.doesNotMatch(text, /demo123|Demo123/)
})

test('redaction costs a fixed amount per position: long runs of every shape are done in seconds, not minutes', async () => {
  const { safeText, redact } = await import('./redact.mjs')
  const n = 200_000
  const shapes = [
    'a'.repeat(n),
    `${'a'.repeat(n)}= x`,
    ':'.repeat(n),
    `${'a'.repeat(n)}://`,
    `a:${'b'.repeat(n)}`,
    `password${'a'.repeat(n)}`,
    `${'password '.repeat(n / 16)}=`
  ]
  const started = Date.now()
  for (const text of shapes) {
    safeText(text)
    redact(text)
  }
  assert.ok(Date.now() - started < 8000, `took ${Date.now() - started} ms`)
})

test('a lock that is held is never taken over: the message names the holder and how to remove it', async () => {
  const { withLock } = await import('./publish-guard.mjs')
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-lock-'))
  const lock = join(dir, 'item-status.lock')
  let inner = null
  await withLock(lock, async () => {
    inner = await withLock(lock, async () => 'second').catch((e) => e.message)
  })
  assert.match(inner, new RegExp(`held by process ${process.pid} since `))
  assert.match(inner, /remove the folder by hand: rm -r /)
  assert.equal(existsSync(lock), false, 'the lock is removed when the run ends')
  // one left behind by a run that is gone stays, and says so
  mkdirSync(lock)
  writeFileSync(join(lock, 'owner'), JSON.stringify({ pid: 1, at: '2027-01-01T00:00:00Z' }))
  await assert.rejects(
    withLock(lock, async () => 'x'),
    /held by process 1 since 2027-01-01T00:00:00Z/
  )
  assert.equal(existsSync(lock), true, 'an old lock is not removed by a script')
})

test('a model wrapper that starts the real model is stopped with it, even when the real model ignores SIGTERM', async () => {
  const { askModel } = await import('./words-model.mjs')
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-tree-'))
  const pidFile = join(dir, 'grandchild.pid')
  const alive = (pid) => {
    try {
      process.kill(pid, 0)
      return true
    } catch {
      return false
    }
  }
  const wrapper = `
    const { spawn } = require('node:child_process')
    const g = spawn(process.execPath, ['-e', 'process.on("SIGTERM", () => {}); setTimeout(() => {}, 60000)'], { stdio: 'inherit' })
    require('node:fs').writeFileSync(${JSON.stringify(pidFile)}, String(g.pid))
    setTimeout(() => process.exit(0), 700)`
  // the wrapper ends first; the real model goes on and keeps the pipes open
  await assert.rejects(
    askModel({ bin: process.execPath, args: ['-e', wrapper], prompt: 'x', timeoutMs: 1500 }),
    /did not answer/
  )
  const grandchild = Number.parseInt(readFileSync(pidFile, 'utf8'), 10)
  for (let i = 0; i < 40 && alive(grandchild); i++) {
    await new Promise((r) => setTimeout(r, 100))
  }
  assert.equal(alive(grandchild), false, 'the process the wrapper started is gone')
})

test('publishing: the first answer is never guessed, --item and --new say what to do, an old state file is moved, and the project has its own', () => {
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
  publish) case "$m" in
    garbled) echo 'not json at all';;
    timeout) echo '{"ok":false,"error":{"code":"runtime_request_timeout"}}';;
    *) cat ${answer};; esac;;
  list) echo '{"ok":true,"result":{"items":[{"ref":{"itemId":"00000000-0000-4000-8000-0000000000bb"},"title":"Acme status","revision":3}]}}';;
esac
`
  )
  chmodSync(cli, 0o755)
  const writeConfig = (scopeId) =>
    writeFileSync(
      join(dir, 'config.json'),
      JSON.stringify(
        config({
          repos: [{ slug: 'acme/app' }],
          project: { name: 'Acme', interval_minutes: 15, item_scope: scopeId }
        })
      )
    )
  writeConfig('github:acme/app')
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
  const status = join(dir, 'status')
  const files = (re) => readdirSync(status).filter((f) => re.test(f))
  const snaps = () =>
    readdirSync(status)
      .filter((f) => f.startsWith('snapshots-'))
      .reduce((n, f) => n + readdirSync(join(status, f)).length, 0)
  const sent = (out) => JSON.parse(readFileSync(join(dir, out), 'utf8'))
  const calls = () => readFileSync(join(dir, 'calls'), 'utf8')

  mode('checkfails')
  assert.equal(page('a.json').status, 1, 'a failed check is a failed run')
  assert.equal(snaps(), 0)

  // a publish with no clear answer, garbled or a timeout: pending stays, and the next run refuses
  for (const m of ['garbled', 'timeout']) {
    rmSync(join(status, files(/\.pending$/)[0] ?? 'none'), { force: true })
    mode(m)
    assert.equal(page(`${m}.json`).status, 1)
    assert.equal(files(/\.pending$/).length, 1, `${m}: the pending creation stays`)
    assert.equal(snaps(), 0, `${m}: the baseline does not move`)
  }
  assert.equal(page('save.json', ['--publish', '--save']).status, 1)
  assert.equal(snaps(), 0, 'a failed publish with --save keeps the baseline too')
  mode('ok')
  const before = calls()
    .split('\n')
    .filter((l) => / publish /.test(l)).length
  const refused = page('refused.json')
  assert.equal(refused.status, 1)
  assert.match(refused.stdout, /no known answer, so nothing was published/)
  assert.match(refused.stdout, /--item <id>.*--new/)
  assert.equal(
    calls()
      .split('\n')
      .filter((l) => / publish /.test(l)).length,
    before,
    'nothing was published'
  )

  // the page is there: --item adopts it at its revision
  const adopt = page('adopt.json', ['--publish', '--item', '00000000-0000-4000-8000-0000000000bb'])
  assert.equal(adopt.status, 0, adopt.stderr)
  assert.equal(sent('adopt.json').itemId, '00000000-0000-4000-8000-0000000000bb')
  assert.equal(sent('adopt.json').baseRevision, 3)
  assert.equal(files(/\.pending$/).length, 0)
  assert.equal(snaps(), 1)

  // the page is not there: --new makes one
  rmSync(join(status, files(/^item-status-[0-9a-f]{8}\.json$/)[0]))
  mode('garbled')
  assert.equal(page('lost.json').status, 1)
  mode('ok')
  const made = page('made.json', ['--publish', '--new'])
  assert.equal(made.status, 0, made.stderr)
  assert.ok(sent('made.json').scope)
  assert.equal(sent('made.json').itemId, undefined)

  // a state file of the first release is moved into the file of the project once
  rmSync(join(status, files(/^item-status-[0-9a-f]{8}\.json$/)[0]))
  writeFileSync(
    join(status, 'item-status.json'),
    JSON.stringify({ scope: 'github:acme/app', itemId: 'old-page', revision: 7 })
  )
  const moved = page('moved.json')
  assert.equal(moved.status, 0, moved.stderr)
  assert.equal(sent('moved.json').itemId, 'old-page')
  assert.equal(
    existsSync(join(status, 'item-status.json')),
    false,
    'the old file is moved, not copied'
  )

  // the other project under the same home: its own page, never the first one
  writeConfig('github:other/app')
  const switched = page('switched.json')
  assert.equal(switched.status, 0, switched.stderr)
  assert.equal(sent('switched.json').itemId, undefined, 'the first project page is not reused')
  assert.equal(sent('switched.json').scope.projectId, 'github:other/app')
})

test('words: off without a command, one file for each project, and a model that answers nothing is a failed run', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-wordsproj-'))
  const model = join(dir, 'model.mjs')
  writeFileSync(model, `process.stdout.write(process.env.CM_TEST_REPLY ?? '')`)
  const cfg = (scopeId, words) =>
    writeFileSync(
      join(dir, 'config.json'),
      JSON.stringify(
        config({
          repos: [{ slug: 'acme/app' }],
          project: { name: 'Acme', interval_minutes: 15, item_scope: scopeId },
          ...(words ? { words } : {})
        })
      )
    )
  writeFileSync(
    join(dir, 'facts.json'),
    JSON.stringify(facts({ at: new Date().toISOString(), merged: [pr(1, 'feat(voice): talk')] }))
  )
  const words = (reply) =>
    spawnSync(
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
      {
        encoding: 'utf8',
        env: { ...process.env, ...(reply === undefined ? {} : { CM_TEST_REPLY: reply }) }
      }
    )
  cfg('github:acme/app')
  const off = words()
  assert.equal(off.status, 0)
  assert.match(off.stderr, /words is off/)
  const on = { command: [process.execPath, model], batch: 5 }
  cfg('github:acme/app', on)
  const none = words()
  assert.equal(none.status, 1, 'zero bytes from the model is a failed run')
  assert.match(none.stderr, /answered nothing/)
  const good = words(
    JSON.stringify([{ number: 1, sentence: 'Say it plainly', try: null, feature: null }])
  )
  assert.equal(good.status, 0, good.stderr)
  const files = readdirSync(join(dir, 'status')).filter((f) => /^words-[0-9a-f]{8}\.json$/.test(f))
  assert.equal(files.length, 1)
  // another project gets its own file: the first one's sentences are not shown there
  cfg('github:other/app', on)
  assert.equal(
    words(JSON.stringify([{ number: 1, sentence: 'Another words', try: null, feature: null }]))
      .status,
    0
  )
  assert.equal(
    readdirSync(join(dir, 'status')).filter((f) => /^words-[0-9a-f]{8}\.json$/.test(f)).length,
    2
  )
  // the file of the first release names no project, so it stays
  cfg('github:third/app', on)
  writeFileSync(
    join(dir, 'status', 'words.json'),
    JSON.stringify({ 1: { sentence: 'From before' } })
  )
  words(JSON.stringify([{ number: 2, sentence: 'x', try: null, feature: null }]))
  assert.equal(existsSync(join(dir, 'status', 'words.json')), true)
})

test('green only when every change of a feature is certain, even a technical one; an item list read by this session says no question to this session; no health time is unknown', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk'), pr(2, 'test(voice): cover it')],
    versions: [ver('desktop', '1.0.0', [1]), { ...ver('desktop', '0.9.0', [], 1), unknown: true }]
  })
  assert.notEqual(feat(m, 'voice').colour, 'green')
  assert.match(feat(m, 'voice').reason, /^Unsure/)
  assert.match(renderChat(model(facts()), config()), /NEEDS YOU: no question to this session/)
  assert.doesNotMatch(JSON.stringify(renderPage(model(facts()), config()).doc), /Nothing waits/)
  const noTime = model(
    facts({ sources: { github: { ok: true, at: NOW }, ledger: { ok: true, at: null } } })
  )
  assert.deepEqual(noTime.needsUnknown, ['ledger'])
})

test('a ledger with no health time has no time, and one with a time keeps it', () => {
  const none = { ledger: { ok: true, at: '2027-01-10T12:00:00Z' } }
  stampLedger(none)
  assert.equal(none.ledger.at, null)
  const some = { ledger: { ok: true, at: 'x' }, ledgerAt: '2027-01-09T10:00:00Z' }
  stampLedger(some)
  assert.equal(some.ledger.at, '2027-01-09T10:00:00Z')
  assert.equal('ledgerAt' in some, false)
  const down = { ledger: { ok: false, at: 'y' } }
  stampLedger(down)
  assert.equal(down.ledger.at, 'y')
})

test('what a model started is stopped when the model is done, not only at the deadline', async () => {
  const { askModel } = await import('./words-model.mjs')
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-left-'))
  const pidFile = join(dir, 'left.pid')
  const wrapper = `
    const { spawn } = require('node:child_process')
    const g = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 60000)'], { stdio: 'ignore' })
    g.unref()
    require('node:fs').writeFileSync(${JSON.stringify(pidFile)}, String(g.pid))
    process.stdout.write('done')`
  assert.equal(
    await askModel({ bin: process.execPath, args: ['-e', wrapper], prompt: 'x', timeoutMs: 5000 }),
    'done'
  )
  const left = Number.parseInt(readFileSync(pidFile, 'utf8'), 10)
  const alive = () => {
    try {
      process.kill(left, 0)
      return true
    } catch {
      return false
    }
  }
  for (let i = 0; i < 40 && alive(); i++) {
    await new Promise((r) => setTimeout(r, 100))
  }
  assert.equal(alive(), false, 'the process the model left behind is gone')
})

test('a long token, a password with an at sign and long user information are withheld whole', async () => {
  const { redact } = await import('./redact.mjs')
  assert.doesNotMatch(redact(`key ${'ab12'.repeat(150)} end`), /ab12ab12/)
  assert.doesNotMatch(
    redact(`clone https://deploy:p@ss@${WORD_PW}@host.example/r`),
    /ss@word1234|word1234/
  )
  assert.doesNotMatch(
    redact(`clone https://${'u'.repeat(400)}:${SHORT_PW}@host.example/r`),
    /secretpw|uuuuuuuu/
  )
})

test('a key with a prefix is withheld to the end of its run, also when the run holds + / or =', async () => {
  const { redact } = await import('./redact.mjs')
  const tail = 'Zk3+Qw9/Lm2=Xy7'.repeat(4)
  for (const key of [
    `AK${''}IAIOSFODNN7EXAMPLE/${tail}`,
    `ey${''}JhbGciOi${tail}`,
    `sk${''}-${KEY_WORD}${tail}`
  ]) {
    assert.doesNotMatch(redact(`see ${key} now`), /Zk3|Qw9|Lm2|Xy7/, key)
  }
})

test('a secret is withheld when markdown marks sit between its name and the colon', async () => {
  const { redact } = await import('./redact.mjs')
  const value = ['hun', 'ter2'].join('')
  for (const marks of ['**', '_', '`']) {
    assert.doesNotMatch(redact(`${marks}Pass${'word'}${marks}: ${value}`), /ter2/, marks)
  }
})

test('a secret that stands alone on the line below its name is withheld', async () => {
  const { safeText } = await import('./redact.mjs')
  const value = ['hun', 'ter2'].join('')
  assert.doesNotMatch(safeText(`pass${'word'}:\n  ${value}\nnext`), /ter2/)
})

test('release notes come only from the owner, members and collaborators, and the page says what it left out', async () => {
  const { sortNotes } = await import('./collect.mjs')
  const issue = (number, author_association) => ({
    number,
    author_association,
    title: '1.2.0: notes and try-out list',
    state: 'open',
    html_url: `u${number}`
  })
  const { notes, leftOut } = sortNotes(
    [issue(9, 'NONE'), issue(8, 'MEMBER'), issue(7, 'OWNER'), issue(6, 'CONTRIBUTOR')],
    '^(?<version>[^:]+): notes and try-out list'
  )
  assert.deepEqual(
    notes.map((n) => n.number),
    [8, 7]
  )
  assert.deepEqual(leftOut, [9, 6])
  const page = JSON.stringify(renderPage(model({ notes, notesLeftOut: leftOut }), config()).doc)
  assert.match(page, /Several issues match version 1\.2\.0: #8, #7\. The page uses #8\./)
  assert.match(page, /not the owner, a member or a collaborator: #9, #6\./)
})
