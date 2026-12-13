# fence-lines.jq: the lines of a Markdown body that are OUTSIDE fenced code blocks (CommonMark rules). One scanner for
# scripts/review-verdict.sh (the compare-read lines) and scripts/review-plan.sh (the reviewer marker lines). Input: an array of
# lines (CR already stripped). A fence opens on a line of up to 3 spaces, then 3 or more backticks or tildes (a backtick fence has no
# backtick in its info string); it closes only on a line of the SAME character, at least as long as the opening run, with nothing
# after it but blanks. The fence lines and everything between them are dropped; a fence never closed runs to the end of the body.
def unfenced:
  reduce .[] as $l ({o: null, r: []};
    ([$l | capture("^ {0,3}(?<f>`{3,}|~{3,})(?<t>.*)$")] | .[0]) as $m
    | if .o == null then
        if $m != null and (($m.f[0:1] == "~") or ($m.t | contains("`") | not))
        then .o = {c: $m.f[0:1], n: ($m.f | length)} else .r += [$l] end
      else
        if $m != null and $m.f[0:1] == .o.c and ($m.f | length) >= .o.n and ($m.t | test("^[ \t]*$"))
        then .o = null else . end
      end)
  | .r;
