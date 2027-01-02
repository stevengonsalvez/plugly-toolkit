// page.mjs: the pure writer of /cm-status. A model (model.mjs) in, a rich item page, a chat text or an explainer out.
// No network, no clock, no project names. Words are for the owner: a change is what you get, then its number; no
// codes, no legend. Limits of a rich item (48 KiB and 64 blocks per section, table cells up to 200 characters) are
// kept by folding older versions and stopping lists at the configured length with a total.
import { refOf } from './keys.mjs'
import { cmpVersion } from './model.mjs'
import { redactDeep } from './redact.mjs'

import { cell, colourText, counted, plural, forHow, listed } from './page-text.mjs'
import { renderChat } from './page-chat.mjs'
import {
  needsSection,
  newsSection,
  featuresSection,
  finishedSection,
  runsSection
} from './page-sections.mjs'

export { colourText, renderChat }

// ---------- the page ----------

function build(model, config, o) {
  const max = o.listMax
  const sections = [
    needsSection(model, max),
    newsSection(model),
    featuresSection(model, max),
    finishedSection(model, o),
    runsSection(model)
  ]

  const counts = model.counts.colours
  const summary = cell(
    `${model.needs.length ? `${plural(model.needs.length, 'thing')} need you. ` : model.needsUnknown.length ? 'What needs you is unknown. ' : 'No question to this session. '}${counts.red} red, ${counts.amber} amber, ${counts.blue} blue, ${counts.green} green. ${model.finished.partial && !model.finished.unreleased.length ? 'Merged, not published: unknown' : `${counted(model.finished.unreleased.length, model.finished.partial)} merged, not published`}${model.finished.uncertain.length ? `, ${model.finished.uncertain.length} more not counted (release history unreadable)` : ''}.`,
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
          alt: `${counted(f.open.length, f.unread)} in work, ${counted(f.waiting.length, f.unsure > 0 || f.unread)} merged and not published, ${counted(f.shipped.length, f.unread)} published.`,
          shapes: [
            ['In work', counted(f.open.length, f.unread)],
            ['Merged, not published', counted(f.waiting.length, f.unsure > 0 || f.unread)],
            ['Published', counted(f.shipped.length, f.unread)]
          ].flatMap(([a, n], i) => [
            {
              type: 'rect',
              x: 8 + i * 130,
              y: 20,
              w: 110,
              h: 44,
              stroke: i === 1 && f.waiting.length > 0 ? 'accent' : 'fg'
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
                    f.open.map((p) => `${p.sentence} (${refOf(p)})`),
                    max
                  )}`
                : '',
              f.unread
                ? 'GitHub could not be read for this feature, so what is in work or not published is unknown.'
                : '',
              f.unsure
                ? `${plural(f.unsure, 'merged change')} cannot be placed: the release history could not be read.`
                : '',
              f.waiting.length
                ? `**Merged, not published** (${f.waiting.length})\n${listed(
                    f.waiting
                      .filter((c) => !c.technical)
                      .map((c) => `${c.sentence} (${refOf(c)})`),
                    max
                  )}`
                : '',
              latest.length
                ? `**Recently published** (${f.shipped.length})\n${listed(
                    latest.map((c) => `${c.sentence} (${refOf(c)})`),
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
