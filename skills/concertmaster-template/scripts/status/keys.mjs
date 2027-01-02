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
