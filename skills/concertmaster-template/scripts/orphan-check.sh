#!/usr/bin/env bash
# orphan-check.sh: every fleet session must sit under the concertmaster tree (D-tree).
# Prints ORPHAN-WT (fleet worktree with no valid parent chain to the configured root),
# UNKNOWN-WT (worktree show failed or returned ok:false), ROOT-TERM (live-PTY terminal
# in a fleet repo main checkout, which cannot be parented), UNREACHABLE (failed,
# truncated, or hostScope-omitted host read, or budget exceeded), and ROOT-UNRESOLVED
# (configured root missing/unverified).
# Exit 0 if clean, 1 if any ORPHAN-WT/UNKNOWN-WT/ROOT-TERM found, 2 on usage/config
# error, 3 on failed/truncated/omitted host read, budget exceeded, or unresolved root (fail closed).
#
# UNVERIFIED-WT <env> <worktree> (parent-unverified): a worktree whose parent is on no server this run read, while a server that
# health.ignore_hosts leaves out is missing from the WORKTREE list (a gap in the repo or terminal list does not count). Exit 3.
# Do NOT re-parent it automatically: the parent may be alive on the ignored server. When that server is gone for good, re-parent
# the worktree by hand (or retire it) and take the id out of health.ignore_hosts.
# Rows of one host and path are one worktree: the parent of each row is read, one line is reported, and when the rows disagree
# (one has a parent the other lacks) the path is UNVERIFIED-WT, whatever the order of the list.
#
#   scripts/orphan-check.sh        # check every reachable host (env CM_ENVS overrides host discovery)
#   CM_ENVS="local mbp5" scripts/orphan-check.sh
set -uo pipefail
umask 077   # owner-only files, folders and temp files: they must stay readable by this script under any umask (#403); it starts no long-lived child
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=SCRIPTDIR/lib.sh
. "$HERE/lib.sh"

case "${1:-}" in
  '') ;;
  -h|--help) sed -n '2,/^set -uo/{/^#/p;}' "$0"; exit 0 ;;
  *) cm_warn "orphan-check.sh: unknown arg: $1"; exit 2 ;;
esac
[ $# -eq 0 ] || { cm_warn "orphan-check.sh: too many arguments"; exit 2; }

command -v python3 >/dev/null 2>&1 || { cm_warn "orphan-check.sh: missing dependency: python3"; exit 2; }
CLI="$(cm_cli)" || exit 2
JSAN="$HERE/jsanitize"
jsan() { if [ -x "$JSAN" ]; then "$JSAN"; else cat; fi; }

TIMEOUT_S="${CM_HOST_TIMEOUT:-30}"
case "$TIMEOUT_S" in ''|*[!0-9]*|0) TIMEOUT_S=30 ;; esac
BUDGET_S="${CM_ORPHAN_BUDGET:-90}"
case "$BUDGET_S" in ''|*[!0-9]*|0) BUDGET_S=90 ;; esac
START_TS="$(date +%s)"
HOP_MAX=64   # the longest parent chain: the fetch passes and the walk to the root share it

rem_budget() {
  local now rem
  now="$(date +%s)"
  rem=$(( BUDGET_S - (now - START_TS) ))
  printf '%d\n' "$rem"
}

call_timeout() {
  local rem
  rem="$(rem_budget)"
  if [ "$rem" -le 0 ]; then
    printf '0\n'
    return 1
  fi
  if [ "$rem" -lt "$TIMEOUT_S" ]; then
    printf '%d\n' "$rem"
  else
    printf '%d\n' "$TIMEOUT_S"
  fi
  return 0
}

if [ "${CM_ORPHAN_REPOS+x}" = x ]; then
  RAW_REPOS="$CM_ORPHAN_REPOS"
else
  if declare -F cm_plugly_repo >/dev/null 2>&1; then
    _OC_PREPO="$(cm_plugly_repo "")"
  else
    _OC_PREPO="${CM_PLUGLY_REPO:-$(cm_cfg .worktrees.plugly_repo)}"
  fi
  # lib.sh narrows the config list by an env CM_ONLY_REPOS (an env list that shares nothing with it becomes /no-repo/). A list that is
  # not the same set as the config's (order and case do not matter) is such a narrowing, and it is the whole scope.
  _oc_set() { printf '%s' "$1" | tr '[:upper:],' '[:lower:] ' | tr -s ' \t\n' '\n' | sed '/^$/d' | sort -u; }
  if [ "${CM_ONLY_REPOS:-}" = "/no-repo/" ]; then
    cm_warn "orphan-check.sh: CM_ONLY_REPOS names no repo of github.only_repos: nothing to check"
    exit 2
  fi
  if [ -n "${CM_ONLY_REPOS:-}" ] && [ "$(_oc_set "$CM_ONLY_REPOS")" != "$(_oc_set "$(cm_cfg .github.only_repos)")" ]; then
    RAW_REPOS="$CM_ONLY_REPOS"
  else
    RAW_REPOS="${CM_ONLY_REPOS:-} $(cm_cfg .github.only_repos) ${CM_REPO:-} $(cm_cfg .github.main_repo) $(cm_cfg .github.repos_on_request) $_OC_PREPO"
  fi
fi
PATH_MATCH="${CM_PATH_MATCH:-$(cm_cfg .worktrees.path_match)}"
if [ -n "$PATH_MATCH" ]; then
  python3 - "$PATH_MATCH" <<'PY' || { cm_warn "orphan-check.sh: invalid worktrees.path_match regex: $PATH_MATCH"; exit 2; }
import re, sys
try:
    re.compile(sys.argv[1])
except re.error:
    sys.exit(1)
PY
fi

SELF_NAME="${CM_SELF_WORKTREE:-$(cm_cfg .worktrees.self_name)}"
SELF_HOST="${CM_SELF_HOST:-$(cm_cfg .worktrees.self_host "$(cm_cfg .hosts.home local)")}"
# The box running this check is always `local` in the host list: a fleet name for it resolves there (lib.sh).
SELF_HOST="$(cm_resolve_self_host "$SELF_HOST")"
if [ "${CM_SELF_PATH+x}" = x ]; then
  SELF_PATH="$CM_SELF_PATH"
else
  SELF_PATH="$(cm_cfg .worktrees.self_path "")"
fi
if [ -n "${CM_NEVER_TOUCH+x}" ]; then
  NEVER_TOUCH="$CM_NEVER_TOUCH"
else
  NEVER_TOUCH="$(cm_cfg .worktrees.never_touch)"
fi
IGNORE_HOSTS_JSON="$(cm_cfg_json .health.ignore_hosts '[]')"

# Verify at least one repo or path_match is configured.
if ! python3 - "$RAW_REPOS" "$PATH_MATCH" <<'PY'
import re, sys
repos = [p for p in re.split(r"[\s,|]+", sys.argv[1].strip()) if p]
sys.exit(0 if repos or sys.argv[2].strip() else 1)
PY
then
  cm_warn "orphan-check.sh: no repos configured (set github.only_repos, github.main_repo, or worktrees.path_match)"
  exit 2
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cm-orphan-check-run.XXXXXX")" || exit 2
trap 'rm -rf -- "${TMP:?}"' EXIT

# Host discovery: CM_ENVS, else `<cli> host list --json`. Failed/truncated host list exits 3.
# Only `local` and `environment` entries are queried; `ssh` targets are reached through `local`
# (their reachability appears in hostScope.omittedHostIds). Names are newline-separated so spaces stay intact.
CM_ENVS_SET=0
printf '[]\n' > "$TMP/known_envs.json"
if [ -n "${CM_ENVS:-}" ]; then
  CM_ENVS_SET=1
  python3 - "$CM_ENVS" <<'PY' > "$TMP/envs.txt"
import sys
raw = sys.argv[1]
items = [line.strip() for line in raw.splitlines() if line.strip()] if "\n" in raw else raw.split()
seen = set()
for x in items:
    if x not in seen:
        seen.add(x)
        print(x)
PY
  # best effort: the host list only maps a runtime id to the name CM_ENVS uses; without it an omitted id stays unread
  printf '{}\n' > "$TMP/known_envs.json.ids"
  if tmo="$(call_timeout)" && hl_raw="$(cm_timeout "$tmo" "$CLI" host list --json </dev/null 2>/dev/null)"; then
    printf '%s' "$hl_raw" | jsan | python3 -c '
import json, sys
try:
    hs = json.load(sys.stdin)["result"]["hosts"]
    print(json.dumps({h["id"]: h["name"] for h in hs if isinstance(h, dict) and h.get("kind") == "environment" and isinstance(h.get("id"), str) and isinstance(h.get("name"), str)}))
except Exception:
    print("{}")' > "$TMP/known_envs.json.ids.new" 2>/dev/null && mv -f "$TMP/known_envs.json.ids.new" "$TMP/known_envs.json.ids"
  fi
else
  tmo="$(call_timeout)" || { printf 'UNREACHABLE host-list budget-exceeded\n'; exit 3; }
  hl_rc=0
  hl_raw="$(cm_timeout "$tmo" "$CLI" host list --json </dev/null 2>/dev/null)" || hl_rc=$?
  HL="$(printf '%s' "$hl_raw" | jsan)"
  if [ "$hl_rc" -ne 0 ]; then
    printf 'UNREACHABLE host-list cli-failed(rc=%d)\n' "$hl_rc"
    exit 3
  fi
  if ! python3 - "$HL" "$IGNORE_HOSTS_JSON" "$TMP/known_envs.json" <<'PY' > "$TMP/envs.txt"
import json, sys
try:
    ig_raw = json.loads(sys.argv[2])
    ignore = {str(x) for x in ig_raw if isinstance(x, str) and x} if isinstance(ig_raw, list) else set()
except Exception:
    ignore = set()
ignore_low = {x.lower() for x in ignore}
try:
    d = json.loads(sys.argv[1])
except Exception:
    sys.exit(1)
if d.get("ok") is not True:
    sys.exit(1)
res = d.get("result") or {}
hosts = res.get("hosts")
if not isinstance(hosts, list):
    sys.exit(1)
if res.get("truncated") is True:
    sys.exit(2)
tc = res.get("totalCount")
if isinstance(tc, (int, float)) and not isinstance(tc, bool) and tc > len(hosts):
    sys.exit(2)
known_envs = []
skipped = []
out = []
for h in hosts:
    if not isinstance(h, dict):
        continue
    kind = h.get("kind")
    if kind == "ssh":
        continue
    if kind == "environment":
        for k in ("id", "name"):
            v = h.get(k)
            if isinstance(v, str) and v:
                known_envs.append(v)
    if kind == "local":
        name = "local"
    else:
        name = h.get("name") or h.get("id") or ""
    hid = h.get("id") or ""
    if not name:
        continue
    if name in ignore or name.lower() in ignore_low or (hid and (hid in ignore or hid.lower() in ignore_low)):
        skipped.append(name)
        continue
    if name not in out:
        out.append(name)
with open(sys.argv[3], "w") as fh:
    json.dump(known_envs, fh)
with open(sys.argv[3] + ".ids", "w") as fh:
    json.dump({h["id"]: h["name"] for h in hosts if isinstance(h, dict) and h.get("kind") == "environment"
               and isinstance(h.get("id"), str) and isinstance(h.get("name"), str)}, fh)
# the listed hosts that health.ignore_hosts leaves out: never read, so a cross-store parent may sit on one
with open(sys.argv[3] + ".skipped", "w") as fh:
    json.dump(skipped, fh)
for x in out:
    print(x)
PY
  then
    printf 'UNREACHABLE host-list invalid-or-truncated\n'
    exit 3
  fi
fi

# Phase 1: collect repo list, worktree ps (with installationId + instanceId + hostScope), and terminal list per host.
host_idx=0
printf '' > "$TMP/hosts.tsv"
while IFS= read -r env <&3; do
  [ -n "$env" ] || continue
  host_idx=$((host_idx + 1))
  hdir="$TMP/h$host_idx"
  mkdir -p "$hdir"
  printf '%s\t%s\n' "$env" "$hdir" >> "$TMP/hosts.tsv"
  hs=()
  if ! cm_cli_host_into hs "$env" 2>/dev/null; then
    printf 'bad-host-selector\n' > "$hdir/selector.err"
    continue
  fi

  if ! tmo="$(call_timeout)"; then
    printf 'budget-exceeded\n' > "$hdir/budget.err"
    continue
  fi
  rl_rc=0
  rl_raw="$(cm_timeout "$tmo" "$CLI" repo list ${hs[@]+"${hs[@]}"} --json </dev/null 2>/dev/null)" || rl_rc=$?
  printf '%d\n' "$rl_rc" > "$hdir/rl.rc"
  printf '%s' "$rl_raw" | jsan > "$hdir/rl.json"

  if ! tmo="$(call_timeout)"; then
    printf 'budget-exceeded\n' > "$hdir/budget.err"
    continue
  fi
  ps_rc=0
  ps_raw="$(cm_timeout "$tmo" "$CLI" worktree ps ${hs[@]+"${hs[@]}"} --json --limit 10000 </dev/null 2>/dev/null)" || ps_rc=$?
  printf '%s' "$ps_raw" | jsan > "$hdir/ps.json"
  # every row stays: a parent lookup, an archived or folder row and a terminal join all need them. Rows with one path are merged
  # in the reported candidates only (phase 2), after the filters
  printf '%d\n' "$ps_rc" > "$hdir/ps.rc"

  if ! tmo="$(call_timeout)"; then
    printf 'budget-exceeded\n' > "$hdir/budget.err"
    continue
  fi
  tl_rc=0
  tl_raw="$(cm_timeout "$tmo" "$CLI" terminal list ${hs[@]+"${hs[@]}"} --limit 10000 --json </dev/null 2>/dev/null)" || tl_rc=$?
  printf '%d\n' "$tl_rc" > "$hdir/tl.rc"
  printf '%s' "$tl_raw" | jsan > "$hdir/tl.json"
done 3< "$TMP/envs.txt"

GIT_HOSTS_RAW="${CM_GIT_HOSTS:-} $(cm_cfg .github.hosts)"
# Phase 2: parse host inventories, validate completeness, emit ROOT-TERM and UNREACHABLE,
# and list every worktree (in-scope candidates + ancestors) that needs `worktree show`.
# shellcheck disable=SC2153  # CM_ORG, CM_EXCLUDE_REPOS, CM_SELF_* are assigned in lib.sh
export OC_TMP="$TMP" OC_ORG="$CM_ORG" OC_REPOS="$RAW_REPOS" OC_EXCLUDE_REPOS="$CM_EXCLUDE_REPOS" \
       OC_PATH_MATCH="$PATH_MATCH" OC_SELF_NAME="$SELF_NAME" OC_SELF_HOST="$SELF_HOST" \
       OC_SELF_PATH="$SELF_PATH" OC_NEVER_TOUCH="$NEVER_TOUCH" \
       OC_IGNORE_HOSTS_JSON="$IGNORE_HOSTS_JSON" OC_CM_ENVS_SET="$CM_ENVS_SET" \
       OC_GIT_HOSTS="$GIT_HOSTS_RAW"

python3 - <<'PY' > "$TMP/phase2.out"
import fnmatch, json, os, re, sys, urllib.parse
def _crash(exc_type, exc, tb):
    print("UNREACHABLE local internal-error(" + exc_type.__name__ + ")")
    sys.stdout.flush()
    os._exit(3)
sys.excepthook = _crash

tmp = os.environ["OC_TMP"]
org = os.environ["OC_ORG"].strip().lower()
raw_repos = [p.lower() for p in re.split(r"[\s,|]+", os.environ["OC_REPOS"].strip()) if p]
canonical_targets = set()
for item in raw_repos:
    item = item.lstrip("/")
    if "/" in item:
        canonical_targets.add(item)
    elif org:
        canonical_targets.add(f"{org}/{item}")
    else:
        canonical_targets.add(item)
bare_targets = {i.lstrip("/") for i in raw_repos if "/" not in i}
git_hosts = {x.lower() for x in re.split(r"[\s,]+", os.environ.get("OC_GIT_HOSTS", "")) if x}
exclude_globs = [p.lower() for p in os.environ["OC_EXCLUDE_REPOS"].split() if p]
path_match_raw = os.environ["OC_PATH_MATCH"].strip()
path_match_re = re.compile(path_match_raw) if path_match_raw else None
self_name = os.environ["OC_SELF_NAME"].strip().lower()
self_host = os.environ["OC_SELF_HOST"].strip()
self_path = os.environ["OC_SELF_PATH"].strip().rstrip("/")
never_touch_set = {p.lower() for p in re.split(r"[\s,]+", os.environ["OC_NEVER_TOUCH"].strip()) if p}
cm_envs_set = os.environ["OC_CM_ENVS_SET"] == "1"
try:
    ig_raw = json.loads(os.environ["OC_IGNORE_HOSTS_JSON"])
    ignore_hosts_low = {str(x).lower() for x in ig_raw if isinstance(x, str) and x} if isinstance(ig_raw, list) else set()
except Exception:
    ignore_hosts_low = set()
try:
    known_envs = set(json.load(open(os.path.join(tmp, "known_envs.json"))))
except Exception:
    known_envs = set()
try:
    skipped_hosts = set(json.load(open(os.path.join(tmp, "known_envs.json.skipped"))))
except Exception:
    skipped_hosts = set()

def norm(p):
    return p.rstrip("/") if isinstance(p, str) else ""

def path_parts(p):
    """the folder names of a path, split on / and on \\ (a Windows path)"""
    return [x for x in re.split(r"[\\/]+", p) if x] if isinstance(p, str) else []

def base_name(p):
    parts = path_parts(p)
    return parts[-1] if parts else ""

def read_rc(path):
    try:
        return int(open(path).read().strip())
    except Exception:
        return 1

# Server ids left out of a read on purpose through health.ignore_hosts: a cross-store parent that cannot be named
# may sit on one of them, so such a row is parent-unverified, not a missing parent.
ignored_omitted = set(skipped_hosts)

read_hosts = set()   # the hosts this run reads (hosts.tsv), set below
try:
    host_ids = {k: v for k, v in json.load(open(os.path.join(tmp, "known_envs.json.ids"))).items() if isinstance(k, str) and isinstance(v, str)}
except Exception:
    host_ids = {}   # id -> name, from the host list; without it a listed id cannot be tied to a host that was read

def was_read(eid):
    """a runtime id (or a name) of a host this run read"""
    return eid in read_hosts or host_ids.get(eid) in read_hosts

def check_omitted_hosts(scope, record=False):
    if not isinstance(scope, dict):
        return []
    omitted = scope.get("omittedHostIds")
    if not isinstance(omitted, list):
        return []
    bad_hosts = []
    for hid in omitted:
        if not isinstance(hid, str) or not hid:
            bad_hosts.append(repr(hid))
            continue
        if hid.startswith("runtime:"):
            eid = urllib.parse.unquote(hid[len("runtime:"):])
            if cm_envs_set or eid in known_envs or eid.lower() in ignore_hosts_low:
                # an ignored host, or one a CM_ENVS list left unread, may hold a cross-store parent: not a missing parent
                if record and (eid.lower() in ignore_hosts_low or (cm_envs_set and not was_read(eid))):
                    ignored_omitted.add(hid)
                continue
            bad_hosts.append(hid)
        else:
            bare = hid[len("ssh:"):] if hid.startswith("ssh:") else hid
            if hid.lower() in ignore_hosts_low or bare.lower() in ignore_hosts_low:
                if record:
                    ignored_omitted.add(hid)
                continue
            bad_hosts.append(hid)
    return bad_hosts

def load_list(hdir, stem, key):
    rc = read_rc(os.path.join(hdir, f"{stem}.rc"))
    if rc != 0:
        return None, None, f"{stem}-failed(rc={rc})", False, []
    try:
        with open(os.path.join(hdir, f"{stem}.json")) as fh:
            d = json.load(fh)
    except Exception:
        return None, None, f"{stem}-invalid-json", False, []
    if not isinstance(d, dict) or d.get("ok") is not True:
        return None, None, f"{stem}-not-ok", False, []
    res = d.get("result")
    if not isinstance(res, dict) or not isinstance(res.get(key), list):
        return None, None, f"{stem}-bad-shape", False, []
    rows = res[key]
    trunc = res.get("truncated") is True
    tc = res.get("totalCount")
    # ps and terminal reads ask for 10000 rows: a reply that fills that limit and carries neither field may be cut (#235)
    if key != "repos" and "truncated" not in res and "totalCount" not in res and len(rows) >= 10000:
        trunc = True
    if isinstance(tc, (int, float)) and not isinstance(tc, bool):
        if tc > len(rows):
            trunc = True
        elif key == "worktrees" and tc < len(rows):
            # a count below the rows counted worktrees, and rows that share a path are one worktree
            distinct = len({(norm(r.get("path")) or r.get("id") or r.get("worktreeId") or i) if isinstance(r, dict) else i for i, r in enumerate(rows)})
            if tc > distinct:
                trunc = True
    # a hostScope that is no object, or names no host it read, is a reply that cannot be called complete (no hostScope at all is an older CLI and is read as before)
    if "hostScope" in res:
        hs_ = res["hostScope"]
        if not isinstance(hs_, dict):
            return None, None, f"{stem}-bad-host-scope", False, []
        hids = hs_.get("hostIds")
        if not isinstance(hids, list) or not hids or not all(isinstance(x, str) and x for x in hids):
            return None, None, f"{stem}-empty-host-scope", False, []
        if "omittedHostIds" in hs_ and not isinstance(hs_["omittedHostIds"], list):
            return None, None, f"{stem}-bad-host-scope", False, []
    # only a gap in the worktree list can hide a parent: an ignored server left out of a repo or terminal list is just skipped
    omitted = check_omitted_hosts(res.get("hostScope"), record=(stem == "ps"))
    return rows, res, None, trunc, omitted

def clean_host(h):
    """a host without its user and its port; an IPv6 address keeps its colons (brackets and the port after them go)"""
    h = h.lower().rsplit("@", 1)[-1]
    if h.startswith("["):
        return h[1:].split("]", 1)[0]
    if h.count(":") == 1:
        return re.sub(r":[0-9]+$", "", h)
    return h

def github_host(h):
    """github.com, *.github.com, a GitHub Enterprise Cloud host (*.ghe.com), a host the config names (github.hosts, CM_GIT_HOSTS)
    or a dotless ssh alias (github-work) is the GitHub host; any other host is another provider."""
    h = clean_host(h)
    return h == "github.com" or h.endswith(".github.com") or h.endswith(".ghe.com") or h in git_hosts or ("." not in h and ":" not in h)

def with_host(h, path):
    return path if github_host(h) else clean_host(h) + "/" + path

def extract_owner_repo(gri):
    if not isinstance(gri, dict):
        return ""
    ck = gri.get("canonicalKey") or ""
    if isinstance(ck, str) and ck.strip():
        parts = [x for x in ck.strip().strip("/").split("/") if x]
        if len(parts) >= 3:
            return with_host(parts[0], "/".join(parts[1:])).lower()
        if len(parts) >= 2:
            return "/".join(parts).lower()
    ru = gri.get("remoteUrl") or ""
    if isinstance(ru, str) and ru.strip():
        s = ru.strip().rstrip("/")
        if s.endswith(".git"):
            s = s[:-4]
        path = ""
        host = ""
        if "://" in s:
            try:
                parsed = urllib.parse.urlparse(s)
                path = (parsed.path or "").strip("/")
                host = parsed.hostname or ""
            except Exception:
                path = ""
        elif ":" in s:
            host, path = s.split(":", 1)
            path = path.strip("/")
        if "/" in path:
            return with_host(host, path).lower() if host else path.lower()
    return ""

def is_excluded_repo(owner_repo, *bare_names):
    if not exclude_globs:
        return False
    candidates_ex = []
    if owner_repo:
        candidates_ex.append(owner_repo)
        candidates_ex.append(owner_repo.split("/")[-1])
    for bn in bare_names:
        if bn:
            candidates_ex.append(bn)
    for cand in candidates_ex:
        for pat in exclude_globs:
            if fnmatch.fnmatchcase(cand, pat):
                return True
    return False

def repo_in_scope(owner_repo, bare_name, rpath, is_folder):
    if is_folder:
        return False
    if is_excluded_repo(owner_repo, bare_name):
        return False
    if canonical_targets:
        if owner_repo:
            return owner_repo in canonical_targets
        if org:
            return False
        return bool(bare_name and bare_name in canonical_targets)
    if org and owner_repo and owner_repo.split("/")[0] != org:
        return False
    return bool(path_match_re and rpath and path_match_re.search(rpath))

def is_live_pty(t):
    if t.get("exitCause") is not None:
        return False
    v = t.get("verdict")
    if v is not None:
        return v == "live"
    pty_id = t.get("ptyId")
    if isinstance(pty_id, str) and len(pty_id) > 0:
        if t.get("connected") is False or t.get("writable") is False:
            return False
        return True
    if t.get("connected") is True and t.get("writable") is True:
        if "ptyId" in t and pty_id is None:
            return False
        return True
    return False

unreach = []
root_terms = []
checked_hosts = set()
unreach_wl_hosts = set()
host_inst = {}    # env -> installationId
all_wt = {}       # (env, wid) -> dict
candidates = []   # (env, wid, label)

with open(os.path.join(tmp, "hosts.tsv")) as fh:
    host_rows = [line.rstrip("\n").split("\t") for line in fh if line.strip()]

host_data = {}
read_hosts.update(env for env, _ in host_rows)
for env, hdir in host_rows:
    checked_hosts.add(env)
    if os.path.exists(os.path.join(hdir, "selector.err")):
        unreach.append((env, "bad-host-selector"))
        unreach_wl_hosts.add(env)
        continue
    if os.path.exists(os.path.join(hdir, "budget.err")):
        unreach.append((env, "budget-exceeded"))
        unreach_wl_hosts.add(env)
        continue

    repos, _, rl_err, rl_trunc, _ = load_list(hdir, "rl", "repos")
    if rl_err:
        unreach.append((env, rl_err))
    elif rl_trunc:
        unreach.append((env, "repo-list-truncated"))

    wts, ps_res, ps_err, ps_trunc, ps_omitted = load_list(hdir, "ps", "worktrees")
    if ps_err:
        unreach.append((env, ps_err))
        unreach_wl_hosts.add(env)
    else:
        if ps_trunc:
            unreach.append((env, "worktree-list-truncated"))
            unreach_wl_hosts.add(env)
        for oh in ps_omitted:
            unreach.append((env, f"worktree-omitted-host({oh})"))
            unreach_wl_hosts.add(env)
        inst_val = ps_res.get("installationId") if isinstance(ps_res, dict) else ""
        if isinstance(inst_val, str) and inst_val:
            host_inst[env] = inst_val

    terms, _, tl_err, tl_trunc, tl_omitted = load_list(hdir, "tl", "terminals")
    if tl_err:
        unreach.append((env, tl_err))
    else:
        if tl_trunc:
            unreach.append((env, "terminal-list-truncated"))
        for oh in tl_omitted:
            unreach.append((env, f"terminal-omitted-host({oh})"))

    repo_map = {}
    main_repo_paths = set()
    if repos:
        for r in repos:
            if not isinstance(r, dict):
                continue
            rid = r.get("id") or ""
            is_folder_r = r.get("kind") == "folder"
            owner_repo = extract_owner_repo(r.get("gitRemoteIdentity") or {})
            rpath = norm(r.get("path") or "")
            rdisp = (r.get("displayName") or r.get("name") or (os.path.basename(rpath) if rpath else "")).lower()
            rname = owner_repo.split("/")[-1] if owner_repo else rdisp
            in_scope_r = repo_in_scope(owner_repo, rdisp, rpath, is_folder_r)
            # a repo the allowlist names by its bare name but whose remote identity is not known yet cannot be put in or out of scope
            if not owner_repo and not in_scope_r and not is_folder_r and rdisp and rdisp in bare_targets and not is_excluded_repo("", rdisp):
                unreach.append((env, f"repo-no-identity({rdisp})"))
            label_r = owner_repo or rdisp or rid
            if rid:
                repo_map[rid] = {
                    "is_folder": is_folder_r,
                    "in_scope": in_scope_r,
                    "owner_repo": owner_repo,
                    "rname": rname,
                    "rdisp": rdisp,
                    "label": label_r,
                    "path": rpath,
                }
            if in_scope_r and rpath:
                rtoks = {x for x in (owner_repo, rname, rdisp) if x} | {s.lower() for s in path_parts(rpath)}
                if not (rtoks & never_touch_set):
                    main_repo_paths.add(rpath)

    host_data[env] = {"repo_map": repo_map, "main_repo_paths": main_repo_paths, "wts": wts or [], "terms": terms or []}

    for w in (wts or []):
        if not isinstance(w, dict) or w.get("isArchived") is True:
            continue
        wid = w.get("worktreeId") or w.get("id") or ""
        wpath = norm(w.get("path") or "")
        if not wid:
            continue
        rid = w.get("repoId") or ""
        rinfo = repo_map.get(rid) if rid else None
        is_folder_w = (
            w.get("workspaceKind") == "folder-workspace"
            or wid.startswith("folder:")
            or (rinfo is not None and rinfo["is_folder"])
            or (w.get("branch") == "" and w.get("head") == "")
        )
        w_owner_repo = extract_owner_repo(w.get("gitRemoteIdentity") or {})
        w_bare = ""
        for k in ("repoName", "repo"):
            rv = w.get(k)
            if isinstance(rv, str) and rv:
                w_bare = rv.lower()
                break
        if is_folder_w:
            in_scope = False
        elif rinfo is not None:
            in_scope = rinfo["in_scope"]
        elif w_owner_repo:
            in_scope = repo_in_scope(w_owner_repo, w_bare, wpath, False)
        elif "/" in w_bare:
            in_scope = repo_in_scope(w_bare, w_bare.split("/")[-1], wpath, False)
        elif canonical_targets:
            if org:
                in_scope = False
            else:
                in_scope = repo_in_scope("", w_bare, wpath, False)
        else:
            in_scope = (not is_excluded_repo("", w_bare)) and bool(path_match_re and wpath and path_match_re.search(wpath))

        toks = set()
        if rinfo is not None:
            for x in (rinfo["owner_repo"], rinfo["rname"], rinfo["rdisp"]):
                if x:
                    toks.add(x)
        elif w_bare:
            toks.add(w_bare)
        if wpath:
            toks.add(base_name(wpath).lower())
            toks |= {s.lower() for s in path_parts(wpath)}
        dn = w.get("displayName")
        if isinstance(dn, str) and dn:
            toks.add(dn.lower())
        toks.add(wid.lower())
        nt = bool(toks & never_touch_set)

        rlabel = (rinfo["label"] if rinfo is not None else (w_owner_repo or w_bare))
        inst_id = w.get("worktreeInstanceId") or w.get("instanceId") or ""
        rec = {
            "env": env,
            "wid": wid,
            "path": wpath,
            "displayName": dn if isinstance(dn, str) else "",
            "instanceId": inst_id,
            "isMain": (w.get("isMainWorktree") is True) and not is_folder_w,
            "isFolder": is_folder_w,
            "parentWorktreeId": w.get("parentWorktreeId") or "",
            "rlabel": rlabel,
            "inScope": in_scope,
            "neverTouch": nt,
        }
        all_wt[(env, wid)] = rec

# Resolve the ONE configured root on self_host.
root_key = None
root_set = set()   # every id of the root's path: two rows of one worktree are one root
if self_path:
    for (env, wid), rec in all_wt.items():
        if env == self_host and not rec["isFolder"] and rec["path"] == self_path:
            if root_key is None:
                root_key = (env, wid)
            root_set.add((env, wid))
elif self_name:
    matches = [
        (env, wid)
        for (env, wid), rec in all_wt.items()
        if env == self_host
        and rec["inScope"]
        and not rec["isMain"]
        and not rec["isFolder"]
        and not rec["neverTouch"]
        and (
            (rec["path"] and base_name(rec["path"]).lower() == self_name)
            or rec["displayName"].lower() == self_name
        )
    ]
    by_path = {}
    for m in matches:
        by_path.setdefault(all_wt[m]["path"] or ("id:" + m[1]), []).append(m)
    if len(by_path) == 1:
        root_key = matches[0]
        rpath = all_wt[root_key]["path"]
        # every row of that path, whatever its display name says
        root_set = set(matches) | {k for k, rec in all_wt.items() if rpath and k[0] == self_host and not rec["isFolder"] and rec["path"] == rpath}
    elif len(by_path) > 1:
        unreach.append((self_host, "ambiguous-root-worktree"))

# Fail closed if the configured root could not be resolved; never emit ORPHAN-WT lines.
root_unresolved = None
if root_key is None:
    root_unresolved = (self_host or "(unset)", self_path or self_name or "(unset)")
if True:  # a live terminal in a main checkout does not depend on the root: collected either way; candidates need the root
    # Collect main-checkout IDs/paths and ROOT-TERM hits, plus candidate worktrees to verify.
    for env, hd in host_data.items():
        main_ids = set()
        main_paths = set(hd["main_repo_paths"])
        wt_by_id_host = {wid: rec for (e, wid), rec in all_wt.items() if e == env}
        wt_by_path_host = {}
        for (e, wid), rec in all_wt.items():
            if e != env or not rec["path"]:
                continue
            # Prefer non-folder records if a folder workspace shares a path with a git repo.
            prev = wt_by_path_host.get(rec["path"])
            if prev is None or (prev["isFolder"] and not rec["isFolder"]):
                wt_by_path_host[rec["path"]] = rec

        for (e, wid), rec in all_wt.items():
            if e != env or not rec["inScope"] or rec["neverTouch"] or rec["isFolder"]:
                continue
            if rec["isMain"]:
                main_ids.add(wid)
                if rec["path"]:
                    main_paths.add(rec["path"])
            elif root_key is not None and (env, wid) not in root_set:
                # every row is a candidate: the parent of each is read, and phase 3 reports one line per host and path
                base = base_name(rec["path"]) if rec["path"] else wid
                rlabel = rec["rlabel"]
                label = f"{rlabel}/{base}" if rlabel and "/" not in base else (rec["path"] or wid)
                candidates.append((env, wid, label))

        for t in hd["terms"]:
            if not isinstance(t, dict) or not is_live_pty(t):
                continue
            h = t.get("handle") or ""
            if not h:
                continue
            tid = t.get("worktreeId") or ""
            tpath = norm(t.get("worktreePath") or "")
            # Honour never_touch on terminals too.
            t_toks = {s.lower() for s in path_parts(tpath)} if tpath else set()
            if tid:
                t_toks.add(tid.lower())
            if tid in wt_by_id_host and wt_by_id_host[tid]["neverTouch"]:
                continue
            if tpath in wt_by_path_host and wt_by_path_host[tpath]["neverTouch"]:
                continue
            if t_toks & never_touch_set:
                continue

            # Join terminal to worktree row by ID first, then path.
            matched_rec = wt_by_id_host.get(tid) if tid else None
            if matched_rec is None and tpath:
                matched_rec = wt_by_path_host.get(tpath)

            if matched_rec is not None:
                if matched_rec["inScope"] and not matched_rec["isFolder"] and matched_rec["isMain"]:
                    root_terms.append((env, h, tpath or matched_rec["path"]))
            else:
                if (tid and tid in main_ids) or (tpath and tpath in main_paths):
                    root_terms.append((env, h, tpath))

# Emit state for Phase 3 (show fetching + parent chain resolution).
state = {
    "unreach": unreach,
    "root_terms": root_terms,
    "checked_hosts": sorted(checked_hosts),
    "unreach_wl_hosts": sorted(unreach_wl_hosts),
    "ignored_omitted": sorted(ignored_omitted),
    "host_inst": host_inst,
    "self_host": self_host,
    "root_key": list(root_key) if root_key else None,
    "root_keys": [list(k) for k in sorted(root_set)],
    "root_unresolved": list(root_unresolved) if root_unresolved else None,
    "all_wt": {f"{e}\t{wid}": rec for (e, wid), rec in all_wt.items()},
    "candidates": candidates,
}
with open(os.path.join(tmp, "state.json"), "w") as fh:
    json.dump(state, fh)

for env, wid, _ in candidates:
    print(f"SHOW\t{env}\t{wid}")
PY
if grep -q '^UNREACHABLE ' "$TMP/phase2.out" 2>/dev/null; then grep '^UNREACHABLE ' "$TMP/phase2.out"; exit 3; fi

# Phase 3: fetch `worktree show` for candidates and on-demand ancestors lacking parentWorktreeId
# under cm_timeout and overall CM_ORPHAN_BUDGET, then resolve parent chains to the configured root.
mkdir -p "$TMP/shows"
show_idx=0
printf '' > "$TMP/shows.tsv"

fetch_show() {
  local env="$1" wid="$2" hs=() rc=0 raw="" tmo
  if [ -f "$TMP/budget.err" ]; then
    return 1
  fi
  if awk -v e="$env" -v w="$wid" -F '\t' '$1 == e && $2 == w { found=1; exit } END { exit !found }' "$TMP/shows.tsv" 2>/dev/null; then
    return 0
  fi
  if ! tmo="$(call_timeout)"; then
    printf '%s\n' "$env" > "$TMP/budget.err"
    return 1
  fi
  show_idx=$((show_idx + 1))
  local out="$TMP/shows/s$show_idx.json"
  if ! cm_cli_host_into hs "$env" 2>/dev/null; then
    printf '%s\t%s\t%d\t%s\n' "$env" "$wid" 2 "$out" >> "$TMP/shows.tsv"
    return 0
  fi
  raw="$(cm_timeout "$tmo" "$CLI" worktree show ${hs[@]+"${hs[@]}"} --worktree "id:$wid" --json </dev/null 2>/dev/null)" || rc=$?
  printf '%s' "$raw" | jsan > "$out"
  printf '%s\t%s\t%d\t%s\n' "$env" "$wid" "$rc" "$out" >> "$TMP/shows.tsv"
  if [ "$rc" -eq 124 ] && ! call_timeout >/dev/null; then
    printf '%s\n' "$env" > "$TMP/budget.err"
    return 1
  fi
  return 0
}

while IFS=$'\t' read -r tag env wid; do
  [ "$tag" = "SHOW" ] || continue
  fetch_show "$env" "$wid" || break
done < "$TMP/phase2.out"

# Iteratively resolve ancestors (walking known local edges first before cross-store lookup)
# without querying unrelated worktrees outside the candidate chains.
hop_pass=0
while [ ! -f "$TMP/budget.err" ] && [ "$hop_pass" -lt "$HOP_MAX" ]; do
  hop_pass=$((hop_pass + 1))
  need="$(python3 - "$TMP/state.json" "$TMP/shows.tsv" <<'PY'
import json, sys
st = json.load(open(sys.argv[1]))
rks = {tuple(k) for k in st.get("root_keys") or []}
host_inst = st.get("host_inst") or {}
inst_to_hosts = {}
for e, iid in host_inst.items():
    if iid:
        inst_to_hosts.setdefault(iid, []).append(e)
all_wt = {(r["env"], r["wid"]): r for r in st["all_wt"].values()}
by_env_inst = {}
for k, r in all_wt.items():
    if r.get("instanceId"):
        by_env_inst.setdefault((r["env"], r["instanceId"]), []).append(k)

def one_parent(matches):
    """the one worktree a cross-store parent names: rows that share a path are one worktree; two paths stay ambiguous"""
    if matches and len({all_wt[m]["path"] or ("id:" + m[1]) for m in matches}) == 1:
        return matches[0]
    return None
shows = {}
with open(sys.argv[2]) as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line:
            continue
        env, wid, rc_s, fpath = line.split("\t", 3)
        if int(rc_s) != 0:
            shows[(env, wid)] = None
            continue
        try:
            d = json.load(open(fpath))
            w = (d.get("result") or {}).get("worktree") if d.get("ok") is True else None
            shows[(env, wid)] = w if isinstance(w, dict) else None
        except Exception:
            shows[(env, wid)] = None

missing = set()
for k, w0 in list(shows.items()):
    if not w0:
        continue
    cur = k
    visited = set()
    while cur not in visited:
        visited.add(cur)
        if cur in rks:
            break
        if cur in shows:
            w = shows[cur]
            if not w:
                break
            p_local = w.get("parentWorktreeId") or ""
            if p_local:
                cur = (cur[0], p_local)
                continue
            csl = w.get("crossStoreLineage")
            pc = csl.get("parent") if isinstance(csl, dict) else None
            if isinstance(pc, dict):
                p_install = pc.get("installationId") or ""
                p_inst = pc.get("instanceId") or ""
                if p_install and p_inst:
                    ih = inst_to_hosts.get(p_install, [])
                    if len(ih) == 1:
                        matches = by_env_inst.get((ih[0], p_inst), [])
                        one = one_parent(matches)
                        if one is not None:
                            cur = one
                            continue
            break
        elif cur in all_wt:
            p_local = all_wt[cur].get("parentWorktreeId") or ""
            if p_local:
                cur = (cur[0], p_local)
                continue
            missing.add(cur)
            break
        else:
            break

for e, wid in sorted(missing):
    print(f"{e}\t{wid}")
PY
)"
  [ -n "$need" ] || break
  while IFS=$'\t' read -r env wid; do
    if [ -n "$env" ] && [ -n "$wid" ]; then
      fetch_show "$env" "$wid" || break
    fi
  done <<< "$need"
done

python3 - "$TMP/state.json" "$TMP/shows.tsv" "$TMP/budget.err" "$HOP_MAX" <<'PY'
import json, os, sys
def _crash(exc_type, exc, tb):
    print("UNREACHABLE local internal-error(" + exc_type.__name__ + ")")
    sys.stdout.flush()
    os._exit(3)
sys.excepthook = _crash
hop_max = int(sys.argv[4])

st = json.load(open(sys.argv[1]))
budget_file = sys.argv[3]
shows = {}
with open(sys.argv[2]) as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line:
            continue
        env, wid, rc_s, fpath = line.split("\t", 3)
        rc = int(rc_s)
        if rc != 0:
            shows[(env, wid)] = ("ERR", None)
            continue
        try:
            d = json.load(open(fpath))
        except Exception:
            shows[(env, wid)] = ("ERR", None)
            continue
        if not isinstance(d, dict) or d.get("ok") is not True:
            shows[(env, wid)] = ("ERR", None)
            continue
        res = d.get("result")
        w = res.get("worktree") if isinstance(res, dict) else None
        if not isinstance(w, dict):
            shows[(env, wid)] = ("ERR", None)
            continue
        shows[(env, wid)] = ("OK", w)

all_wt = {}
by_env_inst = {}
for _, rec in st["all_wt"].items():
    k = (rec["env"], rec["wid"])
    # Enrich instanceId from `worktree show` if `worktree ps` omitted it.
    if not rec.get("instanceId"):
        sh_st, sh_w = shows.get(k, (None, None))
        if sh_st == "OK" and isinstance(sh_w, dict) and isinstance(sh_w.get("instanceId"), str):
            rec["instanceId"] = sh_w["instanceId"]
    all_wt[k] = rec
    if rec.get("instanceId"):
        by_env_inst.setdefault((rec["env"], rec["instanceId"]), []).append(k)

host_inst = st.get("host_inst") or {}
inst_to_hosts = {}
for e, iid in host_inst.items():
    if iid:
        inst_to_hosts.setdefault(iid, []).append(e)

root_key = tuple(st["root_key"]) if st["root_key"] else None
root_set = {tuple(k) for k in st.get("root_keys") or []}
checked_hosts = set(st["checked_hosts"])
unreach_wl_hosts = set(st["unreach_wl_hosts"])
ignored_omitted = sorted(st.get("ignored_omitted") or [])
self_host = st["self_host"]

unreach_lines = list(st["unreach"])
unverified_wt = []
if os.path.exists(budget_file):
    try:
        benv = open(budget_file).read().strip() or (self_host or "local")
    except Exception:
        benv = self_host or "local"
    unreach_lines.append((benv, "budget-exceeded"))
found_lines = []

def one_parent(matches):
    """the one worktree a cross-store parent names: rows that share a path are one worktree; two paths stay ambiguous"""
    if matches and len({all_wt[m]["path"] or ("id:" + m[1]) for m in matches}) == 1:
        return matches[0]
    return None

def resolve_cross(p_cross, child_env=""):
    p_install = p_cross.get("installationId") or ""
    p_inst = p_cross.get("instanceId") or ""
    p_env_hint = p_cross.get("environment") or p_cross.get("environmentName") or ""

    if not p_install or not p_inst:
        return None, None

    ih = inst_to_hosts.get(p_install, [])
    if len(ih) > 1:
        # Two hosts reporting the same installationId (copied profile): neither is unique.
        return None, None
    if len(ih) == 1:
        target_env = ih[0]
        matches = by_env_inst.get((target_env, p_inst), [])
        one = one_parent(matches)
        if one is not None:
            return one, None
        if len(matches) > 1:
            return None, None
        if target_env in unreach_wl_hosts:
            return None, (target_env, "parent-unverified")
        return None, None

    # a host whose reply names no installationId may be the one that holds the parent
    # (not the child's own host: its parent is in another installation; and only the host the lineage names, when it names one)
    no_inst = sorted(e for e in checked_hosts if e not in host_inst and e not in unreach_wl_hosts and e != child_env
                     and (not p_env_hint or e == p_env_hint))
    if no_inst:
        return None, (no_inst[0], "parent-unverified")
    if p_env_hint and (p_env_hint in unreach_wl_hosts or p_env_hint not in checked_hosts):
        return None, (p_env_hint, "parent-unverified")
    if unreach_wl_hosts or (self_host and self_host not in checked_hosts):
        host_tag = self_host if (self_host and self_host not in checked_hosts) else sorted(unreach_wl_hosts)[0]
        return None, (host_tag, "parent-unverified")
    if ignored_omitted:
        # No host answers to this installationId and a server was left out through health.ignore_hosts: the parent may
        # sit there. Report the worktree unverified (exit 3), never as a missing parent that asks for a new one, and name no
        # server: which one holds the parent is not known.
        return None, ("", "ignored-server")
    return None, None

def get_parent_edge(cur_env, cur_wid):
    sh_st, sh_w = shows.get((cur_env, cur_wid), (None, None))
    if sh_st == "ERR":
        return "ERR", None
    if sh_st == "OK":
        p_local = sh_w.get("parentWorktreeId") or ""
        csl = sh_w.get("crossStoreLineage")
        p_cross = csl.get("parent") if isinstance(csl, dict) else None
        if p_local:
            return "LOCAL", p_local
        if isinstance(p_cross, dict) and (p_cross.get("installationId") or p_cross.get("instanceId") or p_cross.get("workspaceKey")):
            return "CROSS", p_cross
        return "NONE", None
    rec = all_wt.get((cur_env, cur_wid))
    if rec and rec.get("parentWorktreeId"):
        return "LOCAL", rec["parentWorktreeId"]
    return "NONE", None

if not os.path.exists(budget_file):
    # Rows of one path are one worktree, but the parent of EVERY row is read: the outcome of each row is set aside, and one result
    # per host and path is kept below. Rows that agree give one result; rows that disagree (one has a parent the other lacks) leave
    # the path unverified, so the report never depends on the order of the list.
    row_out = {}   # (env, path or id) -> [(label, found, unreach, unverified, via)], one per row, in list order

    def path_key(k):
        return (k[0], (all_wt.get(k) or {}).get("path") or ("id:" + k[1]))

    def set_aside(env, wid, label, n_found, n_unreach, n_unver, visited=()):
        key = path_key((env, wid))
        # via: the paths the walk of this row passed through, its own not counted (a path whose rows disagree taints every chain through it)
        via = {path_key(k) for k in visited} - {key}
        row_out.setdefault(key, []).append((label, found_lines[n_found:], unreach_lines[n_unreach:], unverified_wt[n_unver:], via))
        del found_lines[n_found:], unreach_lines[n_unreach:], unverified_wt[n_unver:]

    for env, wid, label in st["candidates"]:
        n_found, n_unreach, n_unver = len(found_lines), len(unreach_lines), len(unverified_wt)
        sh_st, _ = shows.get((env, wid), ("ERR", None))
        if sh_st == "ERR":
            found_lines.append(f"UNKNOWN-WT {env} {label} (ERR)")
            set_aside(env, wid, label, n_found, n_unreach, n_unver)
            continue

        cur = (env, wid)
        visited = set()
        hop = 0
        while True:
            if cur in root_set:
                break
            if cur in visited or hop > hop_max:
                found_lines.append(f"ORPHAN-WT {env} {label} (CYCLE)")
                break
            visited.add(cur)
            kind, val = get_parent_edge(cur[0], cur[1])
            if kind == "ERR":
                found_lines.append(f"UNKNOWN-WT {env} {label} (ERR)")
                break
            if kind == "NONE":
                tag = "NONE" if hop == 0 else "BROKEN-CHAIN"
                found_lines.append(f"ORPHAN-WT {env} {label} ({tag})")
                break
            if kind == "LOCAL":
                nxt = (cur[0], val)
                if nxt in root_set:
                    break
                if nxt in all_wt:
                    cur = nxt
                    hop += 1
                    continue
                if cur[0] in unreach_wl_hosts:
                    unreach_lines.append((cur[0], "parent-unverified"))
                else:
                    found_lines.append(f"ORPHAN-WT {env} {label} (MISSING-PARENT)")
                break
            if kind == "CROSS":
                nxt, unreach_info = resolve_cross(val, cur[0])
                if unreach_info and unreach_info[1] == "ignored-server":
                    unverified_wt.append((env, label))
                    break
                if unreach_info:
                    unreach_lines.append(unreach_info)
                    break
                if nxt is None:
                    found_lines.append(f"ORPHAN-WT {env} {label} (MISSING-PARENT)")
                    break
                if nxt in root_set:
                    break
                cur = nxt
                hop += 1
        set_aside(env, wid, label, n_found, n_unreach, n_unver, visited)

    def rows_agree(rows):
        # the label is part of each line: compare the outcomes with the label taken out
        return len({(tuple(f.replace(lb, "\0") for f in fl), tuple(ul), tuple(uv)) for lb, fl, ul, uv, _via in rows}) == 1

    # the paths whose rows disagree, and every row whose walk passed through one of them: its outcome hangs on which row of that path
    # the parent id named (or which one came first in the list), so it is unverified, whatever the walk ended with (#460)
    # A path can start to disagree only when one of its own rows is rewritten, so this repeats until nothing changes (a row is rewritten once)
    while True:
        disagree = {key for key, rows in row_out.items() if not rows_agree(rows)}
        after = {key: [(lb, [], [], [(key[0], lb)], via) if via & disagree else (lb, fl, ul, uv, via) for lb, fl, ul, uv, via in rows]
                 for key, rows in row_out.items()}
        if after == row_out:
            break
        row_out = after

    for (env, _k), rows in row_out.items():
        if rows_agree(rows):
            found_lines.extend(rows[0][1]); unreach_lines.extend(rows[0][2]); unverified_wt.extend(rows[0][3])
        else:
            unverified_wt.append((env, rows[0][0]))


# a verified ROOT-TERM stands without the root and without the rest of the walk: also when the root is unresolved or the budget ran out
for env, h, p in st["root_terms"]:
    found_lines.append(f"ROOT-TERM {env} {h} {p}")

seen_u = set()
for env, reason in unreach_lines:
    key = (env, reason)
    if key in seen_u:
        continue
    seen_u.add(key)
    print(f"UNREACHABLE {env} {reason}")

root_unresolved = st.get("root_unresolved")
if root_unresolved:
    print(f"ROOT-UNRESOLVED {root_unresolved[0]} {root_unresolved[1]}")
    for line in found_lines:
        print(line)
    sys.exit(3)

# one line per worktree whose parent may sit on a server that health.ignore_hosts leaves out; exit 3 like any unknown
for env, label in unverified_wt:
    print(f"UNVERIFIED-WT {env} {label} (parent-unverified)")

for line in found_lines:
    print(line)

if seen_u or unverified_wt:
    sys.exit(3)
if found_lines:
    sys.exit(1)
sys.exit(0)
PY
