// Part 6 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, chmodSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { execFileSync, spawnSync } from 'node:child_process'
import { pathToFileURL } from 'node:url'
import { renderPage, renderChat } from './page.mjs'
import { NOW, config, facts, pr, model } from './test-kit.mjs'

const script = (name) => new URL(name, import.meta.url).pathname
const temp = (name) => mkdtempSync(join(tmpdir(), `cm-status-${name}-`))
const write = (file, body) => {
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, body)
  return file
}

/** One run of the collector in its own process. */
function collected(dir, cfg, env = {}, more = []) {
  const out = join(dir, 'facts.json')
  const conf = write(join(dir, 'config.json'), JSON.stringify(cfg))
  const run = spawnSync(
    process.execPath,
    [script('./collect.mjs'), '--config', conf, '--home', dir, '--out', out, ...more],
    { env: { ...process.env, ...env }, encoding: 'utf8' }
  )
  assert.equal(run.status, 0, run.stderr)
  return JSON.parse(readFileSync(out, 'utf8'))
}

test('CM_LEDGER names the ledger, for the collector and for the project guard', () => {
  const dir = temp('ledger')
  const ledger = write(
    join(dir, 'elsewhere', 'ledger.json'),
    JSON.stringify({ project: 'other-project', workers: { 'voice-1': { host: 'cloud-1' } } })
  )
  const got = collected(dir, { repos: [{ slug: 'acme/app' }] }, { CM_LEDGER: ledger })
  assert.deepEqual(
    got.lanes.map((l) => l.name),
    ['voice-1']
  )
  const refused = spawnSync('bash', [script('../status.sh'), 'chat'], {
    env: { ...process.env, CM_HOME: dir, CM_LEDGER: ledger, CM_PROJECT_ID: 'this-project' },
    encoding: 'utf8'
  })
  assert.equal(refused.status, 3, refused.stderr)
})

test('merges that are all technical are counted, not called nothing', () => {
  const c = config({ versions: undefined })
  const text = JSON.stringify(
    renderPage(model({ merged: [pr(1, 'chore: tidy'), pr(2, 'test: cover')] }, c), c).doc
  )
  assert.match(text, /2 small technical changes left out of the list/)
  assert.doesNotMatch(text, /Nothing merged yet/)
})

test('a release branch that cannot be read is named, and everything else stays known', () => {
  const dir = temp('branch')
  const clone = join(dir, 'clone')
  const git = (...args) =>
    execFileSync(
      'git',
      [
        '-C',
        clone,
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@example.com',
        '-c',
        'commit.gpgsign=false',
        ...args
      ],
      { encoding: 'utf8' }
    ).trim()
  execFileSync('git', ['init', '-q', '-b', 'main', clone])
  git('commit', '-q', '--allow-empty', '-m', 'feat: first (#1)')
  const released = git('rev-parse', 'HEAD')
  git('commit', '-q', '--allow-empty', '-m', 'feat: second (#2)')
  git('update-ref', 'refs/remotes/origin/release/1.1.0', 'HEAD')
  write(join(clone, '.git/refs/remotes/origin/release/9.9.9'), `${'1'.repeat(40)}\n`)
  const cfg = config({
    repos: [{ slug: 'acme/app' }],
    checks: undefined,
    versions: {
      tracks: [{ id: 'desktop', repo: 'acme/app', tag: '^v(.*)$', built_from: 'sha (\\w+)' }],
      cuts: { track: 'desktop', branch: '^release/(.*)$' }
    }
  })
  const bin = join(dir, 'bin')
  const merged = [1, 2].map((number) => ({ number, title: `feat: ${number}`, mergedAt: NOW }))
  const release = { tagName: 'v1.0.0', publishedAt: NOW, isDraft: false, isPrerelease: false }
  write(
    join(bin, 'gh'),
    `#!/usr/bin/env node
const argv = process.argv.slice(2)
const out = (v) => process.stdout.write(JSON.stringify(v))
if (argv[0] === 'pr' && argv.includes('merged')) out(${JSON.stringify(merged)})
else if (argv[0] === 'release' && argv[1] === 'list') out([${JSON.stringify(release)}])
else if (argv[0] === 'release') out({ body: 'sha ${released}', url: null })
else out([])
`
  )
  chmodSync(join(bin, 'gh'), 0o755)
  const got = collected(dir, cfg, { PATH: `${bin}:${process.env.PATH}` }, [
    '--checkout',
    clone,
    '--no-fetch'
  ])
  assert.equal(got.sources.versions.ok, true)
  assert.deepEqual(got.unreadBranches, ['release/9.9.9'])
  const chat = renderChat(model(got, cfg), cfg)
  assert.match(chat, /^Merged and not published: 1 \(1 in 1\.1\.0\)$/m)
  assert.match(chat, /release branch release\/9\.9\.9 could not be read/)
  const page = JSON.stringify(renderPage(model(got, cfg), cfg).doc)
  assert.match(page, /release branch release\/9\.9\.9 could not be read/)
})

test('the snapshot of a published page is saved while the publication lock is held', () => {
  const dir = temp('locked')
  const cli = write(
    join(dir, 'cli.sh'),
    `#!/usr/bin/env bash
case "$2" in
  check) echo '{"ok":true,"result":{}}';;
  publish) cat ${script('./fixtures/publish-answer.json')};;
esac
`
  )
  chmodSync(cli, 0o755)
  // notes, at every snapshot write, whether a lock folder is there
  const seen = join(dir, 'seen')
  const spy = write(
    join(dir, 'spy.mjs'),
    `import fs from 'node:fs'
import { syncBuiltinESMExports } from 'node:module'
const write = fs.writeFileSync
fs.writeFileSync = (path, ...rest) => {
  if (String(path).includes('snapshots-')) {
    const held = fs.readdirSync(${JSON.stringify(join(dir, 'status'))}).some((f) => f.endsWith('.lock'))
    write(${JSON.stringify(seen)}, String(held))
  }
  return write(path, ...rest)
}
syncBuiltinESMExports()
`
  )
  const conf = write(join(dir, 'config.json'), JSON.stringify(config()))
  const made = write(join(dir, 'facts.json'), JSON.stringify(facts({ at: NOW })))
  const args = ['--config', conf, '--home', dir, '--facts', made, '--publish']
  const out = spawnSync(
    process.execPath,
    ['--import', pathToFileURL(spy).href, script('./run.mjs'), 'page', ...args],
    { encoding: 'utf8', env: { ...process.env, CM_STATUS_CLI: cli } }
  )
  assert.equal(out.status, 0, out.stderr)
  assert.equal(readFileSync(seen, 'utf8'), 'true')
})
