#!/usr/bin/env python3
"""Pin every dependency in an apm manifest, or check that every dependency is pinned.

Usage: apm-pin.py apm.yml ~/.apm/apm.lock.yaml   pin third-party entries to the commit apm resolved for them
       apm-pin.py --check apm.yml                fail unless every entry is pinned to a full commit sha and own plugins are current
       apm-pin.py --check --wrapper apm/apm.yml  same, but the wrapper's one own-root entry may stay unpinned: fleet-install
                                                 pins it to the commit being installed (a file cannot name its own commit)

Entries under stevengonsalvez/plugly-toolkit/plugins/<name> are our own: they are pinned to the last commit in
this checkout that touched plugins/<name>, so the pinned content is the content CI tests. Every other entry
(including other stevengonsalvez/ repos) is pinned to the lock's resolved commit. Pinned is not reviewed: read a
skill before trusting it with credentials. Comments and layout in the manifest are kept.
"""
import re
import subprocess
import sys

DEP = re.compile(r"^(\s+- )([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)(/[^#\s]+)?(#\S+)?\s*$")
OWN = re.compile(r"^stevengonsalvez/plugly-toolkit$", re.I)
FULL_SHA = re.compile(r"^[0-9a-f]{40}$")


def own_plugin(m):
    sub = (m.group(3) or "").strip("/")
    return sub[len("plugins/"):] if OWN.match(m.group(2)) and sub.startswith("plugins/") else None


def last_touch(plugin):
    sha = subprocess.run(["git", "log", "-1", "--format=%H", "--", f"plugins/{plugin}"], capture_output=True, text=True).stdout.strip()
    if not sha:
        sys.exit(f"apm-pin: no commit touches plugins/{plugin}")
    return sha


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
        elif (plugin := own_plugin(m)) and ref != last_touch(plugin):
            bad.append(f"stale own pin (want {last_touch(plugin)}): {line.strip()}")
    for b in bad:
        print(b)
    if bad:
        print("run: scripts/apm-pin.py apm.yml ~/.apm/apm.lock.yaml")
        sys.exit(1)
    print(f"all {manifest} entries pinned to full commit shas; own plugin pins match their last commit")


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
