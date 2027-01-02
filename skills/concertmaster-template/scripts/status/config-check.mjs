// config-check.mjs: what of features.yaml must hold before anything is collected, and the message when it does not.
const SLUG = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/

/** What a collection needs: the main repository as owner/name. A sentence, or null. */
export function repoProblem(config) {
  const slug = config?.repos?.[0]?.slug
  return typeof slug === 'string' && SLUG.test(slug)
    ? null
    : 'features.yaml: repos[0].slug must be owner/name'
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
