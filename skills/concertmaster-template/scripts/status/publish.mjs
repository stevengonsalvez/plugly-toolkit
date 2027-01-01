// publish.mjs: what `plugly item publish --json` answered. The answer of a real publish (fixtures/publish-answer.json,
// ids made up) carries the item as result.ref.itemId and its revision as result.revision. No id is an error, never a
// silent skip: without it the next publish would start a second page.
export function readPublished(answer) {
  const r = answer?.result ?? {}
  const itemId = r.ref?.itemId ?? r.itemId ?? r.item?.itemId ?? null
  const revision = r.revision ?? r.ref?.revision ?? r.item?.revision ?? r.currentRevision ?? null
  if (answer?.ok === false || !itemId) {
    throw new Error(
      `publish gave no item id; the page may exist, so check \`item list\` before publishing again: ${JSON.stringify(answer).slice(0, 300)}`
    )
  }
  return { itemId, revision }
}
