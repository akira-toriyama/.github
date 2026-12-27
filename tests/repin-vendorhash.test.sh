#!/usr/bin/env bash
# Table-test fleet/repin-vendorhash.sh — the canonical vendorHash re-pin ritual
# fleet-sync distributes to every repo with a root flake.nix and go.sum, and the
# step fleet-repin runs on each dependabot gomod branch. Runs the REAL canonical
# (copied to scripts/ in a throwaway repo, the path it is synced to) against a
# stubbed `nix` and a stubbed `go` on PATH. Needs bash only.
#
# What a live run cannot show and these cases pin: `--check` judges the stamps
# with no nix and never writes; matching stamps are a no-op with no nix call; a
# stale or absent stamp derives the hash and leaves stamps `--check` passes; a
# flake.nix stamped before the modules.txt line existed is judged by go.sum
# alone, without go; every failure (nix absent, no `got:`, the verifying build
# red, an ambiguous flake, a HUP, INT or TERM) leaves flake.nix BYTE-IDENTICAL —
# no fakeHash, no stamp — and a failed build ends the output with the line that
# decided it.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
canonical="$root/fleet/repin-vendorhash.sh"
fails=0

[ -f "$canonical" ] || { echo "FAIL - $canonical is missing"; exit 1; }

stub_dir="$(mktemp -d "${TMPDIR:-/tmp}/repin-vendorhash-test.XXXXXX")" || exit 1
trap 'rm -rf "$stub_dir"' EXIT

# A `nix` that reads flake.nix in the cwd and appends every call to
# $STUB_HOME/calls.log:
#   got             the hash the fakeHash probe "got" (the real-hash report)
#   probe-fail      the probe fails WITHOUT a got: line; the file holds the
#                   builder's last log lines
#   eval-error      present = the probe fails at evaluation, before any builder
#   final-fail      a build against a real hash fails; the file holds the
#                   builder's last log lines
#   final-mismatch  present = a build against a real hash fails on a hash
#                   mismatch, which prints no builder lines
#   hang-probe / hang-final  present = that build takes a second
#   vendored        the modules.txt that nix vendors; absent = it writes none
# The reports keep the layout Determinate Nix 3.21.7 printed for prq
# (2026-12-12), store paths shortened.
cat >"$stub_dir/nix" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
echo "nix $*" >> "$STUB_HOME/calls.log"
builder_failed() { # builder_failed <file of the builder's last log lines>
  {
    echo "these 2 derivations will be built:"
    echo "  /nix/store/aaaa-x-go-modules.drv"
    echo "  /nix/store/bbbb-x.drv"
    echo "building '/nix/store/aaaa-x-go-modules.drv'..."
    echo "error: Cannot build '/nix/store/aaaa-x-go-modules.drv'."
    echo "       Reason: builder failed with exit code 1."
    echo "       Output paths:"
    echo "         /nix/store/cccc-x-go-modules"
    echo "       Last 3 log lines:"
    echo "       > Running phase: buildPhase"
    while IFS= read -r l; do printf '       > %s\n' "$l"; done < "$1"
    echo "       For full logs, run:"
    echo "         nix log /nix/store/aaaa-x-go-modules.drv"
    echo "❌ git+file:///tmp/x?shallow=1#"
    echo "error: Cannot build '/nix/store/bbbb-x.drv'."
    echo "       Reason: 1 dependency failed."
    echo "       Output paths:"
    echo "         /nix/store/dddd-x"
  } >&2
  exit 1
}
mismatch() { # mismatch <specified> <got>
  {
    echo "these 2 derivations will be built:"
    echo "  /nix/store/aaaa-x-go-modules.drv"
    echo "  /nix/store/bbbb-x.drv"
    echo "building '/nix/store/aaaa-x-go-modules.drv'..."
    echo "error: hash mismatch in fixed-output derivation '/nix/store/aaaa-x-go-modules.drv':"
    echo "         specified: $1"
    echo "            got:    $2"
    echo "❌ git+file:///tmp/x?shallow=1#"
    echo "error: Cannot build '/nix/store/bbbb-x.drv'."
    echo "       Reason: 1 dependency failed."
    echo "       Output paths:"
    echo "         /nix/store/dddd-x"
  } >&2
  exit 1
}
if grep -q 'pkgs\.lib\.fakeHash' flake.nix; then
  [ -e "$STUB_HOME/hang-probe" ] && sleep 1
  [ -e "$STUB_HOME/probe-fail" ] && builder_failed "$STUB_HOME/probe-fail"
  if [ -e "$STUB_HOME/eval-error" ]; then
    {
      echo "error:"
      echo "       … while evaluating derivation 'x'"
      echo "         whose name attribute is located at /nix/store/eeee-source/pkgs/stdenv/generic/make-derivation.nix:651:11"
      echo
      echo "       (stack trace truncated; use '--show-trace' to show the full, detailed trace)"
      echo
      echo "       error: attribute 'fakeHashTypo' missing"
      echo "       at /tmp/x/flake.nix:36:24:"
      echo "           35|           src = ./.;"
      echo "           36|           vendorHash = pkgs.lib.fakeHashTypo;"
      echo "             |                        ^"
      echo "           37|           ldflags = ["
    } >&2
    exit 1
  fi
  mismatch 'sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' "$(cat "$STUB_HOME/got")"
fi
[ -e "$STUB_HOME/hang-final" ] && sleep 1
[ -e "$STUB_HOME/final-fail" ] && builder_failed "$STUB_HOME/final-fail"
[ -e "$STUB_HOME/final-mismatch" ] && mismatch "$(cat "$STUB_HOME/got")" 'sha256-ELSEELSEELSEELSEELSEELSEELSEELSEELSEELSEELSE='
case "$*" in
  *.goModules*--print-out-paths*)
    out="$STUB_HOME/store/dddd-x-go-modules"; mkdir -p "$out"
    [ ! -e "$STUB_HOME/vendored" ] || cp "$STUB_HOME/vendored" "$out/modules.txt"
    echo "warning: Git tree '/tmp/x' is dirty" >&2
    printf '%s\n' "$STUB_HOME/store/bbbb-x" "$out" ;;
esac
exit 0
STUB
chmod +x "$stub_dir/nix"

# A `go` that knows `go mod vendor -o <dir>` alone and writes $STUB_HOME/modules
# there as modules.txt, and none when that file is absent, as go does for a tree
# with nothing to vendor:
#   go-fail         go fails; the file holds what it prints
cat >"$stub_dir/go" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
echo "go $* GOWORK=${GOWORK:-}" >> "$STUB_HOME/go-calls.log"
[ "$#" -eq 4 ] && [ "$1 $2 $3" = "mod vendor -o" ] || { echo "go stub: unexpected: $*" >&2; exit 2; }
if [ -e "$STUB_HOME/go-fail" ]; then cat "$STUB_HOME/go-fail" >&2; exit 1; fi
[ -e "$STUB_HOME/modules" ] || { echo "go: no dependencies to vendor" >&2; exit 0; }
mkdir -p "$4"; cp "$STUB_HOME/modules" "$4/modules.txt"
STUB
chmod +x "$stub_dir/go"

# A PATH with neither go nor nix on it, wherever this machine has them.
mkdir -p "$stub_dir/bare"
for tool in bash cat cp cut dirname env grep head mkdir mktemp perl rm sed sh sha256sum shasum sleep tail; do
  at="$(command -v "$tool")" && ln -s "$at" "$stub_dir/bare/$tool"
done

# A shasum that fails, for the case that a hasher's failure must not become a stamp.
mkdir -p "$stub_dir/badhash"
printf '#!/bin/sh\necho "shasum: Digest::SHA not found" >&2\nexit 2\n' > "$stub_dir/badhash/shasum"
chmod +x "$stub_dir/badhash/shasum"

OLD='sha256-OLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDOLDO='
NEW='sha256-NEWNEWNEWNEWNEWNEWNEWNEWNEWNEWNEWNEWNEWNEWN='
FAKE='sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
STALE=0000000000000000000000000000000000000000000000000000000000000000
GO_FLOOR='go: go.mod requires go >= 1.27 (running go 1.26.10; GOTOOLCHAIN=local)'
COMPILE='cmd/x/main.go:108:37: cannot use "not an int" (untyped string constant) as int value in return statement'
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }
printf 'golang.org/x/term v0.46.0 h1:abc=\n' > "$stub_dir/go.sum"
GOSUM_SHA="$(sha "$stub_dir/go.sum")"   # of the go.sum every fresh() writes
printf '# golang.org/x/term v0.46.0\n## explicit; go 1.25.0\ngolang.org/x/term\n' > "$stub_dir/modules"
MODULES_SHA="$(sha "$stub_dir/modules")"   # of the modules.txt every fresh() vendors

fresh() { # fresh [stamp] [modules.txt-stamp] — a throwaway repo at $repo with the canonical under scripts/
  export STUB_HOME="$stub_dir/home"
  rm -rf "$STUB_HOME"; mkdir -p "$STUB_HOME"
  : > "$STUB_HOME/calls.log"; printf '%s' "$NEW" > "$STUB_HOME/got"
  : > "$STUB_HOME/go-calls.log"
  cp "$stub_dir/modules" "$STUB_HOME/modules"; cp "$stub_dir/modules" "$STUB_HOME/vendored"
  repo="$stub_dir/repo"; rm -rf "$repo"; mkdir -p "$repo/scripts"
  rm -rf "$stub_dir/tmp"; mkdir -p "$stub_dir/tmp"
  cp "$canonical" "$repo/scripts/repin-vendorhash.sh"
  printf 'golang.org/x/term v0.46.0 h1:abc=\n' > "$repo/go.sum"
  flake "${1:-}" "" "${2:-}"
}
flake() { # flake [stamp] [vendorHash-line] [modules.txt-stamp] — write flake.nix; an empty stamp means no stamp line
  local stamp="${1:-}" vh="${2:-  vendorHash = \"$OLD\";}" modstamp="${3:-}"
  {
    echo '{'
    echo '  # furrow — nix run'
    [ -z "$stamp" ] || echo "  # go.sum sha256: $stamp"
    [ -z "$modstamp" ] || echo "  # vendor/modules.txt sha256: $modstamp"
    echo '  outputs = { self, nixpkgs }: {'
    echo "$vh"
    echo '  };'
    echo '}'
  } > "$repo/flake.nix"
}
builder_says() { # builder_says <probe-fail|final-fail> <line>... — the builder's last log lines
  local f="$1"; shift
  printf '%s\n' "$@" > "$STUB_HOME/$f"
}
run_script() { (cd "$repo" && PATH="$stub_dir:$PATH" TMPDIR="$stub_dir/tmp" sh scripts/repin-vendorhash.sh "$@" >"$stub_dir/out" 2>"$stub_dir/err"); }
run_bare() { (cd "$repo" && PATH="$stub_dir/bare" TMPDIR="$stub_dir/tmp" sh scripts/repin-vendorhash.sh "$@" >"$stub_dir/out" 2>"$stub_dir/err"); }
run_bg() { # the script in the background, $pid = the sh itself (exec)
  (cd "$repo" && PATH="$stub_dir:$PATH" TMPDIR="$stub_dir/tmp" exec sh scripts/repin-vendorhash.sh >"$stub_dir/out" 2>"$stub_dir/err") &
  pid=$!
}
no_temp() { [ -z "$(ls -A "$stub_dir/tmp")" ]; }
calls_reach() { # calls_reach <n> — wait, five seconds at most, for the stub's n-th call
  for _ in $(seq 1 50); do [ "$(nix_calls)" -ge "$1" ] && return 0; sleep 0.1; done
  return 1
}
nix_calls() { grep -c '^nix' "$STUB_HOME/calls.log"; }
go_calls() { grep -c '^go' "$STUB_HOME/go-calls.log"; }
imports() { # imports <modules|vendored>... — a file imports golang.org/x/term/sub, as go or nix (or both) see it
  local f; for f in "$@"; do echo 'golang.org/x/term/sub' >> "$STUB_HOME/$f"; done
}
line() { grep -F -- "$1" "$stub_dir/out" >/dev/null; }
errline() { grep -F -- "$1" "$stub_dir/err" >/dev/null; }
last_errline() { [ "$(tail -n 1 "$stub_dir/err")" = "$1" ]; }
hash_is() { grep -q "^  vendorHash = \"$1\";\$" "$repo/flake.nix"; }
stamp_is() { grep -q "^  # go\.sum sha256: $1\$" "$repo/flake.nix"; }
stamps() { grep -c 'go\.sum sha256' "$repo/flake.nix"; }
modstamp_is() { grep -q "^  # vendor/modules\.txt sha256: $1\$" "$repo/flake.nix"; }
modstamps() { grep -c 'modules\.txt sha256' "$repo/flake.nix"; }
above_pin() { [ "$(grep -B 2 'vendorHash = ' "$repo/flake.nix" | head -n 2)" = "$1" ]; }
flake_is() { # flake_is <stamp> <vendorHash-line> <modules.txt-stamp> — flake.nix is what flake() writes from these
  mv "$repo/flake.nix" "$stub_dir/written"; flake "$@"
  cmp -s "$repo/flake.nix" "$stub_dir/written"; local rc=$?
  mv "$stub_dir/written" "$repo/flake.nix"; return "$rc"
}
checks_clean() { (cd "$repo" && PATH="$stub_dir:$PATH" sh scripts/repin-vendorhash.sh --check >/dev/null 2>&1); }
not() { ! "$@"; }
snapshot() { cp "$repo/flake.nix" "$stub_dir/before"; }
unchanged() { cmp -s "$stub_dir/before" "$repo/flake.nix"; }

check() { # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   - $name"; else
    echo "FAIL - $name"
    sed 's/^/         stdout: /' "$stub_dir/out"
    sed 's/^/         stderr: /' "$stub_dir/err"
    sed 's/^/         calls:  /' "$STUB_HOME/calls.log" "$STUB_HOME/go-calls.log" 2>/dev/null
    sed 's/^/         flake:  /' "$repo/flake.nix" 2>/dev/null
    fails=$((fails + 1))
  fi
}

# usage
fresh
run_script --bogus; rc=$?
check "an unknown flag is usage (exit 2)" [ "$rc" -eq 2 ]
fresh
run_script --force --check; rc=$?
check "two flags is usage (exit 2)" [ "$rc" -eq 2 ]
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]

# nothing to re-pin
fresh; rm "$repo/flake.nix"
run_script; rc=$?
check "no flake.nix is exit 1" [ "$rc" -eq 1 ]
check "…and says so" errline "no flake.nix at the repo root"
fresh; rm "$repo/go.sum"
run_script; rc=$?
check "no go.sum is exit 1" [ "$rc" -eq 1 ]

# a hasher that fails must not become a stamp
fresh "$STALE"
snapshot
(cd "$repo" && PATH="$stub_dir/badhash:$stub_dir:$PATH" sh scripts/repin-vendorhash.sh >"$stub_dir/out" 2>"$stub_dir/err"); rc=$?
check "a failing hasher is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "could not take go.sum's sha256"
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…flake.nix untouched" unchanged

# ── --check: the stamp judged with no nix, and nothing written ─────────────
fresh "$GOSUM_SHA"
snapshot
run_script --check; rc=$?
check "--check on a matching stamp exits 0" [ "$rc" -eq 0 ]
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…leaves flake.nix untouched" unchanged
check "…reporting the current pin" line "ok — flake.nix vendorHash stamp already matches go.sum ($OLD)"
check "…and the stamp it lacks" line "no '# vendor/modules.txt sha256:' stamp"
check "…without calling go" [ "$(go_calls)" -eq 0 ]
imports modules
run_script --check; rc=$?
check "--check on the go.sum stamp alone passes an import it cannot see" [ "$rc" -eq 0 ]

fresh "$GOSUM_SHA"
( cd "$repo/scripts" && PATH="$stub_dir:$PATH" sh ./repin-vendorhash.sh --check >"$stub_dir/out" 2>"$stub_dir/err" ); rc=$?
check "--check run from inside scripts/ judges the repo root" [ "$rc" -eq 0 ]

fresh "$GOSUM_SHA"
run_bare --check; rc=$?
check "--check on the go.sum stamp alone passes with neither nix nor go on PATH" [ "$rc" -eq 0 ]
fresh "$STALE"
run_bare --check; rc=$?
check "--check fails on a stale stamp with neither on PATH" [ "$rc" -eq 1 ]
check "…naming the stamp, not the missing nix" errline "stamped go.sum sha256: $STALE"

fresh "$STALE"
snapshot
run_script --check; rc=$?
check "--check on a stale stamp is exit 1" [ "$rc" -eq 1 ]
check "…naming the stamped sum" errline "stamped go.sum sha256: $STALE"
check "…and the real one" errline "actual  go.sum sha256: $GOSUM_SHA"
check "…with the way out last" last_errline "  re-pin, which also writes the stamps: sh scripts/repin-vendorhash.sh (needs nix)"
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…leaves flake.nix untouched" unchanged

fresh
snapshot
run_script --check; rc=$?
check "--check with no stamp is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "flake.nix carries no '# go.sum sha256:' stamp"
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…leaves flake.nix untouched" unchanged

fresh "$GOSUM_SHA"
flake "$GOSUM_SHA" '  vendorHash = pkgs.lib.fakeHash;'
snapshot
run_script --check; rc=$?
check "--check on a matching stamp over a fakeHash is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "flake.nix's vendorHash holds no pinned sha256"
check "…leaves flake.nix untouched" unchanged

fresh "$GOSUM_SHA"
flake "$GOSUM_SHA" "  vendorHash = \"$FAKE\";"
run_script --check; rc=$?
check "--check on a matching stamp over fakeHash's literal value is exit 1" [ "$rc" -eq 1 ]
run_script; rc=$?
check "…and the default re-pins it" [ "$rc" -eq 0 ]
check "…to the got: hash" hash_is "$NEW"

fresh "$GOSUM_SHA"
flake "$GOSUM_SHA" '  vendorHash = "sha256-";'
run_script --check; rc=$?
check "--check on a matching stamp over a bare 'sha256-' is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "flake.nix's vendorHash holds no pinned sha256"

# a second vendorHash line hides behind no pinned first one
fresh "$GOSUM_SHA"
flake "$GOSUM_SHA" "  vendorHash = \"$OLD\";
  vendorHash = pkgs.lib.fakeHash;"
snapshot
run_script --check; rc=$?
check "--check on a matching stamp over two vendorHash lines is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "exactly one 'vendorHash = ' line (found 2)"
check "…leaves flake.nix untouched" unchanged
run_script; rc=$?
check "…and the default refuses it too, instead of a no-op" [ "$rc" -eq 1 ]
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]

# ── --check with both stamps: `go mod vendor` judges the imports ───────────
fresh "$GOSUM_SHA" "$MODULES_SHA"
snapshot
run_script --check; rc=$?
check "--check on two matching stamps exits 0" [ "$rc" -eq 0 ]
check "…reporting the current pin" line "ok — flake.nix vendorHash stamps already match go.sum and vendor/modules.txt ($OLD)"
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…asking go with no workspace" grep -q ' GOWORK=off$' "$STUB_HOME/go-calls.log"
check "…leaves flake.nix untouched" unchanged
check "…and no temp file behind" no_temp

# furrow's b63debd: the first import of golang.org/x/text/unicode/norm, whose
# module go.sum already had
fresh "$GOSUM_SHA" "$MODULES_SHA"
imports modules
snapshot
run_script --check; rc=$?
check "--check on a new package of a module in go.sum is exit 1" [ "$rc" -eq 1 ]
check "…naming the stamped sum" errline "stamped vendor/modules.txt sha256: $MODULES_SHA"
check "…and the real one" errline "actual  vendor/modules.txt sha256: $(sha "$STUB_HOME/modules")"
check "…with the way out last" last_errline "  re-pin, which also writes the stamps: sh scripts/repin-vendorhash.sh (needs nix)"
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…leaves flake.nix untouched" unchanged
check "…and no temp file behind" no_temp

fresh "$GOSUM_SHA" "$MODULES_SHA"
rm "$STUB_HOME/modules"
run_script --check; rc=$?
check "--check on a tree with nothing left to vendor is exit 1" [ "$rc" -eq 1 ]
check "…named as a change" errline "stamped vendor/modules.txt sha256: $MODULES_SHA"

fresh "$STALE" "$MODULES_SHA"
run_script --check; rc=$?
check "--check on a stale go.sum stamp beside a modules.txt stamp is exit 1" [ "$rc" -eq 1 ]
check "…naming go.sum" errline "stamped go.sum sha256: $STALE"
check "…without asking go" [ "$(go_calls)" -eq 0 ]

fresh "$GOSUM_SHA"
flake "$GOSUM_SHA" '  vendorHash = pkgs.lib.fakeHash;' "$MODULES_SHA"
run_script --check; rc=$?
check "--check on two matching stamps over a fakeHash is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "flake.nix's vendorHash holds no pinned sha256"

# the modules.txt stamp is never passed unjudged
fresh "$GOSUM_SHA" "$MODULES_SHA"
snapshot
run_bare --check; rc=$?
check "--check on a modules.txt stamp with no go on PATH is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "go is not on PATH"
check "…with the way out last" last_errline "  put the go that go.mod names on PATH, then: sh scripts/repin-vendorhash.sh --check"
check "…leaves flake.nix untouched" unchanged

fresh "$GOSUM_SHA" "$MODULES_SHA"
echo 'go: golang.org/x/term@v0.46.0: missing go.sum entry' > "$STUB_HOME/go-fail"
run_script --check; rc=$?
check "--check with a failing go mod vendor is exit 1" [ "$rc" -eq 1 ]
check "…with go's own words relayed" errline "go: golang.org/x/term@v0.46.0: missing go.sum entry"
check "…named as unjudged, not as stale" errline "'go mod vendor' failed, so the '# vendor/modules.txt sha256:' stamp in flake.nix went unjudged"
check "…and no temp file behind" no_temp

# ── matching stamps are a no-op ─────────────────────────────────────────────
fresh "$GOSUM_SHA" "$MODULES_SHA"
snapshot
run_script; rc=$?
check "matching stamps exit 0" [ "$rc" -eq 0 ]
check "…without calling nix" [ "$(nix_calls)" -eq 0 ]
check "…and leave flake.nix untouched" unchanged
check "…reporting the current pin" line "ok — flake.nix vendorHash stamps already match go.sum and vendor/modules.txt ($OLD)"

# ── the modules.txt stamp, written by the re-pin ────────────────────────────
fresh "$GOSUM_SHA" "$MODULES_SHA"
imports modules vendored
run_script; rc=$?
check "a stale modules.txt stamp exits 0" [ "$rc" -eq 0 ]
check "…with the hash, the refreshed stamp and nothing else changed" \
  flake_is "$GOSUM_SHA" "  vendorHash = \"$NEW\";" "$(sha "$STUB_HOME/vendored")"
check "…and reports the move" line "re-pinned — vendorHash $OLD -> $NEW; stamps written"
check "…and --check passes afterwards" checks_clean
check "…and leaves no temp file behind" no_temp

fresh "$GOSUM_SHA"
run_script; rc=$?
check "a flake with the go.sum stamp alone is re-pinned, though go.sum matches" [ "$rc" -eq 0 ]
check "…which adds the modules.txt stamp directly below the go.sum stamp" \
  flake_is "$GOSUM_SHA" "  vendorHash = \"$NEW\";" "$MODULES_SHA"
check "…and --check passes afterwards" checks_clean

# the stamp is nix's modules.txt, so a machine without go writes it too
fresh "$GOSUM_SHA"
ln -s "$stub_dir/nix" "$stub_dir/bare/nix"
run_bare; rc=$?
rm "$stub_dir/bare/nix"
check "a re-pin with no go on PATH exits 0" [ "$rc" -eq 0 ]
check "…with both stamps" flake_is "$GOSUM_SHA" "  vendorHash = \"$NEW\";" "$MODULES_SHA"

# a new file that git does not track yet: go reads it, nix does not
fresh "$GOSUM_SHA" "$MODULES_SHA"
imports modules
snapshot
run_script; rc=$?
check "nix vendoring other packages than go does is exit 1" [ "$rc" -eq 1 ]
check "…with the way out last" last_errline "  nix sees only the files git tracks: git add the new Go files, then run this again"
check "…flake.nix byte-identical" unchanged
check "…and no temp file behind" no_temp

fresh
rm "$STUB_HOME/vendored"
snapshot
run_script; rc=$?
check "a nix that vendors no modules.txt is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "nix vendored no modules.txt"
check "…flake.nix byte-identical" unchanged

# a stale stamp derives the hash and refreshes the stamp
fresh "$STALE"
run_script; rc=$?
check "a stale stamp exits 0" [ "$rc" -eq 0 ]
check "…probes with fakeHash and verifies with the derived hash (two builds)" [ "$(nix_calls)" -eq 2 ]
check "…pins the got: hash" hash_is "$NEW"
check "…refreshes the stamp to go.sum's sha256" stamp_is "$GOSUM_SHA"
check "…in place, adding none" [ "$(stamps)" -eq 1 ]
check "…and reports the move" line "re-pinned — vendorHash $OLD -> $NEW; stamps written"
check "…with no fakeHash left behind" [ "$(grep -c fakeHash "$repo/flake.nix")" -eq 0 ]
check "…and --check passes afterwards" checks_clean
check "…and leaves no temp file behind" no_temp

# --force re-derives even when the stamps match
fresh "$GOSUM_SHA" "$MODULES_SHA"
printf '%s' "$OLD" > "$STUB_HOME/got"
run_script --force; rc=$?
check "--force on matching stamps exits 0" [ "$rc" -eq 0 ]
check "…and probes" [ "$(nix_calls)" -eq 2 ]
check "…reporting an unchanged hash" line "re-pinned — vendorHash unchanged ($OLD); stamps written"

# a fakeHash left behind by an interrupted hand ritual is recovered
fresh "$STALE"
flake "$STALE" '  vendorHash = pkgs.lib.fakeHash;'
run_script; rc=$?
check "a leftover fakeHash is re-pinned" [ "$rc" -eq 0 ]
check "…to the got: hash" hash_is "$NEW"
check "…reported from <none>" line "re-pinned — vendorHash <none> -> $NEW"

# ── a flake without a stamp (glyph, cifail, pare): the re-pin adds one ──────
fresh
run_script; rc=$?
check "no stamp exits 0" [ "$rc" -eq 0 ]
check "…always probes" [ "$(nix_calls)" -eq 2 ]
check "…pins the got: hash" hash_is "$NEW"
check "…adds one go.sum stamp" [ "$(stamps)" -eq 1 ]
check "…and one modules.txt stamp" [ "$(modstamps)" -eq 1 ]
check "…directly above the vendorHash line" above_pin "  # go.sum sha256: $GOSUM_SHA
  # vendor/modules.txt sha256: $MODULES_SHA"
check "…and --check passes afterwards" checks_clean

fresh
flake "" "          vendorHash = \"$OLD\";"
run_script; rc=$?
check "the added stamps take the vendorHash line's indent" above_pin "          # go.sum sha256: $GOSUM_SHA
          # vendor/modules.txt sha256: $MODULES_SHA"

fresh
flake "" "  vendorHash = \"$OLD\"; # pinned; see scripts/repin-vendorhash.sh"
run_script; rc=$?
check "a ';' in a comment after the pin is no part of it" grep -qxF "  vendorHash = \"$NEW\"; # pinned; see scripts/repin-vendorhash.sh" "$repo/flake.nix"

# ── every failure leaves flake.nix byte-identical ───────────────────────────
fresh
snapshot
run_bare; rc=$?
check "nix absent is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "nix is not on PATH"
check "…flake.nix untouched" unchanged

# prq#68's shape: the builder's last line sits above derivation paths
fresh
builder_says probe-fail "$GO_FLOOR"
snapshot
run_script; rc=$?
check "a probe that fails without a got: line is exit 1" [ "$rc" -eq 1 ]
check "…with nix's own words relayed" errline "Reason: builder failed with exit code 1."
check "…named as untouched" errline "printed no 'got: sha256-…' — flake.nix left untouched"
check "…ending on the builder's last line" last_errline "  builder: $GO_FLOOR"
check "…with a blank line between nix's output and the verdict" [ -z "$(tail -n 3 "$stub_dir/err" | head -n 1)" ]
check "…flake.nix byte-identical (no fakeHash, no stamp)" unchanged
check "…and no temp file behind" no_temp

# under dash a write to a closed pipe kills the script with no EXIT trap, so a
# failure puts flake.nix back before its first write
fresh
builder_says probe-fail "$GO_FLOOR"
snapshot
(cd "$repo" && PATH="$stub_dir:$PATH" TMPDIR="$stub_dir/tmp" sh scripts/repin-vendorhash.sh 2>&1 | true)
check "a failure whose reader went away (SIGPIPE) leaves flake.nix byte-identical" unchanged

# fleet-repin logs a failure as `tail -n 3 | tr '\n' ' ' | head -c 300`
# (scripts/fleet-repin.sh); a 200-byte deciding line must fit in it whole
LONG='go: golang.org/x/term@v0.49.0: Get "https://proxy.golang.org/golang.org/x/term/@v/v0.49.0.zip": dial tcp: lookup proxy.golang.org on 127.0.0.53:53: no such host (retry)'
fresh
builder_says probe-fail "$LONG"
run_script; rc=$?
check "a ${#LONG}-byte deciding line survives fleet-repin's 300-byte cut" grep -qF -- "$LONG" <(tail -n 3 "$stub_dir/err" | tr '\n' ' ' | head -c 300)

fresh
: > "$STUB_HOME/eval-error"
snapshot
run_script; rc=$?
check "an evaluation error is exit 1" [ "$rc" -eq 1 ]
check "…ending on nix's error, not the bare 'error:' above it" last_errline "  nix error: attribute 'fakeHashTypo' missing"
check "…flake.nix byte-identical" unchanged

fresh
builder_says final-fail "$COMPILE"
snapshot
run_script; rc=$?
check "a red verifying build is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "the verifying nix build failed — flake.nix left untouched"
check "…with nix's own words relayed" errline "Reason: builder failed with exit code 1."
check "…ending on the builder's last line" last_errline "  builder: $COMPILE"
check "…flake.nix byte-identical (the old pin stays, no stamp added)" unchanged

fresh
builder_says final-fail "$COMPILE" ""
run_script; rc=$?
check "a builder log ending on an empty line ends on its last words" last_errline "  builder: $COMPILE"

fresh
builder_says final-fail '--- FAIL: TestParse (0.00s)' '    parse_test.go:7: got 1, want 2' 'FAIL' $'FAIL\texample.com/x/parse\t0.362s' 'FAIL'
run_script; rc=$?
check "a failing go test ends on its message, not on go test's FAIL summary" last_errline "  builder: parse_test.go:7: got 1, want 2"

fresh
builder_says final-fail 'x_test.go:5: boom' 'exit status 1' $'FAIL\texample.com/x\t0.1s' $'ok  \texample.com/y\t0.2s' $'?   \texample.com/z\t[no test files]' 'FAIL'
run_script; rc=$?
check "go test's exit status / FAIL / ok / ? summaries are passed over" last_errline "  builder: x_test.go:5: boom"

fresh
builder_says final-fail '--- FAIL: TestIndex (0.00s)' 'panic: runtime error: index out of range [3] with length 3 [recovered]' $'\tpanic: runtime error: index out of range [3] with length 3' '' 'goroutine 18 [running]:' 'testing.tRunner.func1.2({0x100f2c0, 0x14000124018})' $'\t/nix/store/eeee-go/share/go/src/testing/testing.go:1734 +0x21c' $'FAIL\texample.com/x\t0.012s' 'FAIL'
run_script; rc=$?
check "a panicking go test ends on the panic, not on its stack" last_errline "  builder: panic: runtime error: index out of range [3] with length 3 [recovered]"

fresh
: > "$STUB_HOME/final-mismatch"
snapshot
run_script; rc=$?
check "a verifying build that fails on a hash mismatch is exit 1" [ "$rc" -eq 1 ]
check "…ending on the mismatch, not on the dependent 'Cannot build'" last_errline "  nix error: hash mismatch in fixed-output derivation '/nix/store/aaaa-x-go-modules.drv':"
check "…flake.nix byte-identical" unchanged

# builder text reaches the log as it was printed: dash's echo would expand
# these escapes (the backticks are literal too)
fresh
# shellcheck disable=SC2016
builder_says final-fail 'x.go:9:9: cannot use "a\nb" as int, nor regexp `\cA\d+`'
run_script; rc=$?
# shellcheck disable=SC2016
check "a backslash in the builder's line comes through literally" last_errline '  builder: x.go:9:9: cannot use "a\nb" as int, nor regexp `\cA\d+`'

utf8="$(locale -a 2>/dev/null | grep -i -m1 -E '^(c|en_us)\.utf-?8$' || true)"
if [ -n "$utf8" ]; then
  fresh
  builder_says final-fail 'go: downloading example.com/m v1.0.0' $'go: example.com/m: bad file name caf\351.go'
  (cd "$repo" && LC_ALL="$utf8" PATH="$stub_dir:$PATH" sh scripts/repin-vendorhash.sh >"$stub_dir/out" 2>"$stub_dir/err"); rc=$?
  check "under $utf8, a byte that is not UTF-8 hides no line" last_errline $'  builder: go: example.com/m: bad file name caf\351.go'
else
  echo "skip - the non-UTF-8 byte case: no UTF-8 locale in 'locale -a'"
fi

# interrupts: the trap puts flake.nix back. A kill it cannot catch leaves the
# fakeHash (probe), which --check rejects, or the new pin under the old stamp
# (verify), which it rejects when that stamp is stale or absent
fresh "$STALE"
: > "$STUB_HOME/hang-probe"
snapshot
run_bg; calls_reach 1; kill -TERM "$pid"; wait "$pid"; rc=$?
check "a TERM during the probe exits 143" [ "$rc" -eq 143 ]
check "…with flake.nix byte-identical (no fakeHash)" unchanged

fresh "$STALE"
: > "$STUB_HOME/hang-final"
snapshot
run_bg; calls_reach 2; kill -TERM "$pid"; wait "$pid"; rc=$?
check "a TERM during the verifying build exits 143" [ "$rc" -eq 143 ]
check "…with flake.nix byte-identical (no new pin)" unchanged
check "…and no temp file behind" no_temp

fresh "$STALE"
: > "$STUB_HOME/hang-final"
snapshot
run_bg; calls_reach 2; kill -HUP "$pid"; wait "$pid"; rc=$?
check "a HUP during the verifying build exits 129" [ "$rc" -eq 129 ]
check "…with flake.nix byte-identical" unchanged

# Ctrl-C reaches a whole process group. A script that turned it into an exit
# status would let a caller's loop run on; one that dies of SIGINT stops it.
fresh "$STALE"
: > "$STUB_HOME/hang-probe"
snapshot
set -m
( cd "$repo" && for _ in 1 2; do PATH="$stub_dir:$PATH" TMPDIR="$stub_dir/tmp" sh scripts/repin-vendorhash.sh >/dev/null 2>&1; done ) &
loop=$!
set +m
calls_reach 1; kill -INT -- "-$loop"; wait "$loop"
check "Ctrl-C during the probe stops a caller's loop (one nix call, not three)" [ "$(nix_calls)" -eq 1 ]
check "…with flake.nix byte-identical" unchanged

fresh "$GOSUM_SHA" "$STALE"
: > "$STUB_HOME/hang-final"
run_bg; calls_reach 2; kill -KILL "$pid"; wait "$pid"; rc=$?
check "a KILL during the verifying build after a new import leaves the new pin" hash_is "$NEW"
check "…under the old modules.txt stamp" modstamp_is "$STALE"
check "…which --check rejects" not checks_clean

fresh "$STALE"
: > "$STUB_HOME/hang-final"
run_bg; calls_reach 2; kill -KILL "$pid"; wait "$pid"; rc=$?
check "a KILL during the verifying build leaves the new pin" hash_is "$NEW"
check "…under the old stamp" stamp_is "$STALE"
check "…which --check rejects" not checks_clean

fresh
: > "$STUB_HOME/hang-final"
run_bg; calls_reach 2; kill -KILL "$pid"; wait "$pid"
check "a KILL during the verifying build of a stamp-less flake leaves no stamp" [ "$(stamps)" -eq 0 ]
check "…which --check rejects" not checks_clean

# --force on a flake whose stamps already match: only the fakeHash is left to
# reject
fresh "$GOSUM_SHA" "$MODULES_SHA"
: > "$STUB_HOME/hang-probe"
(cd "$repo" && PATH="$stub_dir:$PATH" TMPDIR="$stub_dir/tmp" exec sh scripts/repin-vendorhash.sh --force >"$stub_dir/out" 2>"$stub_dir/err") &
pid=$!
calls_reach 1; kill -KILL "$pid"; wait "$pid"
check "a KILL during the probe leaves the fakeHash" grep -q '^  vendorHash = pkgs\.lib\.fakeHash;$' "$repo/flake.nix"
check "…under the stamp that matches go.sum" stamp_is "$GOSUM_SHA"
check "…which --check rejects all the same" not checks_clean

fresh
flake "" '  # nothing pinned here'
snapshot
run_script; rc=$?
check "no vendorHash line is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "exactly one 'vendorHash = ' line (found 0)"
check "…without a nix call" [ "$(nix_calls)" -eq 0 ]

fresh
printf '  vendorHash = "%s";\n' "$OLD" >> "$repo/flake.nix"
snapshot
run_script; rc=$?
check "two vendorHash lines is exit 1" [ "$rc" -eq 1 ]
check "…named" errline "exactly one 'vendorHash = ' line (found 2)"
check "…without a nix call" [ "$(nix_calls)" -eq 0 ]
check "…flake.nix untouched" unchanged

[ "$fails" -eq 0 ] || { echo "$fails repin-vendorhash case(s) failed"; exit 1; }
echo "all repin-vendorhash cases passed"
