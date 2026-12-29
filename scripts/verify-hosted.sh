#!/usr/bin/env bash
# Verify a published Axon release on the hosting site(s).
#
# Usage: scripts/verify-hosted.sh <tag> <primary-base-url> [<fallback-base-url>...]
#
# In production: primary https://axon.steermesh.dev/axon/latest (the host
# `mesh mates install axon` reads), fallback
# https://steermesh-axon.web.app/axon/latest (same Firebase site).
#
# For each base URL: fetch manifest.json and manifest.json.minisig, verify the
# signature with the family key, require the trusted comment to be
# "mesh-axon <tag> <manifest commit>", the manifest version to equal <tag>
# and the platforms to be exactly darwin-amd64 darwin-arm64 linux-amd64
# linux-arm64, each with url
# https://axon.steermesh.dev/axon/latest/mesh-axon-<goos>-<goarch>.
# Each raw binary is then downloaded from THIS base (same file name) and its
# sha256 checked against the manifest. LICENSE, THIRD_PARTY_NOTICES and (when
# the release has one) NOTICE are downloaded from the same base and must be
# byte-identical to the copies in the local release directory VERIFY_DIST
# (default: dist).
#
# Pass rule:
#   AXON_DOMAIN_LIVE=true    the primary base must pass (custom domain and
#                            certificate are live); fallbacks are informative.
#   otherwise                at least one base must pass; a warning names the
#                            ones that did not.
# Each base is retried (VERIFY_ATTEMPTS, default 5, VERIFY_DELAY seconds apart,
# default 15) to ride out CDN propagation.
#
# VERIFY_PUBKEY_FILE overrides the family key for local/PR testing only; it is
# refused on a tag build (GITHUB_REF_TYPE=tag).
set -euo pipefail

usage="usage: verify-hosted.sh <tag> <primary-base-url> [<fallback-base-url>...]"
TAG=${1:?$usage}
shift
[ "$#" -ge 1 ] || { echo "$usage" >&2; exit 2; }
APP=mesh-axon
FAMILY_PUBKEY=RWTGgPOWtlyww8hrinMztqiibA13KE7uSqy2kakDP8XwDnBb6krNY9/c
CANONICAL_BASE=https://axon.steermesh.dev/axon/latest
WANT_PLATFORMS="darwin-amd64 darwin-arm64 linux-amd64 linux-arm64"
ATTEMPTS=${VERIFY_ATTEMPTS:-5}
DELAY=${VERIFY_DELAY:-15}
DOMAIN_LIVE=${AXON_DOMAIN_LIVE:-}
DIST=${VERIFY_DIST:-dist}

die() { echo "verify-hosted: $*" >&2; exit 1; }
[[ $TAG =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(rc|beta|alpha)\.(0|[1-9][0-9]*))?$ ]] ||
  die "tag '$TAG' is not a valid release tag (expected vMAJOR.MINOR.PATCH[-(rc|beta|alpha).N], no leading zeros)"
if [ -n "${VERIFY_PUBKEY_FILE:-}" ]; then
  [ "${GITHUB_REF_TYPE:-}" != tag ] || die "VERIFY_PUBKEY_FILE is not allowed on a tag build"
  [ -f "$VERIFY_PUBKEY_FILE" ] || die "VERIFY_PUBKEY_FILE $VERIFY_PUBKEY_FILE not found"
  KEYARGS=(-p "$VERIFY_PUBKEY_FILE")
  echo "verify-hosted: WARNING: using $VERIFY_PUBKEY_FILE, NOT the family key" >&2
else
  KEYARGS=(-P "$FAMILY_PUBKEY")
fi
command -v minisign >/dev/null || die "minisign not installed"
command -v jq >/dev/null || die "jq not installed"
command -v curl >/dev/null || die "curl not installed"
DOCS=(LICENSE THIRD_PARTY_NOTICES)
[ -e "$DIST/NOTICE" ] && DOCS+=(NOTICE)
for f in "${DOCS[@]}"; do
  [ -s "$DIST/$f" ] || die "missing $DIST/$f (set VERIFY_DIST to the release directory)"
done
DIST=$(cd "$DIST" && pwd -P)

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# check_base <base>: prints "OK ..." and returns 0, or prints the reason and
# returns 1. It runs inside `if msg=$(...)`, where set -e is suspended, so
# every step fails explicitly.
check_base() {
  local base=${1%/} d out tc ver commit keys k f url want got
  d=$(mktemp -d "$WORK/x.XXXXXX") || { echo "mktemp failed"; return 1; }
  curl -fsSL --retry 2 -o "$d/manifest.json" "$base/manifest.json" ||
    { echo "cannot fetch $base/manifest.json"; return 1; }
  curl -fsSL --retry 2 -o "$d/manifest.json.minisig" "$base/manifest.json.minisig" ||
    { echo "cannot fetch $base/manifest.json.minisig"; return 1; }
  out=$(minisign -V "${KEYARGS[@]}" -m "$d/manifest.json" 2>&1) ||
    { echo "signature verification failed for $base/manifest.json"; return 1; }
  jq -e 'type == "object" and (.version | type == "string") and (.commit | type == "string") and (.platforms | type == "object")' \
    "$d/manifest.json" >/dev/null 2>&1 || { echo "manifest.json malformed"; return 1; }
  ver=$(jq -r .version "$d/manifest.json") || { echo "manifest.json malformed"; return 1; }
  commit=$(jq -r .commit "$d/manifest.json") || { echo "manifest.json malformed"; return 1; }
  [ "$ver" = "$TAG" ] || { echo "published version $ver != $TAG"; return 1; }
  tc=$(printf '%s\n' "$out" | sed -n 's/^Trusted comment: //p') || { echo "cannot read trusted comment"; return 1; }
  [ "$tc" = "$APP $TAG $commit" ] || { echo "trusted comment '$tc' != '$APP $TAG $commit'"; return 1; }
  keys=$(jq -r '.platforms | keys | sort | join(" ")' "$d/manifest.json") || { echo "manifest.json malformed"; return 1; }
  [ "$keys" = "$WANT_PLATFORMS" ] || { echo "manifest platforms '$keys', want '$WANT_PLATFORMS'"; return 1; }
  for k in $WANT_PLATFORMS; do
    f="$APP-$k"
    url=$(jq -r --arg k "$k" '.platforms[$k].url' "$d/manifest.json") || { echo "manifest.json malformed"; return 1; }
    want=$(jq -r --arg k "$k" '.platforms[$k].sha256' "$d/manifest.json") || { echo "manifest.json malformed"; return 1; }
    [ "$url" = "$CANONICAL_BASE/$f" ] || { echo "platforms[$k].url is '$url', want '$CANONICAL_BASE/$f'"; return 1; }
    [[ $want =~ ^[0-9a-f]{64}$ ]] || { echo "platforms[$k].sha256 '$want' is not a sha256"; return 1; }
    curl -fsSL --retry 2 -o "$d/$f" "$base/$f" || { echo "cannot fetch $base/$f"; return 1; }
    got=$(shasum -a 256 "$d/$f" | awk '{print $1}') || { echo "cannot hash $f"; return 1; }
    [ "$got" = "$want" ] || { echo "$f sha256 $got != manifest $want"; return 1; }
  done
  for f in "${DOCS[@]}"; do
    curl -fsSL --retry 2 -o "$d/$f" "$base/$f" || { echo "cannot fetch $base/$f"; return 1; }
    cmp -s "$d/$f" "$DIST/$f" || { echo "$base/$f differs from $DIST/$f"; return 1; }
  done
  echo "signature, version $TAG, 4 binaries, ${DOCS[*]} OK"
}

primary=${1%/}
passed=()
failed=()
for base in "$@"; do
  base=${base%/}
  ok=0
  for i in $(seq 1 "$ATTEMPTS"); do
    if msg=$(check_base "$base"); then
      echo "verify-hosted: PASS $base: $msg"
      passed+=("$base"); ok=1
      break
    fi
    echo "verify-hosted: attempt $i/$ATTEMPTS failed for $base: $msg" >&2
    if [ "$i" -lt "$ATTEMPTS" ]; then sleep "$DELAY"; fi
  done
  if [ "$ok" -eq 0 ]; then failed+=("$base"); fi
done

primary_ok=0
for b in ${passed[@]+"${passed[@]}"}; do
  if [ "$b" = "$primary" ]; then primary_ok=1; fi
done

if [ "$DOMAIN_LIVE" = true ]; then
  [ "$primary_ok" -eq 1 ] ||
    die "FAILED: AXON_DOMAIN_LIVE=true but the primary host $primary does not serve a valid signed $TAG release"
elif [ "${#passed[@]}" -eq 0 ]; then
  die "FAILED: no host serves a valid signed $TAG release"
fi
if [ "${#failed[@]}" -gt 0 ]; then
  echo "verify-hosted: WARNING: not verified on ${failed[*]} (DNS or custom-domain setup may be pending; set AXON_DOMAIN_LIVE=true once it is live)" >&2
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::warning::hosted release not verified on ${failed[*]}"; fi
fi
echo "verify-hosted: $TAG verified on: ${passed[*]}"
