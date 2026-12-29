#!/usr/bin/env bash
# Table-test actions/swift-build/drop-remote-refs.sh against the state that
# breaks a build: a checkout that borrows its objects from a repository, with a
# remote ref to a commit that the repository no longer holds.
#
# The first case shows that git dies in that state without the script. If it
# starts to pass, git changed, and the script may have nothing left to do.
# Runs the REAL script; self-test.yml invokes this. Needs git only.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
script="$root/actions/swift-build/drop-remote-refs.sh"
fails=0

[ -f "$script" ] || { echo "FAIL - $script is missing"; exit 1; }

ok() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; fails=$((fails + 1)); }

# The composite runs the script directly, so a missing exec bit is a
# "Permission denied" that the cases below, run through `bash`, cannot see.
if [ -x "$script" ]; then ok "the script is executable"; else fail "the script is not executable, and the composite runs it directly"; fi

work="$(mktemp -d "${TMPDIR:-/tmp}/drop-remote-refs-test.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# Lay out <scratch> as SwiftPM does, with the checkout `dep` on its first
# version, a second version to move to, and origin/bot on a commit that is gone.
make_scratch() { # make_scratch <scratch>
  local up="$1/upstream" repo="$1/repositories/dep-0" co="$1/checkouts/dep"
  mkdir -p "$1/repositories" "$1/checkouts"
  git init -q -b main "$up"
  git -C "$up" config user.name test
  git -C "$up" config user.email test@example.invalid
  echo 1 > "$up/file"
  git -C "$up" add file && git -C "$up" commit -q -m one
  git -C "$up" switch -q -c bot && git -C "$up" commit -q --allow-empty -m bot
  git -C "$up" switch -q main
  git clone -q --mirror "$up" "$repo"
  git clone -q --shared --no-checkout "$repo" "$co"
  git -C "$co" checkout -q -f "$(git -C "$up" rev-parse main)"
  # The branch goes away upstream, and maintenance deletes its commit.
  git -C "$up" branch -q -D bot
  echo 2 > "$up/file" && git -C "$up" commit -q -a -m two
  git -C "$repo" fetch -q --prune
  git -C "$repo" reflog expire --expire=now --all
  git -C "$repo" gc -q --prune=now
}

next_version() { git -C "$1/repositories/dep-0" rev-parse main; }

# move <scratch>: what SwiftPM 6.3 runs when the version of `dep` changes.
move() { git -C "$1/checkouts/dep" checkout -f "$(next_version "$1")" 2>&1; }

make_scratch "$work/broken"
out="$(move "$work/broken")"
case "$out" in
  *"fatal: bad object refs/remotes/origin/bot"*) ok "without the script, the checkout dies on the ref" ;;
  *) fail "without the script, the checkout was expected to die on the ref: $out" ;;
esac

make_scratch "$work/a"
make_scratch "$work/b c"
source_file="$work/a/checkouts/dep/file"
touch -t 202001010000 "$source_file" "$work/stamp"
if out="$(bash "$script" "$work/a" "$work/missing" "$work/b c" 2>&1)"; then
  ok "two scratch directories and a missing one"
else
  fail "the script failed: $out"
fi

# A new time on a source makes SwiftPM compile the dependency again.
if [ -f "$source_file" ] && ! [ "$source_file" -nt "$work/stamp" ] && ! [ "$source_file" -ot "$work/stamp" ]; then
  ok "the sources keep their modification time"
else
  fail "a source file is gone or has a new modification time"
fi

for s in "$work/a" "$work/b c"; do
  name="$(basename "$s")"
  left="$(git -C "$s/checkouts/dep" for-each-ref --format='%(refname)' refs/remotes)"
  if [ -z "$left" ]; then ok "$name: no remote ref is left"; else fail "$name: still there: $left"; fi
  if out="$(move "$s")" && [ "$(cat "$s/checkouts/dep/file")" = 2 ]; then
    ok "$name: the checkout moves to the next version"
  else
    fail "$name: the checkout did not move: $out"
  fi
done

# A second run finds nothing to delete, and a package without dependencies has
# no checkouts/ at all.
mkdir "$work/empty"
if out="$(bash "$script" "$work/a" "$work/empty" 2>&1)" && [ -z "$out" ]; then
  ok "nothing to delete is no error"
else
  fail "nothing to delete: $out"
fi

echo
if [ "$fails" -eq 0 ]; then echo "all drop-remote-refs cases passed"; else echo "$fails case(s) failed"; exit 1; fi
