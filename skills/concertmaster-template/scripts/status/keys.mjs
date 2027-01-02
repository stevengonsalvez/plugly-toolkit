// keys.mjs: pull request and issue numbers repeat between repositories, so every key of a change or an issue holds the
// repository. A collected item carries `repo` (owner/name) only when it is not of the first repository of features.yaml.

export const mainRepo = (config) => config?.repos?.[0]?.slug ?? ''

export const keyOf = (item, main) => `${item.repo ?? main}#${item.number}`

/** What was stored before the repository was in the key (`12`, `check:12`, `fault:12`) is of the first repository. */
export const storedKey = (key, main) =>
  String(key).replace(/^((?:check|fault):)?(\d+)$/, (_, kind, n) => `${kind ?? ''}${main}#${n}`)

/** How the page names a change: `#12`, and `name#12` for a repository other than the first one. */
export const refOf = (item) =>
  item.repo ? `${item.repo.split('/')[1]}#${item.number}` : `#${item.number}`

/** The `repo` of what belongs to an entry of repos: nothing for the first one. */
export const tagOf = (config, slug) =>
  slug && slug.toLowerCase() !== mainRepo(config).toLowerCase() ? slug : undefined

/** A version track belongs to the entry of repos it names; one that names none of them (a releases repository) to the first. */
export const trackRepo = (config, track) =>
  tagOf(
    config,
    config?.repos?.find((r) => r.slug?.toLowerCase() === String(track.repo).toLowerCase())?.slug
  )

/** The required checks of a repository: its own `required_checks`, else `checks.required`. */
export const requiredOf = (config, tag) =>
  config?.repos?.find((r) => r.slug === (tag ?? mainRepo(config)))?.required_checks ??
  config?.checks?.required ??
  []

/** The name of a source of facts: `github`, and `github owner/name` for a repository other than the first. */
export const sourceName = (kind, tag) => (tag ? `${kind} ${tag}` : kind)
