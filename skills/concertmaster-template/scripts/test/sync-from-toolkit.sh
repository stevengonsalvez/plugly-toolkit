#!/usr/bin/env bash
# cm-test: rm-cleanup (its EXIT trap rm -rf-s its own mktemp dir; CM_TEST_KEEP_TMP=1 keeps it)
# sync-from-toolkit.sh test: scratch project directories only. Asserts the engine is copied or
# refreshed, the project's config.yaml and other config.*.yaml are byte-identical afterwards, the
# SKILL.md frontmatter of the project survives, a dry run changes nothing, project-only files are
# kept unless --prune, a second run is a no-op, and bad input is refused. The project overlay
# (references/project-local.md) is created as a stub with one section per hook point, then never
# written, listed or pruned again, and the sync reports hook points it lacks and sections that
# match no hook point; every hook marker in the engine docs is documented in references/overlay.md.
#
#   scripts/test/sync-from-toolkit.sh         # exit 0 when every case passes
set -uo pipefail
SRC="$(cd "$(dirname "$0")/../.." && pwd)"
SYNC="$SRC/scripts/sync-from-toolkit.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/cm-sync-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$ROOT" ] && [ -d "$ROOT" ] || { echo "temp dir missing" >&2; exit 1; }
trap '[ "${CM_TEST_KEEP_TMP:-}" = 1 ] && echo "cm-test: CM_TEST_KEEP_TMP set, kept $ROOT" >&2 || rm -rf -- "${ROOT:?}"' EXIT
# hermetic: no config from the caller's environment or home, only what a case writes
unset CM_CONFIG; export CM_HOME="$ROOT/cm-home"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want '$3' got '$2'"; fail=1; fi; }
tree_hash() { (cd "$1" && find . -type f | LC_ALL=C sort | xargs cksum | cksum); }

T="$ROOT/project/.agents/skills/concertmaster"
mkdir -p "$T"
printf 'schema: concertmaster.config/v1\nproject:\n  name: Acme\nworktrees:\n  plugly_repo: acme-app\n' > "$T/config.yaml"
printf 'project:\n  name: Acme Staging\n' > "$T/config.staging.yaml"
printf 'project:\n  name: Acme\n' > "$T/features.yaml"
CFG_BEFORE="$(cksum < "$T/config.yaml")"; CFG2_BEFORE="$(cksum < "$T/config.staging.yaml")"; FEAT_BEFORE="$(cksum < "$T/features.yaml")"

# --- fresh project: only a config.yaml so far -----------------------------------------------
out="$("$SYNC" "$T" 2>&1)"; rc=$?
check "fresh target: exit 0" "$rc" "0"
check "fresh target: scripts copied" "$([ -x "$T/scripts/lib.sh" ] || [ -f "$T/scripts/lib.sh" ] && echo yes)" "yes"
check "fresh target: executable bit kept" "$([ -x "$T/scripts/mc-emit.sh" ] && echo yes)" "yes"
check "fresh target: references copied" "$([ -f "$T/references/lanes.md" ] && echo yes)" "yes"
check "fresh target: example config copied" "$([ -f "$T/config.example.yaml" ] && echo yes)" "yes"
check "fresh target: config.yaml untouched" "$(cksum < "$T/config.yaml")" "$CFG_BEFORE"
check "fresh target: status example and how-to copied" "$([ -f "$T/features.example.yaml" ] && [ -f "$T/HOW-TO-ADOPT-STATUS.md" ] && [ -f "$T/scripts/status/run.mjs" ] && echo yes)" "yes"
check "fresh target: the project's own features.yaml untouched" "$(cksum < "$T/features.yaml")" "$FEAT_BEFORE"
check "fresh target: config.staging.yaml untouched" "$(cksum < "$T/config.staging.yaml")" "$CFG2_BEFORE"
check "fresh target: no config.yaml created from the example" "$([ -f "$T/config.yaml" ] && grep -c Acme "$T/config.yaml")" "1"
check "fresh target: provenance file written" "$(grep -c '^synced:' "$T/.synced-from")" "1"
case "$out" in *"config.yaml untouched"*) echo "ok   fresh target: summary says config untouched" ;; *) echo "FAIL summary"; fail=1 ;; esac

# --- overlay: stub on first sync, one section per hook point --------------------------------
OV="$T/references/project-local.md"
marker_re='^[[:space:]]*<!-- project-local: \([a-z0-9][a-z0-9-]*\) -->[[:space:]]*$'
HOOKS="$(sed -n "s/$marker_re/\\1/p" "$SRC/SKILL.md" "$SRC"/references/*.md | awk '!seen[$0]++')"
check "overlay: engine docs declare hook points" "$([ "$(printf '%s\n' "$HOOKS" | grep -c .)" -ge 5 ] && echo yes)" "yes"
check "overlay: SKILL.md has a tick-extra hook" "$(printf '%s\n' "$HOOKS" | grep -cx tick-extra)" "1"
check "overlay: lanes.md has a brief-footer hook" "$(sed -n "s/$marker_re/\\1/p" "$SRC/references/lanes.md" | grep -cx brief-footer)" "1"
check "overlay: stub created" "$([ -f "$OV" ] && echo yes)" "yes"
case "$out" in *"create  references/project-local.md"*) echo "ok   overlay: first sync says it creates the stub" ;; *) echo "FAIL create line: $out"; fail=1 ;; esac
missing_sec=""; undocumented=""
for h in $HOOKS; do
  [ "$h" = lane ] && continue
  grep -qx "## $h" "$OV" || missing_sec="$missing_sec $h"
done
for h in $HOOKS; do grep -qF "| \`$h\` |" "$SRC/references/overlay.md" || undocumented="$undocumented $h"; done
check "overlay: stub has a section for every hook point" "$missing_sec" ""
check "overlay: every hook point is documented in overlay.md" "$undocumented" ""
check "overlay: stub has the pending-upstream section" "$(grep -cx '## pending-upstream' "$OV")" "1"
check "overlay: stub has no bare lane section" "$(grep -c '^## lane' "$OV")" "0"
check "overlay: SKILL.md points at the overlay" "$(grep -c 'references/project-local.md' "$T/SKILL.md" | awk '{print ($1 > 0) ? "yes" : "no"}')" "yes"

# --- second run is a no-op ---------------------------------------------------------------------
STUB_HASH="$(cksum < "$OV")"
out="$("$SYNC" "$T" 2>&1)"
case "$out" in *"0 added, 0 updated"*) echo "ok   second run changes nothing" ;; *) echo "FAIL second run: $out"; fail=1 ;; esac
check "second run: stub untouched" "$(cksum < "$OV")" "$STUB_HASH"
case "$out" in *"keep    references/project-local.md (project-owned"*) echo "ok   second run: overlay listed as kept" ;; *) echo "FAIL keep overlay line: $out"; fail=1 ;; esac
case "$out" in *"has no section"*|*"match no hook point"*) echo "FAIL fresh stub reported as incomplete: $out"; fail=1 ;; *) echo "ok   second run: complete stub reports nothing" ;; esac

# --- the project fills its overlay: never overwritten, gaps and orphans reported ---------------
sed -i.tmp '/^## merge-gate$/d' "$OV" && rm -f -- "${OV:?}.tmp"
cat >> "$OV" <<'EOF'

## lane: lane-a
- Run local/acme-app-smoke.sh before every cm:merge-ready.

## retired-hook
- An addendum whose hook point the engine no longer has.

## brief-footer
```text
## not-a-section
```
EOF
OV_HASH="$(cksum < "$OV")"
out="$("$SYNC" --dry-run "$T" 2>&1)"
case "$out" in *"has no section for these hook points"*"  merge-gate"*) echo "ok   dry run: missing hook section reported" ;; *) echo "FAIL missing section report: $out"; fail=1 ;; esac
case "$out" in *"match no hook point"*"  retired-hook"*) echo "ok   dry run: orphaned section reported" ;; *) echo "FAIL orphan report: $out"; fail=1 ;; esac
case "$out" in *"  not-a-section"*) echo "FAIL fenced heading read as a section"; fail=1 ;; *) echo "ok   dry run: headings in code fences are content" ;; esac
case "$out" in *"  lane"*|*"  pending-upstream"*) echo "FAIL lane or pending-upstream reported: $out"; fail=1 ;; *) echo "ok   dry run: lane and pending-upstream sections are valid" ;; esac
case "$out" in *"keep    references/project-local.md (not in the toolkit"*) echo "FAIL overlay listed as a prunable extra"; fail=1 ;; *) echo "ok   dry run: overlay is not an extra file" ;; esac

# --- drift: edited engine file, deleted engine file, project frontmatter, project-only files ---
printf '# local edit\n' >> "$T/scripts/lib.sh"
rm -f -- "${T:?}/scripts/digest.sh"
printf -- '---\nname: concertmaster\ndescription: Acme concertmaster\n---\nstale body\n' > "$T/SKILL.md"
printf '#!/usr/bin/env bash\necho extra\n' > "$T/scripts/acme-extra.sh"
printf 'old\n' > "$T/scripts/lib.sh.bak-20260101"
printf 'project:\n  name: Acme Edited\nworktrees:\n  plugly_repo: acme-app\n' > "$T/config.yaml"; CFG_BEFORE="$(cksum < "$T/config.yaml")"

before="$(tree_hash "$T")"
out="$("$SYNC" --dry-run "$T" 2>&1)"
check "dry run: tree unchanged" "$(tree_hash "$T")" "$before"
case "$out" in *"update  scripts/lib.sh"*"add     scripts/digest.sh"*|*"add     scripts/digest.sh"*"update  scripts/lib.sh"*) echo "ok   dry run: lists the update and the add" ;; *) echo "FAIL dry run listing: $out"; fail=1 ;; esac
case "$out" in *"keep    scripts/acme-extra.sh"*) echo "ok   dry run: project-only file is kept" ;; *) echo "FAIL keep listing"; fail=1 ;; esac

out="$("$SYNC" "$T" 2>&1)"
check "drift: edited script restored" "$(cmp -s "$T/scripts/lib.sh" "$SRC/scripts/lib.sh" && echo same)" "same"
check "drift: deleted script restored" "$([ -f "$T/scripts/digest.sh" ] && echo yes)" "yes"
check "drift: config.yaml untouched" "$(cksum < "$T/config.yaml")" "$CFG_BEFORE"
check "drift: project frontmatter kept" "$(sed -n 2p "$T/SKILL.md")" "name: concertmaster"
check "drift: project description kept" "$(sed -n 3p "$T/SKILL.md")" "description: Acme concertmaster"
check "drift: SKILL.md body replaced" "$(grep -c 'stale body' "$T/SKILL.md")" "0"
check "drift: SKILL.md body is the toolkit's" "$(grep -c '^# Concertmaster' "$T/SKILL.md")" "1"
check "drift: project-only script kept" "$([ -f "$T/scripts/acme-extra.sh" ] && echo yes)" "yes"
check "drift: backup file kept" "$([ -f "$T/scripts/lib.sh.bak-20260101" ] && echo yes)" "yes"
check "drift: project overlay untouched" "$(cksum < "$OV")" "$OV_HASH"
case "$out" in *"documents keys your config.yaml does not set"*"release_tester.prod_url"*) echo "ok   new config keys are reported" ;; *) echo "FAIL missing-key report: $out"; fail=1 ;; esac
out="$("$SYNC" "$T" 2>&1)"
case "$out" in *"0 added, 0 updated"*) echo "ok   run after drift repair changes nothing" ;; *) echo "FAIL repeat after drift: $out"; fail=1 ;; esac

# --- prune --------------------------------------------------------------------------------------
"$SYNC" --prune "$T" >/dev/null 2>&1; check "prune: the run exits 0" "$?" "0"
check "prune: project-only script removed" "$([ -f "$T/scripts/acme-extra.sh" ] && echo yes || echo no)" "no"
check "prune: backup file kept" "$([ -f "$T/scripts/lib.sh.bak-20260101" ] && echo yes)" "yes"
check "prune: config.yaml untouched" "$(cksum < "$T/config.yaml")" "$CFG_BEFORE"
check "prune: config.staging.yaml untouched" "$(cksum < "$T/config.staging.yaml")" "$CFG2_BEFORE"
check "prune: project overlay kept, byte-identical" "$(cksum < "$OV" 2>/dev/null)" "$OV_HASH"

# --- dry run on a fresh project: announces the stub, writes nothing ------------------------------
T2="$ROOT/project2/.agents/skills/concertmaster"
mkdir -p "$T2"; printf 'project:\n  name: Acme\nworktrees:\n  plugly_repo: acme-app\n' > "$T2/config.yaml"
out="$("$SYNC" --dry-run "$T2" 2>&1)"
case "$out" in *"create  references/project-local.md"*) echo "ok   fresh dry run: lists the stub it would create" ;; *) echo "FAIL fresh dry run: $out"; fail=1 ;; esac
check "fresh dry run: no stub written" "$([ -e "$T2/references/project-local.md" ] && echo yes || echo no)" "no"

# --- the config the environment points at is checked like the target's own (plugly-toolkit#235) ---
T6="$ROOT/project-envcfg/.agents/skills/concertmaster"; mkdir -p "$T6/scripts"; printf '# old script\n' > "$T6/scripts/lib.sh"
OLD6="$(cksum < "$T6/scripts/lib.sh")"
printf 'schema: concertmaster.config/v1\ncli: bogus\nworktrees:\n  plugly_repo: acme-app\n' > "$ROOT/env-bad.yaml"
out="$(CM_CONFIG="$ROOT/env-bad.yaml" "$SYNC" "$T6" 2>&1)"; rc=$?
check "CM_CONFIG with an unsupported cli, target without a config: refused (exit 1)" "$rc" "1"
case "$out" in *"$ROOT/env-bad.yaml sets unsupported cli: bogus"*) echo "ok   CM_CONFIG refusal names that file" ;; *) echo "FAIL CM_CONFIG refusal text: $out"; fail=1 ;; esac
check "CM_CONFIG refusal leaves the scripts untouched" "$(cksum < "$T6/scripts/lib.sh")" "$OLD6"
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  plugly_repo: acme-app\n' > "$T6/config.yaml"
out="$(CM_CONFIG="$ROOT/env-bad.yaml" "$SYNC" "$T6" 2>&1)"; rc=$?
check "CM_CONFIG wins over a good target config.yaml (lib.sh order): refused" "$rc" "1"
out="$(CM_CONFIG="$ROOT/no-such.yaml" "$SYNC" "$T6" 2>&1)"; rc=$?
check "CM_CONFIG that cannot be read: refused, the good target config does not stand in (#497)" "$rc" "1"
mkdir -p "$CM_HOME"; printf 'schema: concertmaster.config/v1\ncli: bogus\nworktrees:\n  plugly_repo: acme-app\n' > "$CM_HOME/config.yaml"
out="$(CM_CONFIG=none "$SYNC" --dry-run "$T6" 2>&1)"; rc=$?
check "CM_CONFIG=none drops the CM_CONFIG and CM_HOME files (both bad here): the good target config decides" "$rc" "0"
mv -- "$CM_HOME/config.yaml" "$CM_HOME/config.yaml.off"
# a bad target config is refused whichever file wins (main refuses it): with none, and with a good config of another project in CM_CONFIG
T8="$ROOT/project-badtarget/.agents/skills/concertmaster"; mkdir -p "$T8/scripts"; printf '# old script\n' > "$T8/scripts/lib.sh"; OLD8="$(cksum < "$T8/scripts/lib.sh")"
printf 'schema: concertmaster.config/v1\ncli: bogus\nworktrees:\n  plugly_repo: acme-app\n' > "$T8/config.yaml"
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  plugly_repo: other-app\n' > "$ROOT/env-good.yaml"
out="$(CM_CONFIG=none "$SYNC" "$T8" 2>&1)"; rc=$?
check "bad target config with CM_CONFIG=none: refused (exit 1)" "$rc" "1"
case "$out" in *"$T8/config.yaml sets unsupported cli: bogus"*) echo "ok   none: the refusal names the target config" ;; *) echo "FAIL none refusal text: $out"; fail=1 ;; esac
out="$(CM_CONFIG="$ROOT/env-good.yaml" "$SYNC" "$T8" 2>&1)"; rc=$?
check "bad target config with CM_CONFIG set to a good file of another project: refused (exit 1)" "$rc" "1"
check "both refusals leave the scripts untouched" "$(cksum < "$T8/scripts/lib.sh")" "$OLD8"
# a directory or a pipe as CM_CONFIG: stops before anything is copied, with its path and the reason (the pipe case has a time limit)
mkdir -p "$ROOT/cfg-as-dir"; mkfifo "$ROOT/cfg-as-pipe" 2>/dev/null
T10="$ROOT/project-notfile/.agents/skills/concertmaster"; mkdir -p "$T10/scripts"; cp "$ROOT/env-good.yaml" "$T10/config.yaml"; printf '# old script\n' > "$T10/scripts/lib.sh"; OLD10="$(cksum < "$T10/scripts/lib.sh")"
out="$( . "$SRC/scripts/lib.sh" 2>/dev/null; cm_timeout 20 env CM_CONFIG="$ROOT/cfg-as-dir" "$SYNC" "$T10" 2>&1 </dev/null)"; rc=$?
check "CM_CONFIG is a directory: refused (exit 1)" "$rc" "1"
case "$out" in *"$ROOT/cfg-as-dir is not a regular file"*) echo "ok   directory: the refusal names the path and the reason" ;; *) echo "FAIL directory refusal text: $out"; fail=1 ;; esac
if [ -p "$ROOT/cfg-as-pipe" ]; then
  out="$( . "$SRC/scripts/lib.sh" 2>/dev/null; cm_timeout 20 env CM_CONFIG="$ROOT/cfg-as-pipe" "$SYNC" "$T10" 2>&1 </dev/null)"; rc=$?
  check "CM_CONFIG is a pipe: refused (exit 1) within the time limit, not a hang" "$rc" "1"
  case "$out" in *"$ROOT/cfg-as-pipe is not a regular file"*) echo "ok   pipe: the refusal names the path and the reason" ;; *) echo "FAIL pipe refusal text: $out"; fail=1 ;; esac
fi
check "both refusals leave the scripts untouched" "$(cksum < "$T10/scripts/lib.sh")" "$OLD10"
# an unreadable CM_CONFIG is refused, as lib.sh reads no other file in its place (#497)
T9="$ROOT/project-unreadable/.agents/skills/concertmaster"; mkdir -p "$T9/scripts"; cp "$ROOT/env-good.yaml" "$T9/config.yaml"
cp "$ROOT/env-bad.yaml" "$ROOT/env-bad-locked.yaml"; chmod 000 "$ROOT/env-bad-locked.yaml"
if [ "$(id -u)" != 0 ]; then out="$(CM_CONFIG="$ROOT/env-bad-locked.yaml" "$SYNC" --dry-run "$T9" 2>&1)"; rc=$?; check "an unreadable CM_CONFIG file is refused, the target config does not stand in" "$rc" "1"; fi
chmod 644 "$ROOT/env-bad-locked.yaml"
T7="$ROOT/project-homecfg/.agents/skills/concertmaster"; mkdir -p "$T7/scripts" "$CM_HOME"; printf '# old script\n' > "$T7/scripts/lib.sh"
printf 'schema: concertmaster.config/v1\ncli: bogus\nworktrees:\n  plugly_repo: acme-app\n' > "$CM_HOME/config.yaml"
out="$("$SYNC" "$T7" 2>&1)"; rc=$?
check "CM_HOME/config.yaml with an unsupported cli, target without a config: refused (exit 1)" "$rc" "1"
printf 'worktrees: [unclosed\n  plugly_repo: {\n' > "$CM_HOME/config.yaml"
out="$("$SYNC" "$T7" 2>&1)"; rc=$?
check "an unparsable CM_HOME/config.yaml: refused (exit 1)" "$rc" "1"
HB="$(cksum < "$CM_HOME/config.yaml")"; "$SYNC" --dry-run "$T7" >/dev/null 2>&1
check "the config the environment names is never written" "$(cksum < "$CM_HOME/config.yaml")" "$HB"
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  plugly_repo: acme-app\n' > "$CM_HOME/config.yaml"
out="$("$SYNC" --dry-run "$T7" 2>&1)"; rc=$?
check "a good CM_HOME/config.yaml: the dry run goes on" "$rc" "0"
mv -- "$CM_HOME/config.yaml" "$CM_HOME/config.yaml.off"

# --- refusals ------------------------------------------------------------------------------------
# an unsupported cli is refused BEFORE replacing any scripts
T3="$ROOT/project-legacy-cli/.agents/skills/concertmaster"
mkdir -p "$T3/scripts"
printf 'schema: concertmaster.config/v1\ncli: bogus\nproject:\n  name: Acme\n' > "$T3/config.yaml"
printf '# old script\n' > "$T3/scripts/lib.sh"
OLD_LIB_HASH="$(cksum < "$T3/scripts/lib.sh")"
out="$("$SYNC" "$T3" 2>&1)"; rc=$?
check "unsupported cli: bogus refused before sync (exit 1)" "$rc" "1"
case "$out" in *cli:\ bogus*[Mm]igrate*) echo "ok   unsupported cli: bogus flags migration requirement loudly" ;; *) echo "FAIL legacy cli msg: $out"; fail=1 ;; esac
check "unsupported cli: bogus leaves existing scripts untouched" "$(cksum < "$T3/scripts/lib.sh")" "$OLD_LIB_HASH"
out="$("$SYNC" --dry-run "$T3" 2>&1)"; rc=$?
check "unsupported cli: bogus dry-run also refused loudly (exit 1)" "$rc" "1"
case "$out" in *cli:\ bogus*[Mm]igrate*) echo "ok   unsupported cli: bogus dry-run flags migration requirement" ;; *) echo "FAIL legacy cli dry-run msg: $out"; fail=1 ;; esac

# a configured install without worktrees.plugly_repo (only a removed key, built at run time) is refused before any script is replaced
T4="$ROOT/project-norepo/.agents/skills/concertmaster"
mkdir -p "$T4/scripts"
OLDKEY="$(printf '%s_%s' "o$(printf rc)a" repo)"
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  %s: acme-app\n' "$OLDKEY" > "$T4/config.yaml"
printf '# old script\n' > "$T4/scripts/lib.sh"
OLD4="$(cksum < "$T4/scripts/lib.sh")"
out="$("$SYNC" "$T4" 2>&1)"; rc=$?
check "no worktrees.plugly_repo refused before sync (exit 1)" "$rc" "1"
case "$out" in *"set worktrees.plugly_repo"*) echo "ok   the refusal tells the user to set worktrees.plugly_repo" ;; *) echo "FAIL norepo msg: $out"; fail=1 ;; esac
check "no worktrees.plugly_repo leaves the scripts untouched" "$(cksum < "$T4/scripts/lib.sh")" "$OLD4"
# a config that does not parse is named as such, not reported as a missing key
printf 'worktrees: [unclosed\n  plugly_repo: {\n' > "$T4/config.yaml"
out="$("$SYNC" "$T4" 2>&1)"; rc=$?
check "an unparsable config.yaml refused (exit 1)" "$rc" "1"
case "$out" in *"could not be parsed"*) echo "ok   the refusal says the config could not be parsed" ;; *) echo "FAIL parse msg: $out"; fail=1 ;; esac
check "an unparsable config.yaml leaves the scripts untouched" "$(cksum < "$T4/scripts/lib.sh")" "$OLD4"
# a PATH without yq: the repository scope (worktrees.plugly_repo) cannot be verified, so a configured install is refused, scripts untouched (#239)
NOYQ="$ROOT/noyq-bin"; mkdir -p "$NOYQ"
for t in bash env awk sed cksum cp mkdir mv rm find cat grep head tail sort tr wc dirname basename ls date chmod ln jq git diff cmp printf uname touch tee xargs readlink mktemp od cut uniq tar stat realpath sleep; do
  p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -sf "$p" "$NOYQ/$t"
done
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  %s: acme-app\n' "$OLDKEY" > "$T4/config.yaml"
out="$(PATH="$NOYQ" "$SYNC" "$T4" 2>&1)"; rc=$?
check "without yq a configured install is refused (exit 1)" "$rc" "1"
case "$out" in *"cannot be verified"*"yq"*) echo "ok   the refusal names yq and the scope that cannot be verified" ;; *) echo "FAIL noyq msg: $out"; fail=1 ;; esac
check "without yq the scripts are left untouched" "$(cksum < "$T4/scripts/lib.sh")" "$OLD4"
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  plugly_repo: acme-app\n' > "$T4/config.yaml"
out="$(PATH="$NOYQ" "$SYNC" "$T4" 2>&1)"; rc=$?
check "without yq even a good config is refused: the scope is not read (exit 1)" "$rc" "1"
printf 'schema: concertmaster.config/v1\ncli: plugly\nworktrees:\n  plugly_repo: acme-app\n' > "$T4/config.yaml"
"$SYNC" "$T4" >/dev/null 2>&1; check "with worktrees.plugly_repo the sync runs (exit 0)" "$?" "0"

# --- a config.yaml under scripts/test/fixtures/ is test data, not the project's config -------
FX=scripts/test/fixtures/ownership/config.yaml
T5="$ROOT/project5/.agents/skills/concertmaster"; mkdir -p "$T5"
printf 'schema: concertmaster.config/v1\nproject:\n  name: Acme\nworktrees:\n  plugly_repo: acme-app\n' > "$T5/config.yaml"
"$SYNC" "$T5" >/dev/null 2>&1; check "fixture config: first sync exit 0" "$?" "0"
check "fixture config: a missing fixture config.yaml is added" "$(cmp -s "$SRC/$FX" "$T5/$FX" && echo same)" "same"
mkdir -p "$T5/scripts/local"; printf 'project: nested\n' > "$T5/scripts/local/config.yaml"
ROOTCFG5="$(cksum < "$T5/config.yaml")"; NEST5="$(cksum < "$T5/scripts/local/config.yaml")"
printf 'stale: true\n' > "$T5/$FX"
"$SYNC" "$T5" >/dev/null 2>&1
check "fixture config: one that differs is updated" "$(cmp -s "$SRC/$FX" "$T5/$FX" && echo same)" "same"
check "fixture config: the root config.yaml is byte for byte the same" "$(cksum < "$T5/config.yaml")" "$ROOTCFG5"
check "fixture config: a project-only nested config.yaml outside fixtures is the same" "$(cksum < "$T5/scripts/local/config.yaml")" "$NEST5"
printf 'stale: true\n' > "$T5/$FX"; printf 'x\n' > "$T5/$FX.bak"; printf 'x\n' > "$T5/$FX.orig"; printf 'x\n' > "$T5/$FX.rej"
"$SYNC" --prune "$T5" >/dev/null 2>&1; check "fixture config: --prune exits 0" "$?" "0"
check "fixture config: --prune keeps the root config.yaml" "$(cksum < "$T5/config.yaml")" "$ROOTCFG5"
check "fixture config: --prune keeps a project-only nested config.yaml outside fixtures" "$(cksum < "$T5/scripts/local/config.yaml")" "$NEST5"
check "fixture config: --prune still updates the fixture" "$(cmp -s "$SRC/$FX" "$T5/$FX" && echo same)" "same"
check "fixture config: .bak, .orig and .rej next to it stay excluded (kept)" "$(ls "$T5/$FX.bak" "$T5/$FX.orig" "$T5/$FX.rej" 2>/dev/null | wc -l | tr -d ' ')" "3"
mv "$T5/$FX" "$ROOT/fixture-moved"; BEFORE5="$(tree_hash "$T5")"
out="$("$SYNC" --dry-run "$T5" 2>&1)"
check "fixture config: --dry-run writes nothing" "$(tree_hash "$T5")" "$BEFORE5"
case "$out" in *"$FX"*) echo "ok   fixture config: --dry-run lists the fixture" ;; *) echo "FAIL dry-run does not list $FX: $out"; fail=1 ;; esac

# --- the ready-gate example lives in references/, never in preflight/ (#293): no step of the gate can read it there ---
check "ready-gate example: it is in the toolkit under references/" "$([ -f "$SRC/references/ready-gate-example.yaml" ] && echo yes)" "yes"
check "ready-gate example: a fresh sync brings references/ready-gate-example.yaml" "$([ -f "$T/references/ready-gate-example.yaml" ] && echo yes)" "yes"
check "ready-gate example: a fresh sync makes no preflight/ folder" "$([ -e "$T/preflight" ] && echo yes || echo no)" "no"
T6="$ROOT/project6/.agents/skills/concertmaster"; mkdir -p "$T6/preflight"
printf 'schema: concertmaster.config/v1\nproject:\n  name: Six\nworktrees:\n  plugly_repo: six-app\n' > "$T6/config.yaml"
printf 'checks:\n  - name: own\n    cmd: "false"\n    expect: "x"\n' > "$T6/preflight/example.yaml"; printf 'checks: []\n' > "$T6/preflight/cutover.yaml"
OWN6="$(tree_hash "$T6/preflight")"
out="$("$SYNC" --dry-run "$T6" 2>&1)"; rc=$?; check "ready-gate example: --dry-run exits 0" "$rc" "0"
check "ready-gate example: --dry-run does not name a file under preflight/" "$(grep -c 'preflight/' <<<"$out")" "0"
"$SYNC" "$T6" >/dev/null 2>&1; check "ready-gate example: the sync exits 0" "$?" "0"
check "ready-gate example: a sync leaves a project's own preflight/ byte for byte (a step named example included)" "$(tree_hash "$T6/preflight")" "$OWN6"
"$SYNC" --prune "$T6" >/dev/null 2>&1; check "ready-gate example: --prune exits 0" "$?" "0"
check "ready-gate example: --prune leaves a project's own preflight/ byte for byte" "$(tree_hash "$T6/preflight")" "$OWN6"
check "ready-gate example: the sync brought references/ready-gate-example.yaml here too" "$([ -f "$T6/references/ready-gate-example.yaml" ] && echo yes)" "yes"

"$SYNC" "$ROOT/nope" >/dev/null 2>&1; check "missing target refused (exit 2)" "$?" "2"
"$SYNC" "$SRC" >/dev/null 2>&1; check "source as target refused (exit 2)" "$?" "2"
"$SYNC" --source "$ROOT" "$T" >/dev/null 2>&1; check "non-template source refused (exit 2)" "$?" "2"
"$SYNC" >/dev/null 2>&1; check "no target prints usage (exit 2)" "$?" "2"
"$SYNC" --bogus "$T" >/dev/null 2>&1; check "unknown option refused (exit 2)" "$?" "2"

exit $fail
