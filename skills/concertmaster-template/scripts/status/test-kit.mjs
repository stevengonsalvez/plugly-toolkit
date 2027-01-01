// test-kit.mjs: the made-up data the status tests share. Names here are made up (work-mac, cloud-1, Acme): a test
// never carries a real computer or project name.
import { buildModel } from './model.mjs'

export const NOW = '2027-01-10T12:00:00Z'
export const ago = (h) =>
  new Date(Date.parse(NOW) - h * 3600000).toISOString().replace(/\.\d+Z$/, 'Z')

export const config = (over = {}) => ({
  project: { name: 'Acme', interval_minutes: 15, item_scope: 'github:acme/app' },
  versions: {
    tracks: [
      { id: 'desktop', name: 'Desktop' },
      { id: 'phone', name: 'Phone' }
    ]
  },
  checks: { required: ['build'], feature: 'apps' },
  faults: { labels: ['live-fault'] },
  technical: { types: ['chore', 'test'], scopes: ['ci'] },
  limits: { list: 10, versions_open: 3, blocks_per_section: 60, bytes: 46000 },
  features: [
    {
      id: 'apps',
      name: 'The apps',
      sentence: 'Desktop and phone.',
      issues: [10],
      scopes: ['app'],
      lanes: ['app-*'],
      blockers: ['build-farm']
    },
    {
      id: 'voice',
      name: 'Voice',
      sentence: 'Talking to it.',
      issues: [],
      scopes: ['voice'],
      lanes: ['voice-*'],
      blockers: ['build-farm']
    },
    {
      id: 'hub',
      name: 'Hub',
      sentence: 'The shared server.',
      issues: [20],
      scopes: ['hub'],
      words: ['hub server'],
      lanes: [],
      blockers: []
    },
    {
      id: 'app',
      name: 'The app itself',
      sentence: 'The rest.',
      fallback: true,
      issues: [30],
      scopes: ['mobile', 'chat'],
      lanes: [],
      blockers: []
    }
  ],
  ...over
})
export const facts = (over = {}) => ({
  at: NOW,
  sources: { github: { ok: true, at: NOW }, ledger: { ok: true, at: NOW } },
  merged: [],
  open: [],
  issues: [],
  versions: [],
  cuts: [],
  notes: [],
  lanes: [],
  blockers: [],
  needs: [],
  hosts: [],
  main: null,
  ...over
})
export const pr = (number, title, extra = {}) => ({
  number,
  title,
  mergedAt: ago(48),
  issues: [],
  lane: null,
  ...extra
})
export const ver = (track, version, prs, h = 100) => ({ track, version, publishedAt: ago(h), prs })
export const lane = (name, word, extra = {}) => ({
  name,
  lane: null,
  host: 'cloud-1',
  word,
  task: '',
  meaning: '',
  lastAt: ago(0.1),
  working: word === 'running',
  ...extra
})
export const model = (f, c = config(), extra = {}) =>
  buildModel({ facts: facts(f), config: c, now: NOW, ...extra })
export const feat = (m, id) => m.byId[id]

// ---------- colours ----------

/** One commit of a `git log` read back by the collector. */
export const rec = (h, subject, body = '') => `${h}\x1f${subject}\x1f${body}\x1e`
