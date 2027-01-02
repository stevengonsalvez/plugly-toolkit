// Part 7 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { needsFromItems } from './collect.mjs'
import { renderPage, renderChat, renderExplain } from './page.mjs'
import { NOW, ago, config, facts, pr, ver, model, feat } from './test-kit.mjs'

const down = (name) => ({
  github: { ok: true, at: NOW },
  ledger: { ok: true, at: NOW },
  [name]: { ok: false, at: NOW }
})

test('a time in milliseconds from the item list is a time, not an unknown wait', () => {
  const items = [{ ref: { itemId: 'a1' }, title: 'Ask', updatedAt: Date.parse(ago(2)) }]
  const [need] = needsFromItems({ result: { items } })
  assert.equal(need.since, ago(2))
  assert.match(renderChat(model({ needs: [need] }), config()), /Ask \(waiting 2 h\)/)
})

test('a ledger question that names a listed item is shown once, as the ledger says it', () => {
  const id = '0a1b2c3d-0000-4000-8000-000000000001'
  const listed = (ref) => ({ id: `item:${ref}`, kind: 'item', text: 'Item title', since: ago(1), ref })
  const other = '9f9f9f9f-0000-4000-8000-000000000002'
  for (const item of [id, id.slice(0, 8)]) {
    const m = model({
      needs: [
        { id: 'need:1', kind: 'ledger', text: 'Pick one', since: ago(9), feature: 'voice', item },
        listed(id),
        listed(other)
      ]
    })
    assert.deepEqual(
      m.needs.map((n) => [n.text, n.feature === 'voice', n.since]),
      [
        ['Pick one', true, ago(9)],
        ['Item title', false, ago(1)]
      ]
    )
    assert.equal(m.needs[0].item, id)
  }
})

test('a release of unknown content makes unsure only what was merged before it', () => {
  const m = model({
    merged: [
      pr(1, 'feat(voice): old', { mergedAt: ago(200) }),
      pr(2, 'feat(hub): new', { mergedAt: ago(2) })
    ],
    versions: [{ ...ver('desktop', '1.0.0', [], 100), unknown: true }]
  })
  assert.deepEqual(
    m.finished.uncertain.map((c) => c.number),
    [1]
  )
  assert.deepEqual(
    m.finished.unreleased.map((c) => c.number),
    [2]
  )
  const chat = renderChat(m, config())
  assert.match(chat, /^Merged and not published: at least 1/m)
  assert.match(chat, /What Desktop 1\.0\.0 holds is unknown/)
  assert.equal(feat(m, 'hub').colour, 'blue')
})

test('a count that cannot be known is never printed as 0', () => {
  const c = config()
  for (const source of ['versions', 'github']) {
    const m = model({
      merged: source === 'versions' ? [pr(1, 'feat(voice): talk')] : [],
      sources: down(source)
    })
    const page = renderPage(m, c).doc
    assert.match(renderChat(m, c), /^Merged and not published: unknown/m, source)
    assert.match(page.summary, /Merged, not published: unknown/, source)
    assert.doesNotMatch(JSON.stringify(page), /\b0 (merged, )?not published/, source)
  }
  const m = model({ merged: [pr(1, 'feat(voice): talk')], sources: down('versions') })
  const explain = JSON.stringify(renderExplain(m, 'voice', c))
  assert.match(explain, /unknown merged and not published/)
  assert.match(explain, /1 merged change cannot be placed/)
})

test('release branches that were not read are said, and the published history stays known', () => {
  const m = model({ merged: [pr(1, 'feat(voice): talk')], sources: down('branches') })
  assert.equal(m.finished.unreleased.length, 1)
  assert.match(renderChat(m, config()), /release branches were not read/)
})
