// page-text.mjs: the small pieces the page, the chat form and the drawings share. Pure.
import { ageWords } from './model.mjs'

export const MARK = { red: '🔴', amber: '🟠', blue: '🔵', green: '🟢', grey: '⚪' }
export const WORD = { red: 'Red', amber: 'Amber', blue: 'Blue', green: 'Green', grey: 'Grey' }
export const colourText = (c) => `${MARK[c]} ${WORD[c]}`

export const cell = (s, n = 200) => {
  const t = String(s ?? '')
    .replace(/\s+/g, ' ')
    .trim()
  return t.length > n ? `${t.slice(0, n - 1)}…` : t
}
export const plural = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`
export const hhmm = (iso) => `${iso.slice(11, 16)} UTC`
export const day = (iso) => iso.slice(0, 10)
export const forHow = (model, f) =>
  f.since ? ageWords(Math.round((Date.parse(model.at) - Date.parse(f.since)) / 60000)) : ''

/** The one line of a change: what you get, then its number. */
export const line = (c) =>
  `${c.sentence.replace(/[.\s]+$/, '')}${c.guessed ? ' (placed by a guess)' : ''} (#${c.number}${(c.alsoIn ?? []).length ? `, also in ${c.alsoIn.join(' and ')}` : ''})${c.try ? ` Try it: ${c.try.replace(/[.\s]+$/, '')}.` : ''}`

export function listed(items, max, rest) {
  const shown = items.slice(0, max)
  const out = shown.map((s) => `- ${s}`)
  if (items.length > shown.length) {
    out.push(`- and ${items.length - shown.length} more${rest ? ` ${rest}` : ''}`)
  }
  return out.join('\n')
}

/** Changes of one feature, grouped, as markdown: a bold feature name, then its lines. */
export function groupedByFeature(changes, model, max) {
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
