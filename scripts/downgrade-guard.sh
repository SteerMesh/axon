#!/usr/bin/env bash
# Refuse to publish a release older than what is already published.
#
# Usage: scripts/downgrade-guard.sh <tag> <github-latest-tag-or-empty> [<hosted-manifest-url>...]
#
# Fails if the GitHub "latest" release (ignored when it is <tag> itself, i.e. a
# rerun) or the version in any hosted manifest.json has a higher semver
# precedence than <tag>. A hosted manifest that is missing or unreachable is
# no constraint (logged). A published version that is not a valid release
# version is refused (fail closed). Signatures are not checked here: this
# guard only ever refuses, it never allows anything that is otherwise refused.
set -euo pipefail

usage="usage: downgrade-guard.sh <tag> <github-latest-tag-or-empty> [<hosted-manifest-url>...]"
TAG=${1:?$usage}
LATEST=${2-}
shift 2 || { echo "$usage" >&2; exit 2; }
# Same grammar as mesh and release-ci.sh (no leading zeros).
RE='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(rc|beta|alpha)\.(0|[1-9][0-9]*))?$'

die() { echo "downgrade-guard: $*" >&2; exit 1; }
[[ $TAG =~ $RE ]] || die "tag '$TAG' is not a valid release tag"

# key <version>: a sortable tuple. A stable release sorts after its
# pre-releases (alpha < beta < rc).
key() {
  [[ $1 =~ $RE ]] || return 1
  local pre=3 n=0
  case "${BASH_REMATCH[5]}" in alpha) pre=0;; beta) pre=1;; rc) pre=2;; esac
  if [ -n "${BASH_REMATCH[6]}" ]; then n=$((10#${BASH_REMATCH[6]})); fi
  # 10#: force base 10 (the grammar already forbids leading zeros).
  printf '%d %d %d %d %d\n' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))" \
    "$((10#${BASH_REMATCH[3]}))" "$pre" "$n"
}
# newer <a> <b>: true if a has higher precedence than b.
newer() {
  local a b i
  read -r -a a <<<"$(key "$1")"
  read -r -a b <<<"$(key "$2")"
  for i in 0 1 2 3 4; do
    [ "${a[$i]}" -gt "${b[$i]}" ] && return 0
    [ "${a[$i]}" -lt "${b[$i]}" ] && return 1
  done
  return 1
}
check() { # check <source> <version>
  key "$2" >/dev/null || die "$1 has version '$2', which is not a valid release version; refusing"
  if newer "$2" "$TAG"; then
    die "$1 is at $2, newer than $TAG; refusing to downgrade"
  fi
  echo "downgrade-guard: $1 is at $2; $TAG is not older"
}

if [ -z "$LATEST" ]; then
  echo "downgrade-guard: no GitHub latest release; no constraint"
elif [ "$LATEST" = "$TAG" ]; then
  echo "downgrade-guard: GitHub latest release is $TAG itself (rerun); no constraint"
else
  check "GitHub latest release" "$LATEST"
fi

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
for url in "$@"; do
  if ! curl -fsSL --retry 2 --max-time 30 -o "$WORK/m.json" "$url" 2>"$WORK/err"; then
    echo "downgrade-guard: $url not reachable or missing ($(tr '\n' ' ' <"$WORK/err")); no constraint"
    continue
  fi
  v=$(jq -r '.version // empty' "$WORK/m.json" 2>/dev/null) || v=
  [ -n "$v" ] || die "$url has no readable version; refusing"
  check "$url" "$v"
done
echo "downgrade-guard: OK, $TAG may be published"
