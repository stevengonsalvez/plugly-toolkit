# Review briefs: reviewer and author

Two short briefs, pasted into the reviewer's and the author's own briefs (`references/lanes.md`). They exist because one
reviewer who lists only the next finding turns one pull request into eight rounds. The cap and the one-comment rule
below stop that.

```text
┌────────────┐  round 1: threat model +    ┌──────────┐
│ author     │  full acceptance list ─────▶│ reviewer │
│            │◀── ONE comment per head ────│          │
└────────────┘                             └──────────┘
   round 1: Opus AND Codex, full diff. round 2: ONE review of the fix delta (Sonnet, /agy:reviewer or Codex),
   the last one. Only one Opus review per PR, ever. Then the concertmaster writes the residual risk on the PR
   and proceeds, or stops (a security Critical left: the owner). review.max_rounds is the counter's ceiling.
```

## The cap

The template runs TWO rounds (owner rule, 2026-12-13). Round 1 is one Opus review and one Codex review of the full diff. The author fixes
every Critical and Major finding (and the cheap Minors) in ONE push. Round 2 is ONE review of the fix delta by the concertmaster's pick of
a Sonnet `code-reviewer` (`model sonnet`), `/agy:reviewer` or `/codex:review`, and the last. **Only one Opus review per PR, ever** (the owner may
ask for another; `scripts/review-plan.sh plan <repo> <pr>` counts them and says who reviews next). A tests-only or docs-only delta after a review gets a compare read by the concertmaster and no review (its grammar: `references/lanes.md` § Review of record step 4).

`review.max_rounds` (default 3) in the config is the ceiling of the round counter, and the two-round rule never reaches it. Before a review starts, the merging lane (pr-sweeper) records it:

```bash
scripts/review-round.sh <repo> <pr> <head-sha> --round <N>   # records the round, or prints "cap reached: rule the residual risk or stop"
scripts/review-round.sh <repo> <pr>                          # how many rounds so far
```

The head is the full 40 character sha; a short one is refused. The state is keyed on the lower-cased `org/repo#number`, and `--round <N>` is mandatory (the round the PR's own record says this is) and makes a lost state file refuse instead of restarting the cap (`--reset` only when the loss is known and accepted). The cap is at most 3. A head already recorded is the same round, so a re-run is free. A refused round is not recorded. At the cap, the
concertmaster does one of two things and says which on the PR:

1. Writes the residual risk (what is still open, why it is acceptable now, who owns the follow-up) and proceeds, only when every open finding is Minor or reclassified out of scope (pre-existing on the default branch, or outside the PR's goal) and filed as an issue. Only that independent Opus verdict reclassifies a finding out of scope, and never a finding inside the diff. Neither the concertmaster nor an Opus verdict waives a pertinent Critical or Major.
2. Stops: the PR stays unmerged and an owner ask goes out (`scripts/owner-ask.sh`, with a default of "stay unmerged").

## Reviewer brief (paste into the reviewer's brief)

```text
## Review rules
- You are a FRESH reviewer for this round: never resumed from an earlier round. You get the previous verdict and the
  delta, not the history.
- ALL findings in ONE comment per head. Never post a finding at a time. A second comment on the same head is a
  defect in the review. The merging lane merges both model families' findings into that one comment; where the two
  disagree on a finding it adds one line `ruling: <finding>: stands|dropped, <the evidence read in the code>`. The merged comment carries the line `reviewer: opus`
  when an Opus review is in it, else `reviewer: sonnet`, `reviewer: agy` or `reviewer: codex` (the count `scripts/review-plan.sh` reads).
- Round 1: start from the threat model (who can do what to what, and what must never happen) and the full acceptance
  list (every item the ticket and the PR description promise). Check every item. Report each as pass, fail or not
  checked, with the evidence you read.
- Round 2 (the last): read the delta since the last reviewed head ONLY (`git diff <reviewed-head>..<head>`), plus
  whatever the delta touches. Do not re-open a finding the author fixed unless the delta broke it. Do not add a new
  finding about code the delta did not change; if you missed it in round 1 say so in one line and list it with the rest.
- Severity on every finding: blocker, major or minor. Only blockers and majors hold the merge.
- Two rounds only. After round 2 you write no further findings: the concertmaster rules the residual risk.
- Time box: finish the review in {{review_time_box_min}} minutes. Wait cap: never wait more than {{wait_cap_min}}
  minutes on CI or a tool; report what you could not check instead of waiting.
- Anything you need from CI (a failing test, a log line, a screenshot path) is read from the job LOG and quoted from
  there. Do not rely on the job summary alone.
```

## Author brief (paste into the author's brief)

```text
## Review bar
- Before you mark a PR ready, meet the review bar yourself: write the threat model in the PR description (who can do
  what to what, and what must never happen) and the acceptance list (every promised item with a pass line and its
  evidence). The reviewer starts from them in round 1.
- Fix EVERY finding of a round in ONE push. One push per round: the reviewer reads one head per round.
- Reply on the PR with one line per finding: fixed (with the commit), not a defect (with the evidence), or deferred
  (with the follow-up ticket and why it is safe to defer). Deferred is allowed only for code outside the diff: a
  finding inside the diff is fixed, never deferred to win an approval.
- Two review rounds only: fix EVERY Critical and Major finding (and the cheap Minors) after round 1, in one push. Round 2 is one review of
  that push. If round 2 ends with open findings, say so on the PR; the concertmaster rules the residual risk. Do not ask for a third round.
- Time box: {{author_time_box_min}} minutes per round. Wait cap: never wait more than {{wait_cap_min}} minutes on CI
  or a tool; report what you could not check instead of waiting.
- Anything you need from CI is printed to the job LOG (not only to the job summary) and read from there.
```

Fill `{{review_time_box_min}}`, `{{author_time_box_min}}` and `{{wait_cap_min}}` from the lane's brief; never leave one
unfilled in a sent brief.
