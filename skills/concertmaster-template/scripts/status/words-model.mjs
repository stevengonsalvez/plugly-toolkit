// words-model.mjs: one call of the words model. It runs in its own empty folder, is stopped at a deadline, rejects on a
// process or stdin error, and leaves no folder behind.
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** The reply text of `bin args` fed `prompt` on stdin. */
export async function askModel({ bin, args, prompt, timeoutMs }) {
  const root = mkdtempSync(join(tmpdir(), 'cm-words-'))
  let child = null
  let exited = Promise.resolve()
  try {
    return await new Promise((resolve, reject) => {
      child = spawn(bin, args, { cwd: root, stdio: ['pipe', 'pipe', 'pipe'] })
      exited = new Promise((done) => {
        child.once('close', done)
        child.once('error', done)
      })
      let out = ''
      let err = ''
      const timer = setTimeout(() => {
        child.kill('SIGTERM')
        reject(new Error(`the model did not answer within ${Math.round(timeoutMs / 1000)} s`))
      }, timeoutMs)
      const fail = (e) => {
        clearTimeout(timer)
        reject(
          e.code === 'ENOENT'
            ? new Error(
                `the model command "${bin}" was not found; set words.command in features.yaml`
              )
            : e
        )
      }
      child.stdout.on('data', (d) => {
        out += d
      })
      child.stderr.on('data', (d) => {
        err += d
      })
      child.once('error', fail)
      child.stdin.on('error', fail)
      child.once('close', (code) => {
        clearTimeout(timer)
        if (code === 0) {
          resolve(out)
        } else {
          reject(new Error(err.slice(0, 300) || `exit ${code}`))
        }
      })
      child.stdin.end(prompt)
    })
  } finally {
    if (child && child.exitCode === null && child.signalCode === null) {
      child.kill('SIGKILL')
      await Promise.race([exited, sleep(5000)])
    }
    rmSync(root, { recursive: true, force: true })
  }
}
