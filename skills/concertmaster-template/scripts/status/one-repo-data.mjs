// one-repo-data.mjs: the made-up one-repository project whose page is held in fixtures/one-repo-page.json (#505).
import { NOW, ago, config, facts, pr, ver, lane } from './test-kit.mjs'

export const oneRepo = config({
  project: { name: 'Acme', interval_minutes: 15, item_scope: 'github:acme/app', timezone: 'UTC' },
  repos: [{ id: 'main', slug: 'acme/app', branch: 'main' }]
})
export const oneRepoFacts = facts({
  merged: [pr(1, 'feat(voice): talk'), pr(2, 'fix(hub): steady link'), pr(3, 'chore(ci): tidy')],
  open: [{ number: 4, title: 'feat(app): list', draft: false, issues: [], failed: ['build'], lanes: [] }],
  issues: [{ number: 10, title: 'Crash on start', labels: ['live-fault'], createdAt: ago(5) }],
  versions: [ver('desktop', '1.0.0', [1])],
  lanes: [lane('voice-1', 'running')]
})
export const oneRepoWords = { 1: { sentence: 'Talk to the app', try: null } }
export const oneRepoPrev = {
  at: ago(30),
  mergedNumbers: [2],
  versions: [],
  needIds: [],
  features: { apps: { colour: 'red', key: 'fault:10', since: ago(20) } }
}
export const oneRepoInput = {
  facts: oneRepoFacts,
  config: oneRepo,
  words: oneRepoWords,
  prev: oneRepoPrev,
  now: NOW
}
