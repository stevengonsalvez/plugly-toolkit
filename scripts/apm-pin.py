#!/usr/bin/env python3
"""Pin every dependency in an apm manifest, or check that every dependency is pinned.

Usage: apm-pin.py apm.yml ~/.apm/apm.lock.yaml   pin third-party entries to the commit apm resolved for them
       apm-pin.py --check apm.yml                fail unless every entry is pinned to a full commit sha and own plugins are current
       apm-pin.py --check --wrapper apm/apm.yml  same, but the wrapper's one own-root entry may stay unpinned: fleet-install
                                                 pins it to the commit being installed (a file cannot name its own commit)

Entries under stevengonsalvez/plugly-toolkit/plugins/<name> or packages/<name> are our own: they are pinned to the last commit
in this checkout that touched that directory, so the pinned content is the content CI tests. A pin to another commit is
accepted when the directory's content there is identical to the content here (a squash merge replaced the commit); any
difference, a tree id, or a commit that cannot be found, is stale. After a rebase or amend of the pull request the
old commit may be kept by no ref: run this script again to pin the new last commit. Every other entry
(including other stevengonsalvez/ repos) is pinned to the lock's resolved commit. Pinned is not reviewed: read a
skill before trusting it with credentials. Comments and layout in the manifest are kept.
"""
import os
import re
import subprocess
import sys

DEP = re.compile(r"^(\s+- )([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/[^#\s]+)?(#\S+)?\s*$")
OWN = re.compile(r"^stevengonsalvez/plugly-toolkit$", re.I)
FULL_SHA = re.compile(r"^[0-9a-f]{40}$")


def own_plugin(m):
    sub = (m.group(3) or "").strip("/")
    return sub if OWN.match(m.group(2)) and sub.startswith(("plugins/", "packages/")) else None


def last_touch(path):
    sha = subprocess.run(["git", "log", "-1", "--format=%H", "--", path], capture_output=True, text=True).stdout.strip()
    if not sha:
        sys.exit(f"apm-pin: no commit touches {path}")
    return sha


FETCH_ERRORS = {}   # rev -> why the one fetch of that commit failed, printed next to the stale pin it explains
FETCH_TIMEOUT = 30  # seconds: a hung or prompting remote is a failed fetch, never a hang in CI


def fetch_commit(rev):
    """Fetch one commit by sha from origin, never prompting. Returns None on success, else a short reason. The caller's ssh
    command (GIT_SSH_COMMAND, core.sshCommand) is kept; ssh cannot prompt because it has no stdin and no controlling terminal,
    and SSH_ASKPASS_REQUIRE=never stops it from starting an askpass program."""
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", SSH_ASKPASS_REQUIRE="never")
    try:
        r = subprocess.run(["git", "fetch", "-q", "origin", rev], capture_output=True, text=True, env=env, timeout=FETCH_TIMEOUT,
                           stdin=subprocess.DEVNULL, start_new_session=True)
    except subprocess.TimeoutExpired:
        return f"timed out after {FETCH_TIMEOUT}s"
    except OSError as e:
        return str(e)
    return None if r.returncode == 0 else (r.stderr.strip().splitlines() or [f"git fetch exited {r.returncode}"])[-1]


def tree_at(rev, path):
    """The tree id of path at the commit rev, or None. rev must be a commit: a tree id also answers rev:path, so it is
    peeled with ^{commit}. A commit that is not in this checkout is fetched once from origin (a squash merge leaves the
    pull request's own commits out of main, but the host still serves them by sha)."""
    for attempt in (0, 1):
        r = subprocess.run(["git", "rev-parse", "--verify", "-q", f"{rev}^{{commit}}:{path}"], capture_output=True, text=True)
        if r.returncode == 0:
            return r.stdout.strip()
        if attempt == 0:
            why = fetch_commit(rev)
            if why:
                FETCH_ERRORS[rev] = why
                return None
    return None


def current(plugin, ref):
    """An own pin is current when it is the last commit that touched the package, or when the package's content at the pinned
    commit is identical to the content here: a squash merge replaces the pull request's commit with a new one, and the old pin
    still installs exactly what main holds. A pin whose content differs, that is not a commit, or that cannot be resolved is
    stale. Limit: a pinned commit that no ref keeps (the branch was rebased or amended before the merge) cannot be fetched
    later, so run scripts/apm-pin.py again after a rebase."""
    if ref == last_touch(plugin):
        return True
    pinned = tree_at(ref, plugin)
    return pinned is not None and pinned == tree_at("HEAD", plugin)


def entries(manifest):
    for line in open(manifest).read().splitlines():
        m = DEP.match(line)
        if m:
            yield line, m


def own_root(m):
    return bool(OWN.match(m.group(2))) and not (m.group(3) or "").strip("/")


def check(manifest, wrapper=False):
    bad = []
    for line, m in entries(manifest):
        ref = (m.group(4) or "")[1:]
        if not ref:
            if not (wrapper and own_root(m)):
                bad.append(f"unpinned: {line.strip()}")
        elif not FULL_SHA.match(ref):
            bad.append(f"not a full 40-hex commit sha (branches, tags and short shas move): {line.strip()}")
        elif (plugin := own_plugin(m)) and not current(plugin, ref):
            bad.append(f"stale own pin (want {last_touch(plugin)}): {line.strip()}")
            if ref in FETCH_ERRORS:
                bad.append(f"  fetch of {ref} from origin failed: {FETCH_ERRORS[ref]}")
    for b in bad:
        print(b)
    if bad:
        print("run: scripts/apm-pin.py apm.yml ~/.apm/apm.lock.yaml")
        sys.exit(1)
    print(f"all {manifest} entries pinned to full commit shas; own plugin pins are current")


def pin(manifest, lockfile):
    import yaml

    lock = {}
    for e in yaml.safe_load(open(lockfile))["dependencies"]:
        key = (e["repo_url"].lower(), (e.get("virtual_path") or "").strip("/"))
        if e.get("resolved_commit"):
            lock[key] = e["resolved_commit"]
    out, pinned, missing = [], 0, []
    for line in open(manifest).read().splitlines():
        m = DEP.match(line)
        if m and (plugin := own_plugin(m)):
            line = f"{m.group(1)}{m.group(2)}{m.group(3)}#{last_touch(plugin)}"
            pinned += 1
        elif m:
            sub = (m.group(3) or "").strip("/")
            sha = lock.get((m.group(2).lower(), sub))
            if sha:
                line = f"{m.group(1)}{m.group(2)}{m.group(3) or ''}#{sha}"
                pinned += 1
            else:
                missing.append(line.strip())
        out.append(line)
    open(manifest, "w").write("\n".join(out) + "\n")
    print(f"pinned {pinned}; no lock entry for {len(missing)}")
    for m in missing:
        print("  unpinned:", m)


if sys.argv[1] == "--check":
    args = sys.argv[2:]
    check(args[-1], wrapper="--wrapper" in args[:-1])
else:
    pin(sys.argv[1], sys.argv[2])
