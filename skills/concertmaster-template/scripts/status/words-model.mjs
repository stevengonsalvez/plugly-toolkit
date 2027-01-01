// words-model.mjs: one call of the words model. It runs in its own empty folder, is stopped at a deadline, rejects on a
// process or stdin error, and leaves no folder behind.
import { spawn, spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** Stops the child and what it started: its whole process group where there is one, its process tree on Windows. */
function stopTree(child, signal) {
  try {
    if (process.platform === 'win32') {
      spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], { stdio: 'ignore' })
    } else {
      process.kill(-child.pid, signal)
    }
  } catch {
    child.kill(signal)
  }
}

/** The reply text of `bin args` fed `prompt` on stdin. */
export async function askModel({ bin, args, prompt, timeoutMs }) {
  const root = mkdtempSync(join(tmpdir(), 'cm-words-'))
  let child = null
  let exited = Promise.resolve()
  try {
    return await new Promise((resolve, reject) => {
      // Its own process group, so a wrapper that starts the real model is stopped with it.
      child = spawn(bin, args, {
        cwd: root,
        stdio: ['pipe', 'pipe', 'pipe'],
        detached: process.platform !== 'win32'
      })
      exited = new Promise((done) => {
        child.once('close', done)
        child.once('error', done)
      })
      let out = ''
      let err = ''
      const timer = setTimeout(() => {
        stopTree(child, 'SIGKILL')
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
    // Whatever the model started goes with it, whether or not the model itself has ended.
    if (child) {
      stopTree(child, 'SIGKILL')
      await Promise.race([exited, sleep(5000)])
    }
    rmSync(root, { recursive: true, force: true })
  }
}
