#!/usr/bin/env bash
# Table-test scripts/contents-has.sh — the answer fleet-sync's prune, its tap
# secret gate and fleet-repin act on. On 2026-11-24 the inline form of this
# question deleted glyph's pr-verdict.yml reusable from main (the script's
# header has the mechanism). Runs the REAL script; self-test.yml invokes this.
# Needs bash + base64 + grep only.
#
# The last two sections are the point of the file:
#   - a CONTROL that runs the old inline shape on an input built so the writer
#     cannot finish before grep exits, and requires it to misread — if the
#     control ever passes, the input stopped exercising the hazard and every
#     "ok" above it proves nothing;
#   - a scan that no hub workflow, action, script or test pipes anything into
#     `grep -q` again, with its own canary lines.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/scripts/contents-has.sh"
fails=0

ok() { echo "ok   - $1"; }
bad() {
  echo "FAIL - $1"
  shift
  for line in "$@"; do echo "       $line"; done
  fails=$((fails + 1))
}

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:-/tmp}/contents-has-test.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

# expect <name> <want-rc> <stdin-file> <args...>
expect() {
  local name="$1" want="$2" in="$3" rc=0
  shift 3
  bash "$script" "$@" < "$in" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq "$want" ]; then ok "$name"; else bad "$name" "exit $rc, want $want"; fi
}

printf 'name: verdict\non:\n  workflow_call:\n    inputs: {}\njobs: {}\n' | base64 > "$tmp/reusable.b64"
printf 'name: caller\non:\n  pull_request:\njobs:\n  v:\n    uses: o/r/.github/workflows/x.yml@v1\n' | base64 > "$tmp/caller.b64"
printf '  vendorHash = "sha256-AAAA";\n' | base64 > "$tmp/flake.b64"
: > "$tmp/empty"
printf '%s' '*** not base64 ***' > "$tmp/garbage"

# 1. The three answers, both match modes.
expect "a reusable holds workflow_call (0)" 0 "$tmp/reusable.b64" workflow_call
expect "a caller does not (1)" 1 "$tmp/caller.b64" workflow_call
expect "nothing on stdin is unknown (2)" 2 "$tmp/empty" workflow_call
expect "undecodable input is unknown (2)" 2 "$tmp/garbage" workflow_call
expect "-E matches a line by regex (0)" 0 "$tmp/flake.b64" -E '^[[:space:]]*vendorHash = '
expect "-E does not match elsewhere (1)" 1 "$tmp/caller.b64" -E '^[[:space:]]*vendorHash = '
expect "without -E the pattern is a fixed string (1)" 1 "$tmp/reusable.b64" 'workflow_c.ll'

# 2. The Contents API wraps base64 at 60 columns with newlines; a wrapped
#    reusable still decodes.
printf 'on:\n  workflow_call:\n%s\n' "$(printf '# %.0s' $(seq 400))" | base64 | fold -w 60 > "$tmp/wrapped.b64"
expect "newline-wrapped base64 decodes (0)" 0 "$tmp/wrapped.b64" workflow_call

# 3. The hazard input: the match in the first line, then 2 MB the writer still
#    has to push through a pipe (64 KiB on Linux, 16 KiB on macOS) when grep -q
#    has already left.
{
  printf 'on:\n  workflow_call:\n'
  head -c 2000000 /dev/zero | tr '\0' '#'
  printf '\n'
} > "$tmp/big.yml"
base64 < "$tmp/big.yml" > "$tmp/big.b64"

big_rc=0
(
  set -o pipefail
  for _ in 1 2 3 4 5; do
    base64 < "$tmp/big.yml" | bash "$script" workflow_call || exit 1
  done
) || big_rc=$?
if [ "$big_rc" -eq 0 ]; then
  ok "a 2 MB reusable read through a pipeline under pipefail is a reusable, 5 of 5"
else
  bad "a 2 MB reusable read through a pipeline under pipefail is a reusable, 5 of 5" \
    "the script answered non-zero at least once — the prune would delete a reusable"
fi

# 4. CONTROL: the shape the script replaced misreads that same input.
old_rc=0
(
  set -o pipefail
  base64 -d < "$tmp/big.b64" 2>/dev/null | grep -q "workflow_call"
) || old_rc=$?
if [ "$old_rc" -ne 0 ]; then
  ok "control: the old inline shape misreads the same input (pipeline exit $old_rc)"
else
  bad "control: the old inline shape misreads the same input" \
    "\`base64 -d | grep -q\` under pipefail exited 0 on the 2 MB reusable" \
    "the input no longer exercises the SIGPIPE hazard, so section 3 proves nothing — make it larger"
fi

# 5. No hub workflow, action, script or test pipes anything into `grep -q` again.
#    The writer need not be a decoder, nor the text larger than a pipe holds: bash's
#    printf makes one write per line, so any line after the match can be the write
#    that finds grep gone. Measured on a busy Mac (bash 3.2, 100 loops at once) with
#    two 1 KB texts of bump-formula.test.sh, 23 and 24 lines with the match on the
#    first: 1,174 misses in 400,000 searches, each with PIPESTATUS "141 0", and none
#    in 400,000 with a here-string (t-mdk6). Search a here-string or a file instead.
#    Not seen here: a pipe that ends its line with the grep on the next one, and a
#    grep -q inside a function, a group or another command (`env grep -q`).
#    A logical line may be continued with a backslash; join those first.
piped_into_grep_q() { # prints file:line for each offending logical line
  awk '
    FNR == 1 { buf = ""; start = 0 }
    {
      line = $0
      if (buf == "") start = FNR
      if (line ~ /\\$/) { sub(/\\$/, "", line); buf = buf line; next }
      buf = buf line
      if (buf !~ /^[[:space:]]*#/ && buf ~ /[^|]\|&?[[:space:]]*([A-Za-z_]+=[^[:space:]]*[[:space:]]+)*grep([[:space:]]+-[^[:space:]]+)*[[:space:]]+(-[A-Za-z]*q|--quiet)/) print FILENAME ":" start
      buf = ""
    }' "$@"
}

# shellcheck disable=SC2016,SC1003  # literal shell text: the scan's input, not code
{
  printf '%s\n' '  if printf "%s" "$c" | base64 -d 2>/dev/null | grep -q "workflow_call"; then' > "$tmp/canary.sh"
  printf '%s\n' '  if printf "%s" "$c" | base64 -d 2>/dev/null \' '      | grep -qE "x"; then' > "$tmp/canary-continued.sh"
  printf '%s\n' '  printf "%s\n" "$f" | LC_ALL=C grep -F -qx "$x" || no' > "$tmp/canary-printf.sh"
  printf '%s\n' '  [ -e "$f" ] || grep -q x "$g"' '  grep -q x <<<"$v" | cat' > "$tmp/clean.sh"
}
seen=0
for c in canary canary-continued canary-printf; do
  [ -z "$(piped_into_grep_q "$tmp/$c.sh")" ] || seen=$((seen + 1))
done
if [ "$seen" -eq 3 ] && [ -z "$(piped_into_grep_q "$tmp/clean.sh")" ]; then
  ok "canary: the scan sees the shape in its 3 forms, and not a grep -q after ||"
else
  bad "canary: the scan sees the shape in its 3 forms, and not a grep -q after ||" \
    "$seen of 3 seen; in the clean file: $(piped_into_grep_q "$tmp/clean.sh")" \
    "the pattern no longer tells a real instance — a clean scan would mean nothing"
fi

# A script that never sets pipefail is left out: its pipelines end with grep's own
# exit code. This file is too: it runs the shape on purpose.
targets=()
while IFS= read -r f; do
  case "$f" in
    "$root/tests/contents-has.test.sh") continue ;;
    *.sh) grep -qE '^[[:space:]]*set .*pipefail' "$f" || continue ;;
  esac
  targets+=("$f")
done < <(
  find "$root/.github/workflows" "$root/fleet" "$root/scripts" "$root/actions" "$root/tests" \
    -type f \( -name '*.yml' -o -name '*.yaml' -o -name '*.sh' \) | sort
)
if [ "${#targets[@]}" -lt 10 ]; then
  bad "the scan found the hub's workflows, scripts and tests" "only ${#targets[@]} file(s) under .github/workflows, fleet, scripts, actions, tests"
else
  hits="$(piped_into_grep_q "${targets[@]}")"
  if [ -z "$hits" ]; then
    ok "no workflow, action, script or test pipes into grep -q (${#targets[@]} files)"
  else
    # shellcheck disable=SC2086  # one finding per argument
    bad "no workflow, action, script or test pipes into grep -q" $hits \
      "under pipefail a match there can read as a miss — write grep -q … <<<\"\$text\", or ask scripts/contents-has.sh about a file from the Contents API"
  fi
fi

echo
if [ "$fails" -eq 0 ]; then
  echo "contents-has: all checks passed"
else
  echo "contents-has: $fails check(s) failed"
  exit 1
fi
