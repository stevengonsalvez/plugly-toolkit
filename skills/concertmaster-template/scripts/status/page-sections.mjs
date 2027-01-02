// page-sections.mjs: one writer per section of the status page (page.mjs puts them together). Pure.
import { refOf } from './keys.mjs'
import { ageWords } from './model.mjs'
import {
  cell,
  colourText,
  plural,
  hhmm,
  day,
  forHow,
  listed,
  groupedByFeature
} from './page-text.mjs'
import { needsUnknownText } from './page-chat.mjs'
import { road, holdupFigure } from './page-figures.mjs'

const sec = (id, title, prompt, blocks) => ({ id, title, prompt, optional: true, blocks })

export function needsSection(model, max) {
  return sec(
    'needs',
    'Needs you',
    model.needs.length
      ? `${plural(model.needs.length, 'thing')} wait for you, the oldest first.${model.needsUnknown.length ? ` More may wait: ${needsUnknownText(model)}.` : ''}`
      : model.needsUnknown.length
        ? `Unknown: ${needsUnknownText(model)}.`
        : 'No question to this session.',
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
              : 'No question to this session right now.'
          }
        ]
  )
}

export function newsSection(model) {
  const newsMd = model.news
    .slice(0, 12)
    .map(
      (n) =>
        `- ${n.text}${(n.items ?? []).length ? `\n${n.items.map((i) => `    - ${i}`).join('\n')}` : ''}`
    )
    .join('\n')
  return sec(
    'news',
    'New since you looked',
    model.sincePrev
      ? `Compared with the page of ${day(model.sincePrev, model.timezone)} ${hhmm(model.sincePrev, model.timezone)}.`
      : 'There is no earlier page, so this is the last 24 hours.',
    [{ type: 'text', id: 'news-list', markdown: newsMd }]
  )
}

function featureDetails(model, max) {
  return model.features.map((f) => {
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
          f.open.map((p) => `${p.sentence} (${refOf(p)})${p.draft ? ', draft' : ''}`),
          max
        )}`
      )
    }
    if (f.waiting.length) {
      md.push(
        `**Merged, not published** (${f.waiting.length})\n${listed(
          f.waiting.filter((c) => !c.technical).map((c) => `${c.sentence} (${refOf(c)})`),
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
}

export function featuresSection(model, max) {
  const rows = model.features.map((f) => [
    cell(f.name, 80),
    colourText(f.colour),
    cell(f.reason, 150),
    forHow(model, f)
  ])
  const items = featureDetails(model, max)
  // an accordion holds 12 items at most: a dozen features and the Not sorted row take two
  const details = []
  for (let i = 0; i < items.length; i += 12) {
    details.push({ type: 'accordion', items: items.slice(i, i + 12) })
  }
  return sec(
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
      ...details
    ]
  )
}

function cutItem(k, model, max) {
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
  return {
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
  }
}

function noCutItem(model, max) {
  const nc = model.finished.noCut
  return {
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
  }
}

function versionItem(v, model, max) {
  const note = v.note
    ? `How to try it: the notes and the try-out list are in issue ${refOf(v.note)}.`
    : 'How to try it: there is no try-out list for this version.'
  const grp = groupedByFeature(v.changes, model, max)
  return {
    id: `v-${v.track}-${v.version.replace(/\W/g, '-')}`,
    title: `${v.label}, published ${day(v.publishedAt, model.timezone)} (${v.changes.length + v.technicalCount})`,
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
  }
}

// what did not get an item of its own, folded into one
function olderItem(olderCuts, older, timezone) {
  return {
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
                `- ${v.label}, ${day(v.publishedAt, timezone)}: ${plural(v.changes.length + v.technicalCount, 'change')}`
            )
        ].join('\n')
      }
    ]
  }
}

function versionItems(model, o) {
  const max = o.listMax
  const acc = []
  const cutsShown = model.finished.cuts.slice(0, Math.max(o.versionsOpen, 2))
  for (const k of cutsShown) {
    acc.push(cutItem(k, model, max))
  }
  if (model.finished.noCut.length) {
    acc.push(noCutItem(model, max))
  }
  const vers = model.finished.versions
  const open = vers.slice(0, o.versionsOpen)
  for (const v of open) {
    acc.push(versionItem(v, model, max))
  }
  const olderCuts = model.finished.cuts.slice(cutsShown.length)
  const older = vers.slice(o.versionsOpen)
  if (older.length || olderCuts.length) {
    acc.push(olderItem(olderCuts, older, model.timezone))
  }
  return acc
}

export function finishedSection(model, o) {
  const max = o.listMax
  const fin = []
  if (model.hasVersions) {
    fin.push(road(model))
    const hf = holdupFigure(model)
    if (hf) {
      fin.push(hf)
    }
    const acc = versionItems(model, o)
    fin.push({
      type: 'accordion',
      id: 'finished-versions',
      items: acc,
      open: acc.length ? [acc[0].id] : []
    })
    // what a repository with no version track shipped by merging is in no version: it has its own list
    const shipped = groupedByFeature(model.finished.byMerge, model, max)
    if (model.finished.byMergeTechnical) {
      shipped.push(`${plural(model.finished.byMergeTechnical, 'small technical change')} left out of the list.`)
    }
    if (shipped.length) {
      fin.push({
        type: 'text',
        id: 'finished-by-merging',
        markdown: ['**Shipped by merging**', ...shipped].join('\n\n')
      })
    }
  } else {
    const grp = groupedByFeature(model.finished.merged, model, max)
    const technical = model.finished.mergedTechnical
    if (technical) {
      grp.push(`${plural(technical, 'small technical change')} left out of the list.`)
    }
    fin.push({
      type: 'text',
      id: 'finished-merged',
      markdown: grp.join('\n\n') || 'Nothing merged yet.'
    })
  }
  const problems = [...model.finished.branchProblems, ...model.finished.noteProblems]
  if (problems.length) {
    fin.push({
      type: 'text',
      id: 'finished-notes',
      markdown: problems.map((n) => `- ${n}`).join('\n')
    })
  }
  return sec('finished', 'Finished work', 'By version, sorted by feature, in words for you.', fin)
}

export function runsSection(model) {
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
  return sec('runs', 'Where it runs', 'The version each computer reports now.', runBlocks)
}
