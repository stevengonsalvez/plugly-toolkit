// A track with no `built_from` takes the commit its release tag points to (#511).
// Run: node --test .agents/skills/concertmaster/scripts/status/
import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync, writeFileSync, mkdtempSync, mkdirSync, chmodSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, delimiter } from 'node:path'
import { NOW, config } from './test-kit.mjs'

/** A checkout with change #1, the tag on it, and change #2 after it. */
function project() {
  const dir = mkdtempSync(join(tmpdir(), 'cm-status-tags-'))
  const at = join(dir, 'app')
  mkdirSync(at)
  const git = (...args) =>
    execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false', '-c', 'tag.gpgsign=false', ...args], { cwd: at, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim()
  git('init', '-q', '-b', 'main')
  git('commit', '-q', '--allow-empty', '-m', 'feat: first (#1)')
  const sha = git('rev-parse', 'HEAD')
  git('commit', '-q', '--allow-empty', '-m', 'feat: second (#2)')
  return { dir, at, sha }
}

/** Collects against a `gh` that answers the tag of `desktop/v1.0.0` with `tagged`, or fails for it when null. */
function collected({ dir, at }, tagged, track = {}) {
  mkdirSync(join(dir, 'bin'), { recursive: true })
  const log = join(dir, 'gh.log')
  writeFileSync(
    join(dir, 'bin', 'gh'),
    `#!/usr/bin/env node
const argv = process.argv.slice(2)
require('node:fs').appendFileSync(${JSON.stringify(log)}, argv.join(' ') + '\\n')
const out = (v) => process.stdout.write(JSON.stringify(v))
if (argv[0] === 'api') {
  const tagged = ${JSON.stringify(tagged)}
  if (argv[1] !== 'repos/acme/app/commits/tags/desktop/v1.0.0' || !tagged) { process.stderr.write('Not Found'); process.exit(1) }
  process.stdout.write(tagged + '\\n')
} else if (argv[0] === 'pr' && argv.includes('merged')) out([1, 2].map((number) => ({ number, title: 'feat: ' + number, mergedAt: '${NOW}' })))
else if (argv[0] === 'release' && argv[1] === 'list') out([{ tagName: 'desktop/v1.0.0', publishedAt: '${NOW}' }])
else if (argv[0] === 'release') out({ body: 'Notes with no commit in them', url: null })
else out([])
`
  )
  chmodSync(join(dir, 'bin', 'gh'), 0o755)
  const versions = { tracks: [{ id: 'desktop', name: 'Desktop', repo: 'acme/app', tag: '^desktop/v(.*)$', ...track }] }
  writeFileSync(join(dir, 'config.json'), JSON.stringify(config({ repos: [{ slug: 'acme/app', checkout: at }], versions, checks: undefined })))
  execFileSync(
    process.execPath,
    [new URL('./collect.mjs', import.meta.url).pathname, '--config', join(dir, 'config.json'), '--home', dir, '--out', join(dir, 'facts.json'), '--no-fetch'],
    { env: { ...process.env, PATH: `${join(dir, 'bin')}${delimiter}${process.env.PATH}` }, stdio: 'pipe' }
  )
  const facts = JSON.parse(readFileSync(join(dir, 'facts.json'), 'utf8'))
  return { facts, calls: existsSync(log) ? readFileSync(log, 'utf8') : '' }
}

test('no built_from: the version holds the changes up to the commit its tag points to', () => {
  const p = project()
  const { facts } = collected(p, p.sha)
  assert.deepEqual(facts.versions.map((v) => [v.version, v.builtFrom, v.prs, v.unknown]), [['1.0.0', p.sha, [1], false]])
  assert.equal(facts.sources.versions.ok, true)
})

test('built_from set and not matching: still unknown, and the tag is not looked at', () => {
  const p = project()
  const { facts, calls } = collected(p, p.sha, { built_from: 'Built from ([0-9a-f]{40})' })
  assert.deepEqual(facts.versions.map((v) => [v.builtFrom, v.prs, v.unknown]), [[null, [], true]])
  assert.doesNotMatch(calls, /commits\/tags/)
})

test('a tag that cannot be resolved is unknown, never a version with no changes', () => {
  for (const tagged of [null, 'not a sha', 'f'.repeat(40)]) {
    const p = project()
    const { facts, calls } = collected(p, tagged)
    assert.match(calls, /commits\/tags\/desktop\/v1\.0\.0/)
    assert.deepEqual(facts.versions.map((v) => [v.prs, v.unknown]), [[[], true]], String(tagged))
    // the releases were read: only this one is unknown, and the page names it instead of failing the whole source
    assert.equal(facts.sources.versions.ok, true, String(tagged))
  }
})
