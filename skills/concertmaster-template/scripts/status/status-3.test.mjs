// Part 3 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { renderPage, renderChat, renderExplain } from './page.mjs'
import { readFileSync, writeFileSync, mkdtempSync, chmodSync, readdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync, spawnSync } from 'node:child_process'
import { itemIdOf, hostsToAsk } from './collect.mjs'
import { NOW, config, facts, pr, ver, model, feat } from './test-kit.mjs'

// Made-up secrets are built at run time, so no scanner reads one out of this file.
const TOKEN_ONLY = ['s3cr3t', 'tokenonly'].join('')
const PHRASE_N = ['abc', 'def', '123'].join(' ')
const URL_PASS = ['s3cr3t', 'pass'].join('')
const MY_PHRASE = ['my', 'phrase'].join(' ')
const PHRASE = ['abc', 'def'].join(' ')
const PW = ['hun', 'ter2'].join('')
const PW3 = ['hun', 'ter3'].join('')
const DEMO_PW = ['de', 'mo123'].join('')
const SHORT_KEY = ['abc', '123'].join('')
const KEY_WORD = ['abc', 'def'].join('')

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
    safeText(`see [a](http://x.example) gh${''}p_${KEY_WORD}ghijklmnop`),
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
    `sk${''}-${KEY_WORD}ghij`,
    `sk${''}_live_${KEY_WORD}ghij`,
    `sk${''}_test_${KEY_WORD}ghij`,
    `rk${''}_live_${KEY_WORD}ghij`,
    `rk${''}_test_${KEY_WORD}ghij`,
    `gh${''}p_${KEY_WORD}ghij`,
    `gh${''}o_${KEY_WORD}ghij`,
    `gh${''}s_${KEY_WORD}ghij`,
    `gh${''}u_${KEY_WORD}ghij`,
    `gh${''}r_${KEY_WORD}ghij`,
    `gi${''}thub_pat_${KEY_WORD}ghij`,
    `xo${''}xb-${KEY_WORD}ghij`,
    `xo${''}xe-${KEY_WORD}ghij`,
    `xo${''}xr-${KEY_WORD}ghij`,
    `xo${''}xs-${KEY_WORD}ghij`,
    `xa${''}pp-${KEY_WORD}ghij`,
    `gl${''}pat-${KEY_WORD}ghij`,
    `wh${''}sec_${KEY_WORD}ghij`,
    `sb${''}p_${KEY_WORD}ghij`,
    `sb${''}_secret_${KEY_WORD}ghij`,
    `sn${''}trys_${KEY_WORD}ghij`,
    `sn${''}tryu_${KEY_WORD}ghij`,
    `AK${''}IA${KEY_WORD}ghij`,
    `AS${''}IA${KEY_WORD}ghij`,
    `AI${''}za${KEY_WORD}ghij`,
    `np${''}m_${KEY_WORD}ghij`,
    `hf${''}_${KEY_WORD}ghij`,
    `e2${''}b_${KEY_WORD}ghij`,
    `cf${''}ut_${KEY_WORD}ghij`,
    `cf${''}at_${KEY_WORD}ghij`,
    `ey${''}J${KEY_WORD}ghij`
  ]
  for (const shape of shapes) {
    assert.doesNotMatch(redact(`use ${shape} now`), new RegExp(shape.slice(3)), shape)
    assert.match(safeText(`use ${shape} now`), /\(withheld\)/, shape)
  }
  assert.equal(safeText(`password=${PW}${PW}`), 'password=(withheld)')
  assert.equal(safeText(`api_key: ${KEY_WORD}`), 'api_key: (withheld)')
  assert.doesNotMatch(safeText(`clone https://deploy:${URL_PASS}@host.example/repo`), /s3cr3tpass/)
})

test('an assigned secret and the credentials of an address are withheld in every form', async () => {
  const { safeText } = await import('./redact.mjs')
  for (const line of [
    `DB_PASSWORD=${PW}${PW}`,
    `GITHUB_TOKEN=${SHORT_KEY}`,
    `SECRET_KEY: ${SHORT_KEY}`,
    `{"api_key": "${PHRASE_N}"}`,
    `token: '${PHRASE}'`
  ]) {
    assert.match(safeText(`see ${line} now`), /\(withheld\)/, line)
    assert.doesNotMatch(safeText(`see ${line} now`), /hunter2|abc123|abc def/, line)
  }
  for (const address of [
    `https://deploy:${URL_PASS}@host.example/repo`,
    `https://${TOKEN_ONLY}@host.example/repo`,
    `https://:${URL_PASS}@host.example/repo`,
    `deploy:${URL_PASS}@host.example`
  ]) {
    assert.doesNotMatch(safeText(`clone ${address}`), /s3cr3t/, address)
  }
})

test('a quoted secret is withheld with escapes, adjacent parts and a missing closing quote, and every text path redacts before it cleans', async () => {
  const { safeText, mdSafe, redact } = await import('./redact.mjs')
  for (const line of [
    `password="a\\"b ${PW} c"`,
    "token='abc'def",
    `secret="unterminated ${PW} value`,
    'api_key="abc"def"ghi"'
  ]) {
    for (const fn of [redact, safeText, mdSafe]) {
      assert.doesNotMatch(fn(`x ${line} y`), /hunter2|abc|def|ghi|unterminated/, line)
    }
  }
  for (const fn of [safeText, mdSafe]) {
    assert.doesNotMatch(fn(`clone https://deploy:${URL_PASS}@host.example/r`), /s3cr3t/)
  }
  const m = model({
    merged: [pr(1, `feat(voice): use https://deploy:${URL_PASS}@host.example/r today`)]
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
  assert.match(
    renderChat(m, config()),
    /NEEDS YOU: unknown, could not be read, or is out of date \(ledger\)/
  )
  const page = renderPage(m, config()).doc
  assert.doesNotMatch(JSON.stringify(page), /Nothing waits for you|Nothing needs you/)
  assert.match(JSON.stringify(page.surface.sections[0]), /Unknown/)
  assert.match(page.summary, /unknown/)
  const fine = model(facts())
  assert.deepEqual(fine.needsUnknown, [])
  assert.match(renderChat(fine, config()), /no question to this session/)
})

test('a release whose history could not be read does not turn its changes into "merged, not published"', () => {
  const m = model({
    merged: [pr(1, 'feat(voice): talk')],
    versions: [{ ...ver('desktop', '1.0.0', [], 1), unknown: true }]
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
    assert.doesNotMatch(fn(`password="${PW}\\`), /hunter2/)
    assert.doesNotMatch(fn(`password="${PW}\\\nnext line`), /hunter2/)
    assert.match(fn(`token="unterminated ${PW}\nthe next line stays`), /the next line stays/)
    assert.doesNotMatch(fn(`token="unterminated ${PW}\nthe next line stays`), /hunter2/)
  }
})

test('the words model: stopped at its deadline, a spawn error is an error, and no folder is left behind', async () => {
  const { askModel } = await import('./words-model.mjs')
  // A private temp folder, so the words runs of the other test files do not count as leftovers of this one.
  const mine = mkdtempSync(join(tmpdir(), 'cm-status-own-tmp-'))
  const saved = process.env.TMPDIR
  process.env.TMPDIR = mine
  const leftovers = () => readdirSync(mine).filter((f) => f.startsWith('cm-words-')).length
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
  if (saved === undefined) {
    delete process.env.TMPDIR
  } else {
    process.env.TMPDIR = saved
  }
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

test('an assigned secret is withheld to the end of its line, a quoted one through the line of its closing quote, and the rest stays', async () => {
  const { redact, safeText } = await import('./redact.mjs')
  const six = `password="one\ntwo ${PW}\nthree\nfour\nfive\nsix seven" after`
  for (const fn of [redact, safeText]) {
    for (const text of [
      'password="a b token=x c d"',
      `secret="one\ntoken: x\n${PW} tail"`,
      `x password="line one ${PW}\nsecond ${PW3}" y`,
      `x secret='a ${PW}\nb' y`,
      `token="open\npassword="${MY_PHRASE} here"`,
      'password="abc token="def ghi"',
      `password="ab\\"\n${PW}" z`,
      `password="a\\\nb ${PW}" z`,
      `password="one\ntwo" token="three\nfour ${PW}" y`,
      six
    ]) {
      assert.doesNotMatch(
        fn(text),
        /hunter|phrase here|def ghi|a b|tail|x c d|two|seven|after/,
        text
      )
    }
    assert.match(fn(`token="open ${PW}\nthe next line stays`), /the next line stays/)
    assert.doesNotMatch(fn(`token="open ${PW}\nthe next line stays`), /hunter2/)
    assert.match(fn(`first line\npassword=${PW}\nlast line`), /first line.*last line/s)
    assert.doesNotMatch(fn(`first line\npassword=${PW}\nlast line`), /hunter2/)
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

test('a skipped local computer is not asked or named, and the local one is named only when aliased', () => {
  const list = [
    { kind: 'local', name: 'this', machineName: 'stevens-private-laptop', platform: 'linux' },
    { kind: 'environment', name: 'cloud-1', platform: 'linux' },
    { kind: 'environment', name: 'cloud-2', platform: 'linux' }
  ]
  const all = hostsToAsk(list, { hosts: { skip: ['cloud-2'] } })
  assert.equal(all.here.machineName, 'stevens-private-laptop')
  assert.deepEqual(
    all.envs.map((h) => h.name),
    ['cloud-1']
  )
  for (const skip of ['stevens-private-laptop', 'this', 'local']) {
    assert.equal(hostsToAsk(list, { hosts: { skip: [skip] } }).here, null, skip)
  }
})

test('what the words model is given and what it may start: no credential, no process left behind, no silent empty answer', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-wordsrun-'))
  const seen = join(dir, 'prompt.txt')
  const model = join(dir, 'model.mjs')
  writeFileSync(
    model,
    `import { readFileSync, writeFileSync } from 'node:fs'
     const prompt = readFileSync(0, 'utf8')
     writeFileSync(${JSON.stringify(seen)}, prompt)
     process.stdout.write(process.env.CM_TEST_REPLY ?? '[]')`
  )
  writeFileSync(
    join(dir, 'config.json'),
    JSON.stringify(
      config({
        repos: [{ slug: 'acme/app' }],
        words: { command: [process.execPath, model], batch: 5 }
      })
    )
  )
  writeFileSync(
    join(dir, 'facts.json'),
    JSON.stringify(
      facts({
        at: new Date().toISOString(),
        merged: [pr(1, `feat(voice): password=${DEMO_PW} in the title`), pr(2, 'feat(voice): plain')]
      })
    )
  )
  const run = (reply) =>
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
  const first = run()
  assert.doesNotMatch(readFileSync(seen, 'utf8'), /demo123/, 'no credential reaches the model')
  assert.match(readFileSync(seen, 'utf8'), /plain/)
  assert.equal(first.status, 1, 'an empty answer for changes that need words is not a success')
  const bad = run('this is not json at all')
  assert.equal(bad.status, 1, 'a reply with nothing usable is a failed run')
  assert.match(bad.stderr, /nothing of it could be used/)
  const good = run(
    JSON.stringify([{ number: 2, sentence: 'Say it plainly', try: null, feature: null }])
  )
  assert.equal(good.status, 0, good.stderr)
  assert.match(good.stderr, /words: 1 of 2/)
})
