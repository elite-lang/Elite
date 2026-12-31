#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
cp ./*.lean "$tmp"
expect_error() {
  pattern=$1
  shift
  if "$@" > "$tmp/err" 2>&1; then echo "unexpected success: $*"; exit 1; fi
  grep -F "$pattern" "$tmp/err"
}
node compare.cjs
test "$(racket both.rkt)" = "$(printf 'wrap:ref\nwrap:red\nwrap:x')"
test "$(racket reader.rkt)" = "$(printf 'red\nref')"
expect_error 'identifier already required' racket conflict.rkt
cd "$tmp"
export LEAN_PATH=.
for f in Base Ref Wrap Red; do lean -o "$f.olean" "$f.lean"; done
test "$(lean Both.lean)" = "$(printf '"wrap:ref"\n"wrap:x"')"
expect_error 'elaboration function' lean Conflict.lean
expect_error 'ambiguous, possible interpretations' lean Terms.lean
test "$(lean Priority.lean)" = '"red"'
echo 'All four runtime checks passed.'
