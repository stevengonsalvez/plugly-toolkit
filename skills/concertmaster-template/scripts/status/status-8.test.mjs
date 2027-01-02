// Part 8 of the status tests. Run: node --test .agents/skills/concertmaster/scripts/status/
// The data comes from test-kit.mjs: names in it are made up, never a real computer or project.
import test from 'node:test'
import assert from 'node:assert/strict'
import { renderPage } from './page.mjs'
import { featureOf } from './titles.mjs'
import { config, model, pr } from './test-kit.mjs'

test('a dozen features and the Not sorted row fit the 12 items an accordion holds', () => {
  const features = Array.from({ length: 12 }, (_, i) => ({
    id: `f${i}`,
    name: `Feature ${i}`,
    sentence: 'One thing.',
    scopes: [`s${i}`]
  }))
  const c = config({ features })
  const { doc } = renderPage(model({ merged: [pr(1, 'feat: odd one')] }, c), c)
  const blocks = doc.surface.sections.find((s) => s.id === 'features').blocks
  assert.equal(blocks[0].rows.length, 13)
  const accordions = blocks.filter((b) => b.type === 'accordion')
  assert.deepEqual(
    accordions.map((a) => a.items.length),
    [12, 1]
  )
})

test('a word of a fallback feature sorts a change, after every other feature had its say', () => {
  const features = [
    { id: 'voice', words: ['microphone'] },
    { id: 'app', fallback: true, words: ['window', 'microphone'] }
  ]
  const of = (title) => featureOf({ title }, features)
  assert.equal(of('feat: resize the window'), 'app')
  assert.equal(of('feat: the microphone in the window'), 'voice')
  assert.equal(of('feat: nothing known'), null)
})
