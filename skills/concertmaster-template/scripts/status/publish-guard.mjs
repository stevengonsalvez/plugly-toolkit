// publish-guard.mjs: one publish of one page at a time. The lock is a folder made with mkdir, which only one run can do.
// A lock left behind is never taken over by a script: the message says who held it and since when, and how to remove it.
import { mkdirSync, writeFileSync, readFileSync, rmSync } from 'node:fs'
import { join } from 'node:path'

function holder(lock) {
  try {
    const { pid, at } = JSON.parse(readFileSync(join(lock, 'owner'), 'utf8'))
    return `process ${pid} since ${at}`
  } catch {
    return 'a run that has not written its name yet'
  }
}

/** Runs `fn` while `lock` (a folder path) is held. Throws when it is held already. */
export async function withLock(lock, fn) {
  try {
    mkdirSync(lock)
  } catch (e) {
    if (e.code === 'EEXIST') {
      throw new Error(
        `the publish lock ${lock} is held by ${holder(lock)}. If that run is gone, remove the folder by hand: rm -r ${lock}`
      )
    }
    throw e
  }
  try {
    writeFileSync(
      join(lock, 'owner'),
      JSON.stringify({ pid: process.pid, at: new Date().toISOString() })
    )
    return await fn()
  } finally {
    rmSync(lock, { recursive: true, force: true })
  }
}
