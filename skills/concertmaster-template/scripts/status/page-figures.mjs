// page-figures.mjs: the two drawings of the page (the road to the next version, and what holds a feature up). Pure.
import { cell, plural } from './page-text.mjs'

// ---------- the drawing: the road to the next version ----------

export function road(model) {
  const inWork = model.features.reduce((n, f) => n + f.open.length, 0)
  const waiting = model.finished.unreleased.length
  const latest = model.tracks.map((t) => model.latest[t.id]).find(Boolean)
  const onIt = latest ? model.runs.filter((r) => r.version === latest.version).length : 0
  const boxes = [
    ['In work', plural(inWork, 'change')],
    [
      'Merged',
      model.finished.partial
        ? waiting
          ? `${waiting}+ not published`
          : 'count unknown'
        : `${waiting} not published`
    ],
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
export function holdupFigure(model) {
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
