// words-reply.mjs: what of a model's reply is taken as words for changes. Only a change of the batch that was asked about,
// and only its own fields: a reply that names another number, or carries anything else, is dropped.
import { mdSafe } from './redact.mjs'

/** The entries of `reply` for the numbers in `numbers`, as { [number]: { sentence, try, feature, at } }. */
export function wordsFromReply(reply, numbers, featureIds, at) {
  const m = /\[[\s\S]*\]/.exec(String(reply ?? ''))
  let arr = []
  try {
    arr = m ? JSON.parse(m[0]) : []
  } catch {
    arr = []
  }
  const asked = new Set(numbers)
  const out = {}
  const clean = (t) => mdSafe(t.replace(/\u2014/g, ',').trim()).slice(0, 200)
  for (const a of Array.isArray(arr) ? arr : []) {
    if (
      !a ||
      !Number.isInteger(a.number) ||
      !asked.has(a.number) ||
      typeof a.sentence !== 'string' ||
      !a.sentence.trim()
    ) {
      continue
    }
    out[a.number] = {
      sentence: clean(a.sentence),
      try: typeof a.try === 'string' ? clean(a.try) : null,
      feature: featureIds.includes(a.feature) ? a.feature : null,
      at
    }
  }
  return out
}
