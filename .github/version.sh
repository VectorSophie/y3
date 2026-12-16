#!/usr/bin/env bash
# Prints Y3's version, after checking that every place that carries it agrees.
# With a tag (v1.2.3), also checks the tag and that CHANGELOG.md has a section for it.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(sed -n 's/.*~version:"\([^"]*\)".*/\1/p' engine/bin/y3.ml)
fail=0
check() { # what, found
  if [ "$2" != "$version" ]; then echo "version: $1 says '$2', engine/bin/y3.ml says '$version'" >&2; fail=1; fi
}
check engine/lib/toolchain/replay.ml "$(sed -n 's/.*"y3 \([^ ]*\) (Y3BC.*/\1/p' engine/lib/toolchain/replay.ml)"
for crate in engine scene ide; do
  check "desktop/$crate/Cargo.toml" "$(sed -n 's/^version = "\(.*\)"/\1/p' "desktop/$crate/Cargo.toml")"
done
check desktop/vscode/package.json "$(sed -n 's/^  "version": "\(.*\)",/\1/p' desktop/vscode/package.json)"
check desktop/ide/y3-ide.rc "$(sed -n 's/^FILEVERSION \([0-9]*\),\([0-9]*\),\([0-9]*\),0/\1.\2.\3/p' desktop/ide/y3-ide.rc)"
grep -q "^## $version\b" CHANGELOG.md || { echo "version: CHANGELOG.md has no '## $version' section" >&2; fail=1; }

if [ -n "${1:-}" ]; then
  [ "$1" = "v$version" ] || { echo "version: the tag is '$1', the sources say v$version" >&2; fail=1; }
fi
[ $fail = 0 ] && echo "$version"
exit $fail
