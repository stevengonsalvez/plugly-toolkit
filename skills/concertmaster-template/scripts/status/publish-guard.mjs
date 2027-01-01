// publish-guard.mjs: one publish of one page at a time. A lock file holds the process id of its owner; a lock whose owner
// is gone is taken over, one whose owner lives refuses the second run.
import { openSync, closeSync, writeSync, readFileSync, unlinkSync } from 'node:fs'

export function pidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) {
    return false
  }
  try {
    process.kill(pid, 0)
    return true
  } catch (e) {
    return e.code === 'EPERM'
  }
}

/** Runs `fn` while `file` is locked. Throws when another live process holds it. */
export async function withLock(file, fn) {
  let fd = null
  for (let attempt = 0; attempt < 2 && fd === null; attempt++) {
    try {
      fd = openSync(file, 'wx')
    } catch (e) {
      if (e.code !== 'EEXIST') {
        throw e
      }
      const owner = Number.parseInt(readFileSync(file, 'utf8'), 10)
      if (pidAlive(owner)) {
        throw new Error(
          `another run is publishing this page (process ${owner}); try again when it is done`
        )
      }
      unlinkSync(file)
    }
  }
  if (fd === null) {
    throw new Error('could not take the publish lock')
  }
  try {
    writeSync(fd, String(process.pid))
    closeSync(fd)
    return await fn()
  } finally {
    try {
      unlinkSync(file)
    } catch {
      // already gone
    }
  }
}
