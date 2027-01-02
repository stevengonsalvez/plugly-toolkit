// Part 5 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import {
  readFileSync,
  writeFileSync,
  mkdtempSync,
  mkdirSync,
  chmodSync,
  existsSync,
  readdirSync
} from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { renderPage, renderChat } from './page.mjs'
import { timezoneProblem } from './config-check.mjs'
import { ledgerLanes } from './collect-ledger.mjs'
import { NOW, ago, config, facts, pr, ver, model, feat } from './test-kit.mjs'

const script = (name) => new URL(name, import.meta.url).pathname
const temp = (name) => mkdtempSync(join(tmpdir(), `cm-status-${name}-`))
const executable = (file, body) => {
  writeFileSync(file, body)
  chmodSync(file, 0o755)
}
const git = (cwd, ...args) =>
  execFileSync(
    'git',
    ['-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false', ...args],
    { cwd, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }
  ).trim()

/** A `gh` on PATH that answers from `answers`, and honours `--base` for merged changes. */
function fakeGh(dir, answers) {
  const bin = join(dir, 'bin')
  mkdirSync(bin, { recursive: true })
  writeFileSync(join(dir, 'answers.json'), JSON.stringify(answers))
  executable(
    join(bin, 'gh'),
    `#!/usr/bin/env node
const a = require(${JSON.stringify(join(dir, 'answers.json'))})
const argv = process.argv.slice(2)
const at = argv.indexOf('--base')
const out = (v) => process.stdout.write(JSON.stringify(v))
if (argv[0] === 'api') process.stdout.write((a.checks ?? []).map((c) => JSON.stringify(c)).join('\\n'))
else if (argv[0] === 'pr' && argv.includes('merged')) out((a.merged ?? []).filter((p) => at < 0 || p.base === argv[at + 1]))
else if (argv[0] === 'release' && argv[1] === 'list') out(a.releases ?? [])
else if (argv[0] === 'release') out({ body: a.body ?? '', url: null })
else out([])
`
  )
  return { ...process.env, PATH: `${bin}${delimiter}${process.env.PATH}` }
}

/** One run of the collector in its own process, against the fake `gh`. */
function collected(dir, env, cfg, more = []) {
  writeFileSync(join(dir, 'config.json'), JSON.stringify(cfg))
  const out = join(dir, 'facts.json')
  const run = spawnSync(
    process.execPath,
    [
      script('./collect.mjs'),
      '--config',
      join(dir, 'config.json'),
      '--home',
      dir,
      '--out',
      out,
      ...more
    ],
    { env, encoding: 'utf8' }
  )
  assert.equal(run.status, 0, run.stderr)
  return JSON.parse(readFileSync(out, 'utf8'))
}
const repo = { repos: [{ slug: 'acme/app', branch: 'main' }] }

test('a change merged into another branch than the main one is not collected as merged', () => {
  const dir = temp('base')
  const change = (number, base) => ({ number, base, title: `feat: ${number}`, mergedAt: NOW })
  const env = fakeGh(dir, { merged: [change(1, 'main'), change(2, 'develop')] })
  const got = collected(dir, env, config({ ...repo, versions: undefined, checks: undefined }))
  assert.deepEqual(
    got.merged.map((p) => p.number),
    [1]
  )
})

test('a failed required check is kept when another required check has no result', () => {
  const dir = temp('checks')
  const env = fakeGh(dir, { checks: [{ name: 'build', conclusion: 'failure' }] })
  const cfg = config({
    ...repo,
    versions: undefined,
    checks: { required: ['build', 'lint'], feature: 'apps' }
  })
  const got = collected(dir, env, cfg)
  assert.deepEqual(got.main, { failed: ['build'] })
  assert.equal(got.sources.checks.ok, false)
  assert.equal(feat(model(got, cfg), 'apps').colour, 'red')
})

/** An origin with a release branch, and a clone of it. */
function originAndClone(dir) {
  const origin = join(dir, 'origin')
  const clone = join(dir, 'clone')
  mkdirSync(origin)
  git(origin, 'init', '-q', '-b', 'main')
  git(origin, 'commit', '-q', '--allow-empty', '-m', 'feat: first (#1)')
  git(origin, 'branch', 'release/1.1.0')
  git(dir, 'clone', '-q', origin, clone)
  return { origin, clone }
}
const cutsConfig = config({
  ...repo,
  checks: undefined,
  versions: {
    tracks: [{ id: 'desktop', repo: 'acme/app', tag: '^v(.*)$', built_from: 'sha (\\w+)' }],
    cuts: { track: 'desktop', branch: '^release/(.*)$' }
  }
})

test('a failed fetch is said by the branches source, and a deleted release branch is gone after a good one', () => {
  const dir = temp('fetch')
  const { origin, clone } = originAndClone(dir)
  const env = fakeGh(dir, {})
  const run = () => collected(dir, env, cutsConfig, ['--checkout', clone])
  assert.deepEqual(
    run().cuts.map((k) => k.version),
    ['1.1.0']
  )
  git(origin, 'branch', '-q', '-D', 'release/1.1.0')
  assert.deepEqual(run().cuts, [])
  git(clone, 'remote', 'set-url', 'origin', join(dir, 'gone'))
  const broken = run()
  assert.equal(broken.sources.branches.ok, false)
  assert.match(broken.sources.branches.error, /git fetch failed/)
  assert.deepEqual(broken.cuts, [])
})

test('--no-fetch fetches nothing, also not the commit a release names', () => {
  const dir = temp('nofetch')
  const { origin, clone } = originAndClone(dir)
  git(origin, 'commit', '-q', '--allow-empty', '-m', 'feat: second (#2)')
  const sha = git(origin, 'rev-parse', 'HEAD')
  const env = fakeGh(dir, {
    releases: [{ tagName: 'v1.0.0', publishedAt: NOW, isPrerelease: false, isDraft: false }],
    body: `sha ${sha}`
  })
  const got = collected(dir, env, cutsConfig, ['--checkout', clone, '--no-fetch'])
  assert.equal(got.versions[0].unknown, true)
  assert.notEqual(spawnSync('git', ['cat-file', '-e', sha], { cwd: clone }).status, 0)
})

/** run.mjs with made-up facts, a CLI that only checks, and one config. */
function runner(name) {
  const dir = temp(name)
  executable(join(dir, 'cli.sh'), `#!/usr/bin/env bash\necho '{"ok":true,"result":{}}'\n`)
  return {
    dir,
    run(args, cfg, made, env = {}) {
      writeFileSync(join(dir, 'config.json'), JSON.stringify(cfg))
      writeFileSync(join(dir, 'facts.json'), JSON.stringify(made))
      const out = spawnSync(
        process.execPath,
        [
          script('./run.mjs'),
          ...args,
          '--config',
          join(dir, 'config.json'),
          '--home',
          dir,
          '--facts',
          join(dir, 'facts.json')
        ],
        { encoding: 'utf8', env: { ...process.env, CM_STATUS_CLI: join(dir, 'cli.sh'), ...env } }
      )
      assert.equal(out.status, 0, out.stderr)
      return out
    }
  }
}
const now = () => new Date().toISOString()

test('a project never compares with, or prunes, the snapshots of another project in the same home', () => {
  const { dir, run } = runner('snaps')
  const of = (scope) =>
    config({ project: { name: 'Acme', interval_minutes: 15, item_scope: scope } })
  const mergedAt = new Date(Date.now() - 60 * 3600000).toISOString()
  const made = facts({ at: now(), merged: [pr(1, 'feat(voice): talk', { mergedAt })] })
  const news = (scope) => {
    const out = join(dir, 'page.json')
    run(['page', '--save', '--out', out], of(scope), made)
    const doc = JSON.parse(readFileSync(out, 'utf8'))
    return doc.surface.sections.find((x) => x.id === 'news').blocks[0].markdown
  }
  news('github:acme/app')
  assert.match(news('github:other/app'), /in the last 24 hours/)
  const folders = readdirSync(join(dir, 'status')).filter((f) => f.startsWith('snapshots'))
  assert.equal(folders.length, 2)
  for (const folder of folders) {
    assert.equal(readdirSync(join(dir, 'status', folder)).length, 1)
  }
})

test('state of the first release that names no project is left where it is, and the run says so', () => {
  const { dir, run } = runner('legacy')
  const status = join(dir, 'status')
  mkdirSync(join(status, 'snapshots'), { recursive: true })
  writeFileSync(
    join(status, 'snapshots', '2027-01-01T000000Z.json'),
    JSON.stringify({ at: '2027-01-01T00:00:00Z', mergedNumbers: [] })
  )
  writeFileSync(join(status, 'words.json'), JSON.stringify({ 1: { sentence: 'From before' } }))
  const out = run(['chat'], config(), facts({ at: now(), merged: [pr(1, 'feat(voice): talk')] }))
  assert.equal(existsSync(join(status, 'snapshots', '2027-01-01T000000Z.json')), true)
  assert.equal(existsSync(join(status, 'words.json')), true)
  assert.doesNotMatch(out.stdout, /From before/)
  assert.match(out.stderr, /snapshots does not say which project/)
  assert.match(out.stderr, /words\.json does not say which project/)
})

test('an unscoped item file is taken only when it names this project', () => {
  for (const scope of ['github:other/app', undefined]) {
    const { dir, run } = runner('foreignitem')
    const legacy = join(dir, 'status', 'item-status.json')
    mkdirSync(join(dir, 'status'))
    writeFileSync(legacy, JSON.stringify({ scope, itemId: 'their-page', revision: 7 }))
    const page = join(dir, 'page.json')
    const out = run(['page', '--out', page], config(), facts({ at: now() }))
    assert.equal(JSON.parse(readFileSync(page, 'utf8')).itemId, undefined, String(scope))
    assert.equal(existsSync(legacy), true)
    assert.match(out.stderr, /item-status\.json does not say it belongs to this project/)
  }
})

test('nothing is published unless the check command succeeded and said ok', () => {
  const ok = `echo '{"ok":true,"result":{}}'`
  const cases = {
    'no ok in the answer': `echo '{"result":{}}'`,
    'a failed command that says ok': `${ok}; exit 1`,
    'no ok after the retry without living': `if grep -q '"living"' "$4"; then echo '{"ok":false,"error":"update Plugly"}'; else echo '{"result":{}}'; fi`
  }
  const answer = script('./fixtures/publish-answer.json')
  for (const [name, check] of Object.entries(cases)) {
    const dir = temp('check')
    const cli = join(dir, 'cli.sh')
    executable(
      cli,
      `#!/usr/bin/env bash
case "$2" in
  check) ${check};;
  publish) : > ${dir}/published; cat ${answer};;
esac
`
    )
    writeFileSync(join(dir, 'config.json'), JSON.stringify(config()))
    writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: now() })))
    const args = ['--config', join(dir, 'config.json'), '--home', dir, '--publish']
    const out = spawnSync(
      process.execPath,
      [script('./run.mjs'), 'page', ...args, '--facts', join(dir, 'facts.json')],
      { encoding: 'utf8', env: { ...process.env, CM_STATUS_CLI: cli } }
    )
    assert.equal(out.status, 1, `${name}: ${out.stderr}`)
    assert.equal(existsSync(join(dir, 'published')), false, name)
  }
})

test('a stopped agent with an open change turns its feature red, from the ledger on', () => {
  const ledger = {
    workers: {
      'voice-1': {
        host: 'cloud-1',
        state: 'running',
        pr: 5,
        lastOutputAt: ago(3),
        health: { word: 'stopped' }
      }
    }
  }
  const made = facts({ open: [{ ...pr(5, 'feat(voice): talk'), draft: false, failed: [] }] })
  ledgerLanes(ledger, made, Date.parse(NOW))
  assert.equal(made.lanes[0].dead, false)
  assert.equal(feat(model(made), 'voice').colour, 'red')
})

test('a project without versions gets a sentence for its merged changes', () => {
  const { dir, run } = runner('mergedwords')
  const words = join(dir, 'model.mjs')
  writeFileSync(
    words,
    `process.stdout.write(JSON.stringify([{ number: 1, sentence: 'Talk out loud', try: null, feature: null }]))`
  )
  const cfg = config({
    repos: [{ slug: 'acme/app' }],
    versions: undefined,
    project: { name: 'Acme', item_scope: 'github:acme/app', merge_ships: true },
    words: { command: [process.execPath, words], batch: 5 }
  })
  const made = facts({ at: now(), merged: [pr(1, 'feat(voice): talk')] })
  const out = run(['words'], cfg, made)
  assert.match(out.stderr, /words: 1 of 1/)
})

test('"Not sorted" is named once where changes of no feature are listed', () => {
  const c = config({ versions: undefined })
  const text = JSON.stringify(renderPage(model({ merged: [pr(1, 'feat: odd one')] }, c), c).doc)
  assert.equal(text.match(/\*\*Not sorted\*\*/g).length, 1)
})

test('times and dates are cut in project.timezone, and a zone nobody knows is named', () => {
  const c = config({ project: { name: 'Acme', interval_minutes: 15, timezone: 'Asia/Tokyo' } })
  assert.match(renderChat(model({}, c), c), /^Acme status, 21:00 GMT\+9$/m)
  assert.match(renderChat(model({}), config()), /^Acme status, 12:00 UTC$/m)
  // 20:00 UTC is the next day in Tokyo
  const late = { ...ver('desktop', '1.0.0', [1]), publishedAt: `${ago(24).slice(0, 10)}T20:00:00Z` }
  const made = { merged: [pr(1, 'feat(voice): talk')], versions: [late] }
  assert.match(JSON.stringify(renderPage(model(made, c), c).doc), /published 2027-01-10/)
  assert.match(timezoneProblem({ project: { timezone: 'Mars/Base' } }), /project\.timezone/)
  assert.equal(timezoneProblem(c), null)
})

const haveTools = ['yq', 'jq'].every((t) => spawnSync(t, ['--version']).status === 0)

test('two runs of status.sh at once each read their own config', { skip: !haveTools }, async () => {
  const dir = temp('tworuns')
  const bin = join(dir, 'bin')
  mkdirSync(bin)
  // stands in for node: waits for HOLD, then prints the config it was handed
  executable(
    join(bin, 'node'),
    `#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = --config ] && conf="$2"; shift; done
[ -z "\${HOLD:-}" ] || { : > "$HOLD.ready"; while [ ! -e "$HOLD" ]; do sleep 0.05; done; }
cat "$conf"
`
  )
  const start = (scope, env = {}) => {
    const features = join(dir, `${scope}.yaml`)
    writeFileSync(features, `cli: none\nproject:\n  item_scope: ${scope}\n`)
    const child = spawn('bash', [script('../status.sh'), 'chat'], {
      env: {
        ...process.env,
        PATH: `${bin}${delimiter}${process.env.PATH}`,
        CM_HOME: dir,
        CM_FEATURES: features,
        ...env
      }
    })
    let out = ''
    let err = ''
    child.stdout.on('data', (d) => (out += d))
    child.stderr.on('data', (d) => (err += d))
    return new Promise((resolve) => child.on('close', (code) => resolve({ code, out, err })))
  }
  const hold = join(dir, 'go')
  const first = start('first', { HOLD: hold })
  for (let i = 0; i < 200 && !existsSync(`${hold}.ready`); i++) {
    await new Promise((r) => setTimeout(r, 50))
  }
  const second = await start('second')
  writeFileSync(hold, '')
  const one = await first
  assert.equal(second.code, 0, second.err)
  assert.equal(JSON.parse(second.out).project.item_scope, 'second')
  assert.equal(JSON.parse(one.out).project.item_scope, 'first', one.err)
})

test('a publish stops at an item file that names no project, until --item or --new is given', () => {
  const answer = script('./fixtures/publish-answer.json')
  const theirs = '00000000-0000-4000-8000-0000000000bb'
  const publish = (scope, more = []) => {
    const dir = temp('unnamed')
    const cli = join(dir, 'cli.sh')
    executable(
      cli,
      `#!/usr/bin/env bash
case "$2" in
  check) echo '{"ok":true,"result":{}}';;
  publish) : > ${dir}/published; cat ${answer};;
  list) echo '{"ok":true,"result":{"items":[{"ref":{"itemId":"${theirs}"},"revision":3}]}}';;
esac
`
    )
    mkdirSync(join(dir, 'status'))
    writeFileSync(
      join(dir, 'status', 'item-status.json'),
      JSON.stringify({ scope, itemId: theirs, revision: 3 })
    )
    writeFileSync(join(dir, 'config.json'), JSON.stringify(config()))
    writeFileSync(join(dir, 'facts.json'), JSON.stringify(facts({ at: now() })))
    const args = ['--config', join(dir, 'config.json'), '--home', dir, '--publish', ...more]
    const out = spawnSync(
      process.execPath,
      [script('./run.mjs'), 'page', ...args, '--facts', join(dir, 'facts.json')],
      { encoding: 'utf8', env: { ...process.env, CM_STATUS_CLI: cli } }
    )
    return { ...out, published: existsSync(join(dir, 'published')) }
  }
  const stopped = publish(undefined)
  assert.equal(stopped.status, 1)
  assert.equal(stopped.published, false)
  assert.match(stopped.stdout, /names no project.*--item <id>.*--new/)
  for (const more of [['--new'], ['--item', theirs]]) {
    const out = publish(undefined, more)
    assert.equal(out.published, true, `${more[0]}: ${out.stderr}`)
  }
  assert.equal(
    publish('github:other/app').published,
    true,
    'a file of another project stops nothing'
  )
})

test('a just stopped agent is not counted as working, and its work still keeps the feature open', () => {
  const ledger = {
    workers: {
      'voice-1': {
        host: 'cloud-1',
        state: 'running',
        lastOutputAt: ago(0.1),
        health: { word: 'stopped' }
      }
    }
  }
  const made = facts({
    merged: [pr(1, 'feat(voice): talk')],
    versions: [ver('desktop', '1.0.0', [1])]
  })
  ledgerLanes(ledger, made, Date.parse(NOW))
  const voice = feat(model(made), 'voice')
  assert.equal(voice.colour, 'blue')
  assert.equal(voice.reason, '1 agent with work, not running')
  made.lanes[0].lastAt = ago(3)
  assert.equal(feat(model(made), 'voice').colour, 'red')
})
