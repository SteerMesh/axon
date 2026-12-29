#!/usr/bin/env bash
# Build, sign, verify and stage an Axon release in CI (release.yml).
#
# Usage: scripts/release-ci.sh <tag> <dist> <minisign-secret-key-file> <public-dir>
#
#   1. checks <tag> (vX.Y.Z[-(rc|beta|alpha).N]);
#   2. builds the unsigned release with scripts/release-local.sh (VERSION=<tag>)
#      into <dist>, with the default release host
#      (https://axon.steermesh.dev/axon/latest);
#   3. requires manifest.json .commit to equal the checked-out HEAD, then signs
#      SHA256SUMS and manifest.json with the (passwordless) minisign key, using
#      the trusted comment "mesh-axon <tag> <commit>";
#   4. runs `make verify` against the SteerMesh family public key;
#   5. stages the four raw mesh-axon binaries, their .sha256 sidecars,
#      manifest.json(.minisig), SHA256SUMS(.minisig), LICENSE, NOTICE (when
#      present) and THIRD_PARTY_NOTICES into <public-dir>/axon/latest/ (only
#      those), which is what `mesh mates install axon` reads.
#
# The caller's key file is never modified or deleted: the script signs from a
# private copy (mode 0600 in a fresh temp dir) and removes that copy when it
# exits, whatever the outcome. The caller removes its own file (release.yml
# does so with a trap).
#
# On a tag build THIRD_PARTY_NOTICES_FILE must be set (the notices job
# generates it without access to the signing key).
#
# Test-only override: RELEASE_CI_TEST_PUBKEY=<path/to/minisign.pub> verifies
# against that key instead of the family key. It is refused on a tag build
# (GITHUB_REF_TYPE=tag), so a real release is always verified against the
# family key. PUBKEY and DIST_BASE_URL from the environment are ignored.
set -euo pipefail

usage="usage: release-ci.sh <tag> <dist> <minisign-secret-key-file> <public-dir>"
TAG=${1:?$usage}
DIST=${2:?$usage}
KEY=${3:?$usage}
PUBLIC=${4:?$usage}
APP=mesh-axon
PLATFORMS="darwin-amd64 darwin-arm64 linux-amd64 linux-arm64"

die() { echo "release-ci: $*" >&2; exit 1; }

[ -f "$KEY" ] || die "minisign secret key file not found"
# Absolute path before any cd, then a private copy that only this script owns.
KEY="$(cd "$(dirname "$KEY")" && pwd -P)/$(basename "$KEY")"
KEYDIR=$(umask 077 && mktemp -d)
trap 'rm -rf "$KEYDIR"' EXIT
(umask 077 && cp "$KEY" "$KEYDIR/minisign.key")
SIGNKEY="$KEYDIR/minisign.key"

[[ $TAG =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(rc|beta|alpha)\.(0|[1-9][0-9]*))?$ ]] ||
  die "tag '$TAG' is not a valid release tag (expected vMAJOR.MINOR.PATCH[-(rc|beta|alpha).N], no leading zeros)"
for tool in minisign jq make go git; do
  command -v "$tool" >/dev/null || die "$tool not installed"
done
if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ -z "${THIRD_PARTY_NOTICES_FILE:-}" ]; then
  die "THIRD_PARTY_NOTICES_FILE must be set on a tag build"
fi

TEST_PUBKEY=${RELEASE_CI_TEST_PUBKEY:-}
if [ -n "$TEST_PUBKEY" ]; then
  [ "${GITHUB_REF_TYPE:-}" != tag ] || die "RELEASE_CI_TEST_PUBKEY is not allowed on a tag build"
  [ -f "$TEST_PUBKEY" ] || die "RELEASE_CI_TEST_PUBKEY file $TEST_PUBKEY not found"
  echo "release-ci: WARNING: verifying with test key $TEST_PUBKEY, NOT the family key (test run only)" >&2
fi

ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"

# --- 2. Build (unsigned) -----------------------------------------------------
unset PUBKEY DIST_BASE_URL VERIFY_UNSIGNED
make --no-print-directory release-local VERSION="$TAG" DIST="$DIST" DIST_BASE_URL=
DIST=$(cd "$DIST" && pwd -P)

# --- 3. Sign -----------------------------------------------------------------
HEAD_SHA=$(git rev-parse HEAD)
COMMIT=$(jq -r .commit "$DIST/manifest.json")
[ "$COMMIT" = "$HEAD_SHA" ] || die "manifest commit $COMMIT is not the checked-out HEAD $HEAD_SHA"
[ "$(jq -r .version "$DIST/manifest.json")" = "$TAG" ] || die "manifest version is not $TAG"
[[ $COMMIT =~ ^[0-9a-f]{40}$ ]] || die "manifest commit '$COMMIT' is not a full SHA"

TC="$APP $TAG $COMMIT"
echo "release-ci: signing SHA256SUMS and manifest.json, trusted comment: $TC"
# The key must be passwordless (minisign -G -W); stdin is closed so a key that
# needs a password fails instead of hanging.
minisign -S -s "$SIGNKEY" -t "$TC" -m "$DIST/SHA256SUMS" "$DIST/manifest.json" </dev/null >/dev/null ||
  die "minisign signing failed (is the key passwordless?)"
rm -rf "$KEYDIR"

# --- 4. Verify -----------------------------------------------------------------
# PUBKEY= on the make command line overrides any PUBKEY in the environment, so
# the family key (DIST_PUBKEY) is used unless the test override is set.
make --no-print-directory verify DIST="$DIST" PUBKEY="$TEST_PUBKEY" DIST_BASE_URL=

# --- 5. Stage for hosting -------------------------------------------------------
case "$PUBLIC" in ""|/|.|..) die "refusing public dir '$PUBLIC'";; esac
LATEST="$PUBLIC/axon/latest"
rm -rf "$LATEST"
mkdir -p "$LATEST"
files=(manifest.json manifest.json.minisig SHA256SUMS SHA256SUMS.minisig LICENSE THIRD_PARTY_NOTICES)
if [ -f "$DIST/NOTICE" ]; then files+=(NOTICE); fi
for k in $PLATFORMS; do files+=("$APP-$k" "$APP-$k.sha256"); done
for f in "${files[@]}"; do cp -p "$DIST/$f" "$LATEST/$f"; done
for f in "${files[@]}"; do cmp -s "$DIST/$f" "$LATEST/$f" || die "staged $f differs from $DIST/$f"; done
[ "$(find "$LATEST" -type f | wc -l | tr -d ' ')" -eq "${#files[@]}" ] || die "unexpected files in $LATEST"
echo "release-ci: staged ${#files[@]} files in $LATEST"
echo "release-ci: $TAG ($COMMIT) built, signed, verified and staged"
