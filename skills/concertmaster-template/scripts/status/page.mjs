// oxlint-disable max-lines -- one page writer: the five sections, the chat form and the explainer share their helpers.
// page.mjs: the pure writer of /cm-status. A model (model.mjs) in, a rich item page, a chat text or an explainer out.
// No network, no clock, no project names. Words are for the owner: a change is what you get, then its number; no
// codes, no legend. Limits of a rich item (48 KiB and 64 blocks per section, table cells up to 200 characters) are
// kept by folding older versions and stopping lists at the configured length with a total.
import { ageWords, cmpVersion } from './model.mjs'
import { redactDeep } from './redact.mjs'

const MARK = { red: '🔴', amber: '🟠', blue: '🔵', green: '🟢', grey: '⚪' }
const WORD = { red: 'Red', amber: 'Amber', blue: 'Blue', green: 'Green', grey: 'Grey' }
export const colourText = (c) => `${MARK[c]} ${WORD[c]}`

const cell = (s, n = 200) => {
  const t = String(s ?? '')
    .replace(/\s+/g, ' ')
    .trim()
  return t.length > n ? `${t.slice(0, n - 1)}…` : t
}
const plural = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`
const hhmm = (iso) => `${iso.slice(11, 16)} UTC`
const day = (iso) => iso.slice(0, 10)
const forHow = (model, f) =>
  f.since ? ageWords(Math.round((Date.parse(model.at) - Date.parse(f.since)) / 60000)) : ''

/** The one line of a change: what you get, then its number. */
const line = (c) =>
  `${c.sentence.replace(/[.\s]+$/, '')}${c.guessed ? ' (placed by a guess)' : ''} (#${c.number}${(c.alsoIn ?? []).length ? `, also in ${c.alsoIn.join(' and ')}` : ''})${c.try ? ` Try it: ${c.try.replace(/[.\s]+$/, '')}.` : ''}`

function listed(items, max, rest) {
  const shown = items.slice(0, max)
  const out = shown.map((s) => `- ${s}`)
  if (items.length > shown.length) {
    out.push(`- and ${items.length - shown.length} more${rest ? ` ${rest}` : ''}`)
  }
  return out.join('\n')
}

/** Changes of one feature, grouped, as markdown: a bold feature name, then its lines. */
function groupedByFeature(changes, model, max) {
  const order = [...model.features.map((f) => f.id), 'unsorted']
  const names = Object.fromEntries(model.features.map((f) => [f.id, f.name]))
  names.unsorted = 'Not sorted'
  const by = new Map()
  for (const c of changes) {
    const k = c.feature ?? 'unsorted'
    if (!by.has(k)) {
      by.set(k, [])
    }
    by.get(k).push(c)
  }
  const parts = []
  for (const id of order) {
    const list = by.get(id)
    if (!list?.length) {
      continue
    }
    parts.push(
      `**${names[id] ?? id}** (${list.length})\n${listed(list.map(line), max, 'in this feature')}`
    )
  }
  return parts
}

// ---------- the chat form ----------

/** What is said about the owner's list: unknown, not empty, while the ledger or the items could not be read. */
const needsUnknownText = (model) =>
  model.needsUnknown.length ? `could not be read (${model.needsUnknown.join(', ')})` : ''

export function renderChat(model, _config) {
  const L = []
  L.push(`${model.project} status, ${hhmm(model.at)}`)
  L.push('')
  L.push(
    model.needs.length
      ? `NEEDS YOU (${model.needs.length})${model.needsUnknown.length ? `, and more unknown: ${needsUnknownText(model)}` : ''}`
      : model.needsUnknown.length
        ? `NEEDS YOU: unknown, ${needsUnknownText(model)}`
        : 'NEEDS YOU: nothing waits for you'
  )
  for (const n of model.needs.slice(0, 10)) {
    L.push(
      `- ${cell(n.text, 140)}${n.waitingMinutes != null ? ` (waiting ${ageWords(n.waitingMinutes)})` : ''}${n.item || n.ref ? ` [rich item ${String(n.item ?? n.ref).slice(0, 8)}]` : ''}`
    )
  }
  L.push('')
  L.push('NEW SINCE YOU LOOKED')
  for (const n of model.news.slice(0, 6)) {
    L.push(`- ${n.text}`)
    for (const i of n.items ?? []) {
      L.push(`    ${i}`)
    }
  }
  L.push('')
  L.push('FEATURES')
  for (const f of model.features) {
    L.push(
      `${MARK[f.colour]} ${f.name}: ${cell(f.reason, 110)}${f.colour !== 'grey' && f.since ? ` (${forHow(model, f)})` : ''}`
    )
  }
  L.push('')
  if (model.hasVersions) {
    const n = model.finished.unreleased.length
    const cutParts = model.finished.cuts.map(
      (k) =>
        `${k.changes.length + k.technicalCount} in ${k.version}${k.stopped ? ' (stopped)' : ''}`
    )
    L.push(
      `Merged and not published: ${n}${cutParts.length ? ` (${cutParts.join(', ')}${model.finished.noCut.length ? `, ${model.finished.noCut.length} in no version` : ''})` : ''}`
    )
    if (model.finished.uncertain.length) {
      L.push(
        `Not counted: ${model.finished.uncertain.length} merged changes, because the release history could not be read`
      )
    }
    model.tracks.forEach((t, i) => {
      const v = model.latest[t.id]
      if (!v) {
        return
      }
      L.push(
        i === 0
          ? `${t.name}: ${v.version} is the latest published, ${model.runs.filter((r) => r.version === v.version).length} of ${model.runs.length} computers run it`
          : `${t.name}: ${v.version} is the latest published; what each one runs is not reported`
      )
    })
  }
  if (model.stale.length) {
    L.push(`Facts missing: ${model.stale.map((s) => `${s.name} ${s.why}`).join('; ')}`)
  }
  return L.join('\n')
}

// ---------- the drawing: the road to the next version ----------

function road(model) {
  const inWork = model.features.reduce((n, f) => n + f.open.length, 0)
  const waiting = model.finished.unreleased.length
  const latest = model.tracks.map((t) => model.latest[t.id]).find(Boolean)
  const onIt = latest ? model.runs.filter((r) => r.version === latest.version).length : 0
  const boxes = [
    ['In work', plural(inWork, 'change')],
    ['Merged', `${waiting} not published`],
    ['Published', latest ? `version ${latest.version}` : 'none yet'],
    ['On your computers', latest ? `${onIt} of ${model.runs.length}` : 'unknown']
  ]
  const shapes = []
  boxes.forEach(([a, b], i) => {
    const x = 8 + i * 98
    shapes.push({
      type: 'rect',
      x,
      y: 20,
      w: 84,
      h: 44,
      stroke: i === 1 && waiting > 0 ? 'accent' : 'fg'
    })
    shapes.push({ type: 'text', x: x + 42, y: 38, text: a, anchor: 'middle', fill: 'fg' })
    shapes.push({ type: 'text', x: x + 42, y: 54, text: b, anchor: 'middle', fill: 'fg' })
    if (i < boxes.length - 1) {
      shapes.push({ type: 'line', x1: x + 84, y1: 42, x2: x + 98, y2: 42, stroke: 'accent' })
    }
  })
  return {
    type: 'figure',
    id: 'road',
    title: 'The road to the next version',
    viewBox: { w: 400, h: 84 },
    alt: `${boxes.map(([a, b]) => `${a}: ${b}`).join('; ')}.`,
    shapes
  }
}

/** What holds up what: only when one thing holds at least two features. */
function holdupFigure(model) {
  const h = model.holdups[0]
  if (!h) {
    return null
  }
  const names = h.features
    .map((id) => model.byId[id]?.name)
    .filter(Boolean)
    .slice(0, 5)
  const height = 20 + names.length * 30
  const shapes = [
    { type: 'rect', x: 8, y: Math.max(10, height / 2 - 20), w: 120, h: 40, stroke: 'accent' },
    {
      type: 'text',
      x: 68,
      y: Math.max(10, height / 2 - 20) + 24,
      text: cell(h.blocker.id, 18),
      anchor: 'middle',
      fill: 'fg'
    }
  ]
  names.forEach((n, i) => {
    const y = 10 + i * 30
    shapes.push({ type: 'line', x1: 128, y1: height / 2, x2: 200, y2: y + 10, stroke: 'accent' })
    shapes.push({ type: 'rect', x: 200, y, w: 190, h: 22, stroke: 'fg' })
    shapes.push({
      type: 'text',
      x: 295,
      y: y + 15,
      text: cell(n, 28),
      anchor: 'middle',
      fill: 'fg'
    })
  })
  return {
    type: 'figure',
    id: 'holdups',
    title: 'What holds up what',
    viewBox: { w: 400, h: height + 10 },
    alt: `${h.blocker.id} holds up ${names.join(', ')}.`,
    shapes
  }
}

// ---------- the page ----------

function build(model, config, o) {
  const max = o.listMax
  const sections = []
  const sec = (id, title, prompt, blocks) =>
    sections.push({ id, title, prompt, optional: true, blocks })

  // 1. needs you
  sec(
    'needs',
    'Needs you',
    model.needs.length
      ? `${plural(model.needs.length, 'thing')} wait for you, the oldest first.${model.needsUnknown.length ? ` More may wait: ${needsUnknownText(model)}.` : ''}`
      : model.needsUnknown.length
        ? `Unknown: ${needsUnknownText(model)}.`
        : 'Nothing waits for you.',
    model.needs.length
      ? [
          {
            type: 'table',
            id: 'needs-list',
            columns: [
              { id: 'what', label: 'What', type: 'text' },
              { id: 'wait', label: 'Waiting', type: 'text' },
              { id: 'item', label: 'Where', type: 'text' }
            ],
            rows: model.needs
              .slice(0, max)
              .map((n) => [
                cell(n.text),
                n.waitingMinutes != null ? ageWords(n.waitingMinutes) : 'unknown',
                n.item || n.ref ? `the rich item ${String(n.item ?? n.ref).slice(0, 8)}` : 'here'
              ])
          },
          ...(model.needs.length > max
            ? [
                {
                  type: 'text',
                  id: 'needs-more',
                  markdown: `And ${model.needs.length - max} more, oldest first above.`
                }
              ]
            : [])
        ]
      : [
          {
            type: 'text',
            id: 'needs-none',
            markdown: model.needsUnknown.length
              ? `Unknown: what waits for you ${needsUnknownText(model)}.`
              : 'Nothing waits for you right now.'
          }
        ]
  )

  // 2. new since you looked
  const newsMd = model.news
    .slice(0, 12)
    .map(
      (n) =>
        `- ${n.text}${(n.items ?? []).length ? `\n${n.items.map((i) => `    - ${i}`).join('\n')}` : ''}`
    )
    .join('\n')
  sec(
    'news',
    'New since you looked',
    model.sincePrev
      ? `Compared with the page of ${day(model.sincePrev)} ${hhmm(model.sincePrev)}.`
      : 'There is no earlier page, so this is the last 24 hours.',
    [{ type: 'text', id: 'news-list', markdown: newsMd }]
  )

  // 3. features with colour
  const rows = model.features.map((f) => [
    cell(f.name, 80),
    colourText(f.colour),
    cell(f.reason, 150),
    forHow(model, f)
  ])
  const items = model.features.map((f) => {
    const md = [`${f.sentence}`]
    if (f.lanes.length) {
      md.push(
        `**Agents** (${f.lanes.length}${f.sleeping ? `, and ${f.sleeping} asleep` : ''})\n${listed(
          f.lanes.map((l) => `${l.name}: ${l.word}${l.doing ? `, ${cell(l.doing, 80)}` : ''}`),
          max
        )}`
      )
    } else if (f.sleeping) {
      md.push(`${f.sleeping} ${f.sleeping === 1 ? 'agent is' : 'agents are'} asleep.`)
    }
    if (f.open.length) {
      md.push(
        `**In work or in review** (${f.open.length})\n${listed(
          f.open.map((p) => `${p.sentence} (#${p.number})${p.draft ? ', draft' : ''}`),
          max
        )}`
      )
    }
    if (f.waiting.length) {
      md.push(
        `**Merged, not published** (${f.waiting.length})\n${listed(
          f.waiting.filter((c) => !c.technical).map((c) => `${c.sentence} (#${c.number})`),
          Math.min(max, 5),
          'in this feature'
        )}`
      )
    }
    return {
      id: f.id,
      title: `${f.name}: ${f.reason}`.slice(0, 120),
      blocks: [{ type: 'text', id: `${f.id}-detail`, markdown: md.join('\n\n') }]
    }
  })
  sec(
    'features',
    'Features',
    'One row per feature. Its colour is its worst state; an agent supplies facts, never a colour.',
    [
      {
        type: 'table',
        id: 'feature-table',
        columns: [
          { id: 'f', label: 'Feature', type: 'text' },
          { id: 'c', label: 'State', type: 'text' },
          { id: 'w', label: 'Why', type: 'text' },
          { id: 's', label: 'For', type: 'text' }
        ],
        rows
      },
      { type: 'accordion', id: 'feature-detail', items }
    ]
  )

  // 4. finished work
  const fin = []
  if (model.hasVersions) {
    fin.push(road(model))
    const hf = holdupFigure(model)
    if (hf) {
      fin.push(hf)
    }
    const acc = []
    const cutsShown = model.finished.cuts.slice(0, Math.max(o.versionsOpen, 2))
    for (const k of cutsShown) {
      const grp = groupedByFeature(k.changes, model, max)
      const id = `cut-${k.version.replace(/\W/g, '-')}`
      const total = k.changes.length + k.technicalCount
      const title = k.stopped
        ? `Version ${k.version} is stopped: ${k.stopped} (${total})`
        : `On its way: version ${k.version}, cut but not published (${total})`
      const head = k.stopped
        ? [
            `Version ${k.version} is stopped: ${k.stopped}. Its changes wait for the next version that is cut.`
          ]
        : []
      acc.push({
        id,
        title: title.slice(0, 120),
        blocks: [
          {
            type: 'text',
            id: `${id}-t`,
            markdown:
              [
                ...head,
                ...grp,
                ...(k.technicalCount
                  ? [`${plural(k.technicalCount, 'small technical change')} inside.`]
                  : [])
              ].join('\n\n') || 'Nothing listed.'
          }
        ]
      })
    }
    if (model.finished.noCut.length) {
      const nc = model.finished.noCut
      acc.push({
        id: 'no-cut',
        title: `Merged, in no version yet (${nc.filter((c) => !c.technical).length + nc.filter((c) => c.technical).length})`,
        blocks: [
          {
            type: 'text',
            id: 'no-cut-t',
            markdown: [
              ...groupedByFeature(
                nc.filter((c) => !c.technical),
                model,
                max
              ),
              `${plural(nc.filter((c) => c.technical).length, 'small technical change')} left out of the list.`
            ].join('\n\n')
          }
        ]
      })
    }
    const vers = model.finished.versions
    const open = vers.slice(0, o.versionsOpen)
    for (const v of open) {
      const note = v.note
        ? `How to try it: the notes and the try-out list are in issue #${v.note.number}.`
        : 'How to try it: there is no try-out list for this version.'
      const grp = groupedByFeature(v.changes, model, max)
      acc.push({
        id: `v-${v.track}-${v.version.replace(/\W/g, '-')}`,
        title: `${v.label}, published ${day(v.publishedAt)} (${v.changes.length + v.technicalCount})`,
        blocks: [
          {
            type: 'text',
            id: `v-${v.track}-${v.version.replace(/\W/g, '-')}-t`,
            markdown: [
              note,
              ...grp,
              ...(v.technicalCount
                ? [`${plural(v.technicalCount, 'small technical change')} left out of the list.`]
                : [])
            ].join('\n\n')
          }
        ]
      })
    }
    const olderCuts = model.finished.cuts.slice(cutsShown.length)
    const older = vers.slice(o.versionsOpen)
    if (older.length || olderCuts.length) {
      acc.push({
        id: 'older',
        title: `Older versions (${older.length + olderCuts.length})`,
        blocks: [
          {
            type: 'text',
            id: 'older-t',
            markdown: [
              ...olderCuts
                .slice(0, 30)
                .map(
                  (k) =>
                    `- ${k.version}, ${k.stopped ? 'stopped' : 'cut but not published'}: ${plural(k.changes.length + k.technicalCount, 'change')}`
                ),
              ...older
                .slice(0, 30)
                .map(
                  (v) =>
                    `- ${v.label}, ${day(v.publishedAt)}: ${plural(v.changes.length + v.technicalCount, 'change')}`
                )
            ].join('\n')
          }
        ]
      })
    }
    fin.push({
      type: 'accordion',
      id: 'finished-versions',
      items: acc,
      open: acc.length ? [acc[0].id] : []
    })
  } else {
    const grp = groupedByFeature(model.finished.merged, model, max)
    fin.push({
      type: 'text',
      id: 'finished-merged',
      markdown: grp.join('\n\n') || 'Nothing merged yet.'
    })
  }
  sec('finished', 'Finished work', 'By version, sorted by feature, in words for you.', fin)

  // 5. where it runs
  const runBlocks = [
    {
      type: 'table',
      id: 'runs',
      columns: [
        { id: 'c', label: 'Computer', type: 'text' },
        { id: 'v', label: 'Runs version', type: 'text' },
        { id: 'a', label: 'Reported', type: 'text' }
      ],
      rows: model.runs
        .slice(0, 40)
        .map((r) => [
          cell(r.name, 80),
          cell(r.version ?? 'unknown', 40),
          r.at ? `${ageWords(r.ageMinutes)} ago` : 'unknown'
        ])
    }
  ]
  const notes = []
  for (const t of model.tracks.slice(1)) {
    if (model.latest[t.id]) {
      notes.push(
        `${t.name}: ${model.latest[t.id].version} is the latest published. What each ${t.name.toLowerCase()} runs is unknown: nothing reports it.`
      )
    }
  }
  if (model.stale.length) {
    notes.push(`Facts missing or old: ${model.stale.map((s) => `${s.name} ${s.why}`).join('; ')}.`)
  }
  if (notes.length) {
    runBlocks.push({
      type: 'text',
      id: 'runs-notes',
      markdown: notes.map((n) => `- ${n}`).join('\n')
    })
  }
  sec('runs', 'Where it runs', 'The version each computer reports now.', runBlocks)

  const counts = model.counts.colours
  const summary = cell(
    `${model.needs.length ? `${plural(model.needs.length, 'thing')} need you. ` : model.needsUnknown.length ? 'What needs you is unknown. ' : 'Nothing needs you. '}${counts.red} red, ${counts.amber} amber, ${counts.blue} blue, ${counts.green} green. ${model.finished.unreleased.length} merged, not published${model.finished.uncertain.length ? `, ${model.finished.uncertain.length} more not counted (release history unreadable)` : ''}.`,
    190
  )
  return { title: `${model.project} status`, summary, surface: { kind: 'interview', sections } }
}

/** A text, accordion or tabs block takes no id; a table needs a title. Everything else is left as written. */
/** A text block holds at most 8 KiB: a longer one becomes several, split between paragraphs. */
function splitLong(blocks, cap = 7000) {
  const bytes = (t) => Buffer.byteLength(t)
  const out = []
  for (const b of blocks) {
    if (b.type !== 'text' || bytes(b.markdown) <= cap) {
      out.push(b)
      continue
    }
    let cur = ''
    const push = () => {
      if (cur) {
        out.push({ type: 'text', markdown: cur })
      }
      cur = ''
    }
    for (let para of b.markdown.split('\n\n')) {
      // a paragraph over the cap is cut into pieces, never dropped
      while (bytes(para) > cap) {
        const cps = [...para]
        let n = Math.min(cps.length, cap)
        while (bytes(cps.slice(0, n).join('')) > cap) {
          n = Math.floor(n * 0.9)
        }
        push()
        out.push({ type: 'text', markdown: cps.slice(0, n).join('') })
        para = cps.slice(n).join('')
      }
      if (cur && bytes(cur) + bytes(para) + 2 > cap) {
        push()
      }
      cur = cur ? `${cur}\n\n${para}` : para
    }
    push()
  }
  return out
}

/** An accordion with no item, or tabs with no tab, fail the page check: they are left out. Then long text is split. */
const tidy = (blocks) =>
  splitLong(
    blocks.filter(
      (b) =>
        !(b.type === 'accordion' && !b.items?.length) && !(b.type === 'tabs' && !b.tabs?.length)
    )
  )

function normalise(doc) {
  doc = redactDeep(doc)
  const fix = (b) => {
    if (['text', 'accordion', 'tabs'].includes(b.type)) {
      delete b.id
    }
    if (b.type === 'table' && !b.title) {
      b.title =
        {
          'needs-list': 'What waits for you',
          'feature-table': 'The features',
          runs: 'The computers'
        }[b.id] ?? 'Table'
    }
    for (const i of b.items ?? []) {
      ;(i.blocks ?? []).forEach(fix)
      i.blocks = tidy(i.blocks ?? [])
    }
    for (const t of b.tabs ?? []) {
      ;(t.blocks ?? []).forEach(fix)
      t.blocks = tidy(t.blocks ?? [])
    }
  }
  for (const s of doc.surface.sections) {
    ;(s.blocks ?? []).forEach(fix)
    s.blocks = tidy(s.blocks ?? [])
    // the check refuses a section with no block
    if (s.blocks.length === 0) {
      s.blocks = [{ type: 'text', markdown: 'Nothing to show yet.' }]
    }
  }
  return doc
}

const size = (doc) => Buffer.byteLength(JSON.stringify(doc))

/** The last resort: a section still over its limits loses its last blocks (or accordion items), and says how many. */
function clip(doc, byteCap, blockCap) {
  for (const s of doc.surface.sections) {
    let cut = 0
    const over = () => blocksOf(s) > blockCap - 1 || size(s) > byteCap - 400
    while (over() && s.blocks.length) {
      const last = s.blocks.at(-1)
      if (last.items?.length > 1) {
        last.items.pop()
      } else {
        s.blocks.pop()
      }
      cut += 1
    }
    if (cut) {
      s.blocks.push({
        type: 'text',
        markdown: `The rest did not fit this section (${cut} ${cut === 1 ? 'part' : 'parts'} left out).`
      })
    }
  }
  return doc
}
const blocksOf = (s) =>
  (s.blocks ?? []).reduce(
    (n, b) => n + 1 + (b.items ? b.items.reduce((m, i) => m + (i.blocks?.length ?? 0), 0) : 0),
    0
  )

/** The page as a rich item file body (without scope). Folds until every section fits 64 blocks and 48 KiB. */
export function renderPage(model, config) {
  const lim = config.limits ?? {}
  const byteCap = lim.bytes ?? 46000
  const blockCap = lim.blocks_per_section ?? 60
  let o = { listMax: lim.list ?? 10, versionsOpen: lim.versions_open ?? 3 }
  let doc = normalise(build(model, config, o))
  for (let i = 0; i < 12; i++) {
    // the limits are per section (48 KiB, 64 blocks); the whole page may be up to 256 KiB
    const over =
      size(doc) > 250000 ||
      doc.surface.sections.some((s) => blocksOf(s) > blockCap || size(s) > byteCap)
    if (!over) {
      break
    }
    if (o.versionsOpen > 1) {
      o = { ...o, versionsOpen: o.versionsOpen - 1 }
    } else if (o.listMax > 3) {
      o = { ...o, listMax: o.listMax - 2 }
    } else {
      break
    }
    doc = normalise(build(model, config, o))
  }
  // A status page the project republishes: pinned in the owner's To read column, one per project (hosts with item.reading.v1).
  const living = config.page?.living === false ? {} : { living: true }
  return { doc: { ...clip(doc, byteCap, blockCap), ...living }, folded: o }
}

// ---------- explain one feature ----------

export function renderExplain(model, featureId, config) {
  const f =
    model.byId[featureId] ??
    model.features.find((x) => x.name.toLowerCase() === String(featureId).toLowerCase())
  if (!f) {
    throw new Error(
      `no feature "${featureId}"; the features are: ${model.features.map((x) => x.id).join(', ')}`
    )
  }
  const max = config.limits?.list ?? 10
  const how = f.shipped
    .filter((c) => c.try)
    .slice(0, 5)
    .map((c) => `${c.sentence.replace(/[.\s]+$/, '')}: ${c.try}`)
  const latest = f.shipped.filter((c) => !c.technical).slice(0, max)
  const sections = [
    {
      id: 'what',
      title: `What ${f.name} is`,
      prompt: f.sentence,
      optional: true,
      blocks: [
        { type: 'text', id: 'what-t', markdown: f.sentence },
        {
          type: 'figure',
          id: 'pipe',
          title: 'Where its changes are',
          viewBox: { w: 400, h: 84 },
          alt: `${f.open.length} in work, ${f.waiting.length} merged and not published, ${f.shipped.length} published.`,
          shapes: [
            ['In work', f.open.length],
            ['Merged, not published', f.waiting.length],
            ['Published', f.shipped.length]
          ].flatMap(([a, n], i) => [
            {
              type: 'rect',
              x: 8 + i * 130,
              y: 20,
              w: 110,
              h: 44,
              stroke: i === 1 && n > 0 ? 'accent' : 'fg'
            },
            { type: 'text', x: 63 + i * 130, y: 38, text: a, anchor: 'middle', fill: 'fg' },
            { type: 'text', x: 63 + i * 130, y: 54, text: String(n), anchor: 'middle', fill: 'fg' },
            ...(i < 2
              ? [
                  {
                    type: 'line',
                    x1: 118 + i * 130,
                    y1: 42,
                    x2: 138 + i * 130,
                    y2: 42,
                    stroke: 'accent'
                  }
                ]
              : [])
          ])
        }
      ]
    },
    {
      id: 'stands',
      title: 'Where it stands',
      prompt: `${colourText(f.colour)}, ${f.since ? `for ${forHow(model, f)}` : 'seen first on this page'}.`,
      optional: true,
      blocks: [
        {
          type: 'text',
          id: 'stands-t',
          markdown:
            f.reasons
              .slice(0, 12)
              .map((r) => `- ${colourText(r.colour)}: ${r.reason}`)
              .join('\n') + (f.reasons.length > 12 ? `\n- and ${f.reasons.length - 12} more` : '')
        }
      ]
    },
    {
      id: 'use',
      title: 'How to use it',
      prompt: 'From the notes of the versions it is in.',
      optional: true,
      blocks: [
        {
          type: 'text',
          id: 'use-t',
          markdown: how.length
            ? how.map((h) => `- ${h}`).join('\n')
            : 'No steps are written down for this feature yet. The try-out list of the next version is the place.'
        }
      ]
    },
    {
      id: 'open',
      title: 'What is open',
      prompt: 'In work, in review, merged and not published.',
      optional: true,
      blocks: [
        {
          type: 'text',
          id: 'open-t',
          markdown:
            [
              f.open.length
                ? `**In work or in review** (${f.open.length})\n${listed(
                    f.open.map((p) => `${p.sentence} (#${p.number})`),
                    max
                  )}`
                : '',
              f.waiting.length
                ? `**Merged, not published** (${f.waiting.length})\n${listed(
                    f.waiting
                      .filter((c) => !c.technical)
                      .map((c) => `${c.sentence} (#${c.number})`),
                    max
                  )}`
                : '',
              latest.length
                ? `**Recently published** (${f.shipped.length})\n${listed(
                    latest.map((c) => `${c.sentence} (#${c.number})`),
                    max
                  )}`
                : ''
            ]
              .filter(Boolean)
              .join('\n\n') || 'Nothing is open.'
        }
      ]
    }
  ]
  const lim = config.limits ?? {}
  return clip(
    normalise({
      title: `${f.name}: where it stands`,
      summary: cell(`${colourText(f.colour)}. ${f.reason}`, 190),
      surface: { kind: 'interview', sections }
    }),
    lim.bytes ?? 46000,
    lim.blocks_per_section ?? 60
  )
}

export { cmpVersion }
