// page-chat.mjs: the short form of the status page, as text for the chat. Pure.
import { ageWords } from './model.mjs'
import { cell, counted, hhmm, forHow, MARK } from './page-text.mjs'

// ---------- the chat form ----------

/** What is said about the owner's list: unknown, not empty, while the ledger or the items could not be read. */
export const needsUnknownText = (model) =>
  model.needsUnknown.length
    ? `could not be read, or is out of date (${model.needsUnknown.join(', ')})`
    : ''

export function renderChat(model, _config) {
  const L = []
  L.push(`${model.project} status, ${hhmm(model.at, model.timezone)}`)
  L.push('')
  L.push(
    model.needs.length
      ? `NEEDS YOU (${model.needs.length})${model.needsUnknown.length ? `, and more unknown: ${needsUnknownText(model)}` : ''}`
      : model.needsUnknown.length
        ? `NEEDS YOU: unknown, ${needsUnknownText(model)}`
        : 'NEEDS YOU: no question to this session'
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
      `Merged and not published: ${counted(n, model.finished.partial)}${cutParts.length ? ` (${cutParts.join(', ')}${model.finished.noCut.length ? `, ${model.finished.noCut.length} in no version` : ''})` : ''}`
    )
    L.push(...model.finished.gaps)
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
