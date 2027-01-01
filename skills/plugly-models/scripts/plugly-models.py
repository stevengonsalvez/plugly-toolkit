#!/usr/bin/env python3
"""plugly-models: list every Claude session across Plugly hosts with its current model. Read-only.

`plugly terminal list` carries only the model a session was launched with (`agentModel`). The current
/model shows in Claude Code's footer ("opus-5.5 · eff high"), so this reads each Claude terminal's
screen (`plugly terminal read --screen`) and parses the last footer, in parallel, on this machine and
on every saved environment (`plugly host list`).

  plugly-models.py                      table, opus first, with counts
  plugly-models.py --model opus         only one family: opus | sonnet | haiku | fable
  plugly-models.py --host claude-gcp    only these hosts (repeatable; "local" or "this machine" = this machine)
  plugly-models.py --worktree 'sport*'  glob on the worktree name
  plugly-models.py --state idle         idle | busy | dialog
  plugly-models.py --counts             only the per-model counts
  plugly-models.py --json               machine-readable
  plugly-models.py --all                also list panes with no model line (shells, menus)
  plugly-models.py --self-test          run the built-in checks

Exit code: 0, or 2 when plugly is missing or --host names an unknown host. A host or screen that cannot be read
is listed (unreachable / unread), never skipped silently.
"""
import argparse, concurrent.futures as cf, fnmatch, json, os, re, shutil, subprocess, sys

os.environ["PATH"] = os.environ.get("PATH", "") + ":/opt/homebrew/bin:/usr/local/bin:/Applications/Plugly.app/Contents/Resources/bin"
# footer line only: starts the line, effort optional, so a subagent row ("  ⎿ opus-5.5 ...") cannot match.
# The bundled status line prints "opus-4.7", "opus-4.7·1m" or, from a model id, "opus-4-5-20251101"; a "[1m]" suffix is also read.
MODEL_RE = re.compile(r"^[ \t]*((?:opus|sonnet|haiku|fable)-[0-9][-0-9.]*(?:·1m|\[[0-9a-z]+\])?)(?: · (?:eff ([a-z]+))?|[ \t]*$)", re.M)
# The footer is in the status rows under the LAST input box of the screen (its bottom border is the last rule row), and nothing but
# status rows follows. The bundled status line prints a folder and git row, then the model row, then (with the Reflect helper) up to
# four timeline rows; Claude itself may add a permission row. A model higher up, or one followed by the shell of a session that
# ended, is scrollback, not the session.
BOX_EDGE_RE = re.compile(r"^[ \t]*[╭╰┌└]?[─━═]{3,}[╮╯┐┘]?[ \t]*$")
ROWS_BEFORE_MODEL = 1    # the folder and git row
# a timeline row ("TOK: ..."), the permission row ("⏵⏵ ..."), or one of Claude's own hints
STATUS_AFTER_RE = re.compile(r"^[ \t]*(?:[A-Z]{2,5}:(?: |$)|[⏵⏸]|\? for shortcuts|Press \S+ again to |[0-9]+% until auto-compact)")
ROWS_AFTER_MODEL = 5
# a menu: its controls, or a question together with at least two numbered options ("Do you want to refactor this?" alone is text)
MENU_CONTROL_RE = re.compile(r"What do you want to do|Enter to confirm|Switch model\?|Enter to select|Esc to cancel")
MENU_QUESTION_RE = re.compile(r"Do you want to |Would you like to ")
OPTION_ROW_RE = re.compile(r"^[ \t│]*(?:❯ ?)?[0-9]+\. +\S", re.M)
SELECTED_OPTION_RE = re.compile(r"^[ \t│]*❯ ?[0-9]+\. +\S", re.M)
LIMIT_RE = re.compile(r"weekly limit|usage limit reached|limit reached")
LOCAL_NAMES = {"local", "this machine"}
OTHER_AGENTS = {"codex", "copilot", "antigravity", "gemini", "opencode", "devin", "cursor"}
ORDER = {"opus": 0, "fable": 1, "sonnet": 2, "haiku": 3, "none": 9, "unread": 8}


def repair(s):
    """a title cut mid-emoji holds a lone surrogate that print() cannot encode; control characters (C0, DEL, C1) would act on the terminal"""
    s = s.encode("utf-16", "surrogatepass").decode("utf-16", "replace")
    return re.sub(r"[\x00-\x1f\x7f-\x9f]", "\ufffd", s)


def plugly_parse(text):
    d = json.loads(text)
    return d if isinstance(d, dict) else None


def plugly(args, timeout):
    try:
        r = subprocess.run([shutil.which("plugly") or "plugly", *args, "--json"], capture_output=True, timeout=timeout)
        # json.loads accepts a lone surrogate escape (a title cut mid-emoji) that strict parsers reject
        return plugly_parse(r.stdout.decode("utf-8", "replace"))
    except Exception:
        return None


def env_args(env):
    return ["--environment", env]   # "local" pins the read to this machine's own Plugly runtime


def list_cut(res):
    """a terminal list that holds fewer terminals than it says it has, or says it was cut"""
    tc, rows = res.get("totalCount"), res.get("terminals")
    return bool(res.get("truncated")) or (isinstance(tc, (int, float)) and not isinstance(tc, bool) and isinstance(rows, list) and tc > len(rows))


def worktree_name(t):
    return repair((t.get("worktreePath") or t.get("worktreeId") or "").rstrip("/").split("/")[-1])


def probe(env, t):
    """-> dict for one terminal; model 'none' when no footer is visible, 'unread' when the screen read failed"""
    d = plugly(["terminal", "read", *env_args(env), "--terminal", t.get("handle", ""), "--screen"], 30)
    wt = worktree_name(t)
    row = dict(host=repair(env), worktree=wt, title=repair(t.get("title") or "")[:60], handle=repair(str(t.get("handle", ""))))
    term = ((d or {}).get("result") or {}).get("terminal") or {}
    tail = term.get("tail")
    unread = dict(row, model="unread", family="unread", effort="", state="unknown")
    if not d or not d.get("ok") or tail is None:
        return unread
    if term.get("status") == "exited":   # checked first: an ended pane is not Claude, whatever its screen holds
        return dict(row, model="none", family="none", effort="", state="idle")
    # a read that is not the rendered screen (the accumulated stream, or "screen-unavailable") can show an old footer
    if term.get("source") not in (None, "screen"):
        return unread
    lines = tail if isinstance(tail, list) else str(tail).split("\n")
    lines = [x if isinstance(x, str) else str(x) for x in lines]
    shown = [x for x in lines if x.strip()]
    if not shown:
        return unread   # a blank screen says nothing: not a shell, not Claude
    model, eff = "none", ""
    edges = [i for i, x in enumerate(shown) if BOX_EDGE_RE.match(x)]
    if edges:
        status = shown[edges[-1] + 1:]
        for k, srow in enumerate(status):
            m = MODEL_RE.findall(srow)
            if m and k <= ROWS_BEFORE_MODEL and len(status) - 1 - k <= ROWS_AFTER_MODEL \
                    and all(STATUS_AFTER_RE.match(x) for x in status[k + 1:]):
                model, eff = m[-1]
                break
    recent = "\n".join(shown[-14:])
    state = "idle"
    if "esc to interrupt" in recent:
        state = "busy"
    elif LIMIT_RE.search("\n".join(shown[-6:])):
        state = "dialog"   # a limit notice near the bottom; the same words in the transcript above a busy turn do not count
    near = "\n".join(shown[-10:])
    # a numbered list typed in the input box looks the same as a menu between rules; it is read as a menu on purpose, so a pane that
    # waits for an answer is never called idle
    options = len(OPTION_ROW_RE.findall(near))
    if MENU_CONTROL_RE.search(near) or (options >= 2 and (MENU_QUESTION_RE.search(near) or SELECTED_OPTION_RE.search(near))):
        state = "dialog"
    return dict(row, model=model, family=model.split("-")[0] if model != "none" else "none", effort=eff, state=state)


def main():
    ap = argparse.ArgumentParser(description="List Claude sessions and their current model across Plugly hosts (read-only).")
    ap.add_argument("--model", choices=["opus", "sonnet", "haiku", "fable"])
    ap.add_argument("--host", action="append", help="host name (repeatable); local = this machine")
    ap.add_argument("--worktree", help="glob on the worktree name, e.g. 'sporthead-*'")
    ap.add_argument("--state", choices=["idle", "busy", "dialog"])
    ap.add_argument("--counts", action="store_true", help="only the per-model counts")
    ap.add_argument("--all", action="store_true", help="also list panes with no model line")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--jobs", type=int, default=10, help="parallel screen reads (default 10)")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if not shutil.which("plugly"):
        print("plugly CLI not found", file=sys.stderr); sys.exit(2)

    remote_asked = [h for h in (a.host or []) if h not in LOCAL_NAMES]
    local_only = bool(a.host) and not remote_asked
    if local_only:   # a scan of this machine needs no host list: no call, no wait, no blind spot
        hostfail, hosts = False, []
    else:
        hosts_json = plugly(["host", "list"], 60) or {}
        hosts = (hosts_json.get("result") or {}).get("hosts")
        hostfail = not hosts_json.get("ok") or not isinstance(hosts, list)   # no array is a failed list, not an empty one
        hosts = hosts if isinstance(hosts, list) else []
    envs = ["local"] + [h["name"] for h in hosts if isinstance(h, dict) and h.get("kind") == "environment" and h.get("name")]
    if hostfail and remote_asked:
        print(f"host list failed, cannot resolve: {', '.join(remote_asked)}", file=sys.stderr)
        sys.exit(2)
    if a.host:
        want = ["local" if h in LOCAL_NAMES else h for h in a.host]
        unknown = [h for h in a.host if h not in LOCAL_NAMES and h not in envs]
        if unknown:
            print(f"unknown host: {', '.join(unknown)}. known: this machine (local), {', '.join(e for e in envs if e != 'local')}", file=sys.stderr)
            sys.exit(2)
        envs = [e for e in envs if e in want]
    hostfail_shown = hostfail
    unreachable, work = (["saved environments (host list failed)"] if hostfail_shown else []), []
    for e in envs:
        d = plugly(["terminal", "list", *env_args(e), "--limit", "1000"], 120)
        res = (d or {}).get("result") or {}
        if d and d.get("ok") and list_cut(res):   # cut at the limit: ask once for a much larger page
            d2 = plugly(["terminal", "list", *env_args(e), "--limit", "10000"], 180)
            if d2 and d2.get("ok") and isinstance((d2.get("result") or {}).get("terminals"), list):
                d, res = d2, d2["result"]
        if not d or not d.get("ok") or not isinstance(res.get("terminals"), list):
            unreachable.append(repair(e)); continue
        if list_cut(res) or (res.get("hostScope") or {}).get("omittedHostIds"):
            unreachable.append(f"{repair(e)} (partial)")
        for t in res["terminals"]:
            if (t.get("agentIdentity") or "claude") in OTHER_AGENTS:
                continue   # a Codex, Copilot or other agent pane has no Claude status line
            if a.worktree and not fnmatch.fnmatch(worktree_name(t), a.worktree):
                continue   # a one-lane check reads one screen, not every screen
            work.append((e, t))
    with cf.ThreadPoolExecutor(max(1, a.jobs)) as ex:
        rows = list(ex.map(lambda x: probe(*x), work))

    if a.model:   # unread rows stay: they might be the model asked for
        rows = [r for r in rows if r["family"] in (a.model, "unread")]
    if a.state:
        rows = [r for r in rows if r["state"] == a.state or r["family"] == "unread"]
    counts = {}
    for r in rows:
        counts[r["family"]] = counts.get(r["family"], 0) + 1
    shown = [r for r in rows if a.all or r["family"] != "none"]
    unread = counts.get("unread", 0)
    shown.sort(key=lambda r: (ORDER.get(r["family"], 5), r["host"], r["worktree"]))

    if a.json:
        print(json.dumps({"unreachable": unreachable, "hostListFailed": hostfail_shown, "counts": counts, "sessions": shown}, indent=1)); return
    print("sessions by model: " + (", ".join(f"{k} {v}" for k, v in sorted(counts.items(), key=lambda kv: ORDER.get(kv[0], 5))) or "none")
          + (f" | not read: {', '.join(unreachable)}" if unreachable else "")
          + (f" | unread screens: {unread}" if unread else ""))
    if a.counts:
        return
    print("(unread = screen read failed; none = a shell, another agent or a pane showing a menu in place of the status line; add --all to list them)")
    for r in shown:
        print(f'{r["family"]:7s} {r["host"]:15s} {r["worktree"][:34]:34s} {r["model"][:22]:22s} {r["effort"]:6s} {r["state"]:7s} {r["title"][:40]}')


def self_test():
    import tempfile
    found = lambda text: [m for m in MODEL_RE.findall(text)]
    assert found("  opus-5.5[1m] · eff high · ctx 3%") == [("opus-5.5[1m]", "high")]
    assert found("sonnet-5.5 · eff med") == [("sonnet-5.5", "med")]
    assert found("  sonnet-5.5 · 🟢 0/50 · ctx 31%") == [("sonnet-5.5", "")]
    assert found("a\n  haiku-4.5 · eff low\n  fable-1 · eff high\n") == [("haiku-4.5", "low"), ("fable-1", "high")]
    assert not any(found(x) for x in ("sonnet", "haikus", "opus-", "fable-the-story"))
    assert plugly_parse("[]") is None and plugly_parse('{"ok":true}') == {"ok": True}
    assert not found("  ⎿ opus-5.5 · eff high  (subagent)") and not found("use opus-5.5 · eff high here")
    assert repair("lead \ud83d") == "lead \ufffd"
    repair("lead \ud83d").encode("utf-8")
    with tempfile.TemporaryDirectory() as d:
        fake = os.path.join(d, "plugly")
        with open(fake, "w") as f:
            f.write('#!/bin/sh\n[ -n "$FAKE_HOSTFAIL" ] && { echo "$FAKE_HOSTFAIL"; exit 0; }\necho \'{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"},{"kind":"environment","name":"box1"}]}}\'\n')
        os.chmod(fake, 0o755)
        env = dict(os.environ, PATH=d + ":" + os.environ.get("PATH", ""))
        r = subprocess.run([sys.executable, "-I", __file__, "--host", "nope"], capture_output=True, text=True, env=env)
        assert r.returncode == 2 and "nope" in r.stderr and "box1" in r.stderr, (r.returncode, r.stderr)
        r = subprocess.run([sys.executable, "-I", __file__, "--counts"], capture_output=True, text=True, env=dict(env, FAKE_HOSTFAIL='{"ok":false}'))
        assert "not read:" in r.stdout and "saved environments (host list failed)" in r.stdout, r.stdout
        for bad in ('{"ok":false}', "[]"):
            r = subprocess.run([sys.executable, "-I", __file__, "--host", "box1"], capture_output=True, text=True, env=dict(env, FAKE_HOSTFAIL=bad))
            assert r.returncode == 2 and "host list failed, cannot resolve: box1" in r.stderr, (bad, r.returncode, r.stderr)
    # round of #236: formats, live footer, unread screens, states
    assert found("  opus-4.7·1m · eff high") == [("opus-4.7·1m", "high")] and found("sonnet-4.6·1m") == [("sonnet-4.6·1m", "")]
    assert found("opus-4-5-20251101 · eff low") == [("opus-4-5-20251101", "low")] and not found("opus-x-1 · eff low")
    real_plugly = globals()["plugly"]
    def read(tail, source="screen", status="running"):
        body = {"handle": "h", "status": status, "tail": tail}
        if source:
            body["source"] = source
        globals()["plugly"] = lambda args, timeout: {"ok": True, "result": {"terminal": body}}
        return probe("local", {"handle": "h", "worktreePath": "/w/lane"})
    foot = "  opus-5.5 · eff high · ctx 3%"
    edge = "╰" + "─" * 30 + "╯"
    live = lambda *above: [*above, "│ > │", edge, foot]
    assert read(live("x"))["model"] == "opus-5.5"
    assert read(live("x"), source=None)["model"] == "opus-5.5", "a read with no source field is the screen"
    assert read(live("x") + ["", "  "])["model"] == "opus-5.5", "blank rows after the footer do not hide it"
    assert read(live("x"), source="stream")["family"] == "unread" and read(live("x"), source="screen-unavailable")["family"] == "unread"
    assert read(["", "  ", ""])["family"] == "unread" and read([])["family"] == "unread"
    assert read([edge, foot] + ["$ ls"] * 10)["family"] == "none", "a footer in scrollback is not a live footer"
    assert read([edge, foot, "Resume this session with: claude --resume x", "$ "])["family"] == "none", "a session that ended leaves its footer behind"
    assert read(["x", foot])["family"] == "none", "a model row with no input box above it is not the footer"
    assert read(live("x"), status="exited")["family"] == "none" and read(["", " "], status="exited")["family"] == "none"
    assert read(["weekly limit reached earlier", "esc to interrupt"] + live())["state"] == "busy"
    assert read(["You have hit your weekly limit"] + live())["state"] == "dialog"
    assert read(["You have hit your weekly limit"] + ["row"] * 7 + live())["state"] == "idle", "a limit notice far above is transcript"
    assert read(["... esc to interrupt", "Do you want to proceed?", "  1. Yes", "  2. No"] + live())["state"] == "dialog"
    assert read(["Do you want to refactor this?"] + live("all good"))["state"] == "idle", "a question in the text is not a menu"
    assert read(["esc to interrupt", "Would you like to continue?"] + live())["state"] == "busy"
    assert read(["esc to interrupt", "│ ❯ 1. fix it"] + live())["state"] == "busy", "one numbered row typed in the input is not a menu"
    assert read(["Select a model", "Enter to confirm", "Esc to cancel"] + live())["state"] == "dialog"
    assert read(["all good"] + live())["state"] == "idle"
    assert read(["esc to interrupt"] + [""] * 15 + live())["state"] == "busy", "blank rows do not push the busy marker out"
    assert repair("a\x1b[31mb\x9bc\x07") == "a\ufffd[31mb\ufffdc\ufffd" and repair("plain") == "plain"
    globals()["plugly"] = real_plugly
    with tempfile.TemporaryDirectory() as d:
        fake = os.path.join(d, "plugly")
        log = os.path.join(d, "calls.log")
        with open(fake, "w") as f:
            f.write("""#!/bin/sh
echo "$*" >> "$FAKE_LOG"
case "$1 $2" in
  "host list") [ -n "$FAKE_HOSTS" ] && { echo "$FAKE_HOSTS"; exit 0; }
    [ -n "$FAKE_HOSTFAIL" ] && { echo '{"ok":false}'; exit 0; }
    echo '{"ok":true,"result":{"hosts":[{"kind":"local","name":"this machine"}]}}' ;;
  "terminal list")
    [ "$FAKE_LIST" = cut ] && { echo '{"ok":true,"result":{"truncated":true,"terminals":[{"handle":"t1","worktreePath":"/w/alpha"}]}}'; exit 0; }
    [ "$FAKE_LIST" = short ] && { echo '{"ok":true,"result":{"totalCount":2,"terminals":[{"handle":"t1","worktreePath":"/w/alpha"}]}}'; exit 0; }
    [ "$FAKE_LIST" = ctl ] && { printf '%s\\n' '{"ok":true,"result":{"terminals":[{"handle":"t1","title":"a\\u001b[31mred","worktreePath":"/w/al\\u0007pha"}]}}'; exit 0; }
    case "$*" in *"--limit 10000"*) echo '{"ok":true,"result":{"terminals":[{"handle":"t1","worktreePath":"/w/alpha"},{"handle":"t2","worktreePath":"/w/beta"}]}}' ;;
      *) echo '{"ok":true,"result":{"truncated":true,"terminals":[{"handle":"t1","worktreePath":"/w/alpha"}]}}' ;; esac ;;
  "terminal read") echo '{"ok":true,"result":{"terminal":{"source":"screen","status":"running","tail":["╰──────────╯","  opus-5.5 · eff high"]}}}' ;;
esac
""")
        os.chmod(fake, 0o755)
        env = dict(os.environ, PATH=d + ":" + os.environ.get("PATH", ""), FAKE_LOG=log)
        r = subprocess.run([sys.executable, "-I", __file__, "--json", "--worktree", "beta"], capture_output=True, text=True, env=env)
        out = json.loads(r.stdout)
        assert [x["worktree"] for x in out["sessions"]] == ["beta"] and out["hostListFailed"] is False, r.stdout
        calls = open(log).read()
        assert calls.count("terminal read") == 1 and "--limit 10000" in calls, calls
        r = subprocess.run([sys.executable, "-I", __file__, "--json", "--host", "local"], capture_output=True, text=True, env=dict(env, FAKE_HOSTFAIL="1"))
        out = json.loads(r.stdout)
        assert r.returncode == 0 and out["unreachable"] == [] and out["hostListFailed"] is False, (r.returncode, r.stdout, r.stderr)
        open(log, "w").close()
        r = subprocess.run([sys.executable, "-I", __file__, "--json", "--host", "this machine"], capture_output=True, text=True, env=dict(env, FAKE_HOSTFAIL="1"))
        assert r.returncode == 0 and "host list" not in open(log).read(), "--host local makes no host list call"
        for mode in ("cut", "short"):   # still cut after the retry: shown as partial, not as the whole
            r = subprocess.run([sys.executable, "-I", __file__, "--json"], capture_output=True, text=True, env=dict(env, FAKE_LIST=mode))
            assert json.loads(r.stdout)["unreachable"] == ["local (partial)"], (mode, r.stdout)
        r = subprocess.run([sys.executable, "-I", __file__, "--json", "--all"], capture_output=True, text=True, env=dict(env, FAKE_LIST="ctl"))
        assert r.returncode == 0 and "\x1b" not in r.stdout and "\x07" not in r.stdout and "\\u001b" not in r.stdout, r.stdout
        for bad in ('{"ok":true,"result":{}}', '{"ok":true,"result":{"hosts":null}}'):   # no host array: the list failed, no crash
            r = subprocess.run([sys.executable, "-I", __file__, "--json"], capture_output=True, text=True, env=dict(env, FAKE_HOSTS=bad))
            out = json.loads(r.stdout)
            assert r.returncode == 0 and out["hostListFailed"] is True, (bad, r.returncode, r.stdout, r.stderr)
        r = subprocess.run([sys.executable, "-I", __file__, "--json"], capture_output=True, text=True, env=dict(env, FAKE_HOSTFAIL="1"))
        out = json.loads(r.stdout)
        assert out["hostListFailed"] is True and out["unreachable"] == ["saved environments (host list failed)"], r.stdout
    print("self-test ok")


if __name__ == "__main__":
    main()
