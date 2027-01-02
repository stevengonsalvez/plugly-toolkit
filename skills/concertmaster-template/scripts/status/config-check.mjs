// config-check.mjs: what of features.yaml must hold before anything is collected, and the message when it does not.
const SLUG = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/

const isSlug = (v) => typeof v === 'string' && SLUG.test(v)

/** What a collection needs: the repositories as owner/name, the first one the main one, and features that name only those. A sentence, or null. */
export function repoProblem(config) {
  const repos = Array.isArray(config?.repos) ? config.repos : []
  const bad = repos.length ? repos.findIndex((r) => !isSlug(r?.slug)) : 0
  if (bad >= 0) {
    return `features.yaml: repos[${bad}].slug must be owner/name`
  }
  const slugs = repos.map((r) => r.slug)
  if (new Set(slugs.map((s) => s.toLowerCase())).size !== slugs.length) {
    return 'features.yaml: repos names one repository twice'
  }
  for (const [i, r] of repos.entries()) {
    const required = r.required_checks
    if (required !== undefined && !(Array.isArray(required) && required.every((n) => typeof n === 'string'))) {
      return `features.yaml: repos[${i}].required_checks must be a list of check names`
    }
  }
  const tracks = (config.versions?.tracks ?? []).map((t) => t.id)
  const twice = tracks.find((id, i) => tracks.indexOf(id) !== i)
  if (twice !== undefined) {
    return `features.yaml: versions.tracks names the track ${twice} twice`
  }
  const known = new Set(slugs.map((s) => s.toLowerCase()))
  for (const f of config.features ?? []) {
    if (f.repos !== undefined && !(Array.isArray(f.repos) && f.repos.every((s) => known.has(String(s).toLowerCase())))) {
      return `features.yaml: the repos of feature ${f.id} must be a list of slugs from repos`
    }
  }
  return null
}

/** `project.timezone` cuts every time on the page, so it must be a zone the runtime knows. A sentence, or null. */
export function timezoneProblem(config) {
  const timeZone = config?.project?.timezone
  if (timeZone === undefined || timeZone === null) {
    return null
  }
  try {
    new Intl.DateTimeFormat('en-GB', { timeZone })
    return null
  } catch {
    return 'features.yaml: project.timezone must be a time zone name such as UTC or Europe/Paris'
  }
}

/** What the words command needs. A sentence naming the first thing wrong, or null. */
export function wordsProblem(config) {
  const batch = config.words?.batch
  if (batch !== undefined && !(Number.isInteger(batch) && batch > 0)) {
    return 'features.yaml: words.batch must be a whole number above 0'
  }
  const wait = config.words?.timeout_seconds
  if (wait !== undefined && !(Number.isInteger(wait) && wait > 0)) {
    return 'features.yaml: words.timeout_seconds must be a whole number above 0'
  }
  return null
}
