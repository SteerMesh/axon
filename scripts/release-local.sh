#!/usr/bin/env bash
# Build an UNSIGNED Axon release locally (SteerMesh family layout, as in
# SteerMesh/reflex): reproducible cross-builds, one tarball per platform,
# raw per-platform binaries with .sha256 sidecars, SHA256SUMS and
# manifest.json. Never invokes minisign, never reads keys or credentials; it
# prints the signing command for the owner instead.
#
# What `mesh mates install axon` (github.com/SteerMesh/mesh,
# internal/ops/axon_install.go) consumes:
#   - signed manifest  https://axon.steermesh.dev/axon/latest/manifest.json
#     (+ manifest.json.minisig over the exact bytes), platforms keyed
#     "<goos>-<goarch>" with {url, sha256}; url is the raw mesh-axon binary on
#     the release host (DIST_BASE_URL, default
#     https://axon.steermesh.dev/axon/latest), https only.
#   - GitHub fallback  release assets mesh-axon-<goos>-<goarch> and
#     mesh-axon-<goos>-<goarch>.sha256 ("<hex>  <file>").
# The tarball details are under platforms[].archive and point at the GitHub
# release.
#
# Shipped: mesh-axon for darwin/linux x amd64/arm64 (it does not build for
# windows), axon-relay for the same four plus windows/amd64 (raw binaries, as
# previous releases did). Each tarball mesh-axon_<v>_<os>_<arch>.tar.gz holds
# mesh-axon, axon-relay, LICENSE, NOTICE (when present), THIRD_PARTY_NOTICES
# and README.md; LICENSE, NOTICE and THIRD_PARTY_NOTICES are also written
# next to manifest.json.
#
# THIRD_PARTY_NOTICES is generated with scripts/notices.sh (Go packages
# compiled into the binaries; the web PWA is not part of the release), or
# taken from THIRD_PARTY_NOTICES_FILE when set (release.yml generates it in a
# job without secrets).
#
# Usage: scripts/release-local.sh <version> <out-dir>
set -euo pipefail

VERSION=${1:?usage: release-local.sh <version> <out-dir>}
OUT=${2:?usage: release-local.sh <version> <out-dir>}
APP=mesh-axon
RELAY=axon-relay
REPO=SteerMesh/axon
PLATFORMS="darwin/amd64 darwin/arm64 linux/amd64 linux/arm64"
RELAY_ONLY_PLATFORMS="windows/amd64"
MARKER=.mesh-axon-release
DEFAULT_BASE_URL=https://axon.steermesh.dev/axon/latest
BASE_URL=${DIST_BASE_URL:-$DEFAULT_BASE_URL}
BASE_URL=${BASE_URL%/}

die() { echo "release-local: $*" >&2; exit 1; }

# Same version grammar as mesh: no leading zeros in any numeric field.
[[ $VERSION =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(rc|beta|alpha)\.(0|[1-9][0-9]*))?$ ]] ||
  die "VERSION '$VERSION' must match vX.Y.Z or vX.Y.Z-(rc|beta|alpha).N (no leading zeros)"
command -v jq >/dev/null || die "jq not installed"
command -v go >/dev/null || die "go not installed"
[[ $BASE_URL =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$ ]] ||
  die "DIST_BASE_URL '$BASE_URL' must be an https URL without query, fragment or spaces"

ROOT=$(git rev-parse --show-toplevel)
cd "$ROOT"
[ -z "$(git status --porcelain)" ] || die "working tree is dirty; commit or stash first"
for f in LICENSE README.md; do [ -f "$f" ] || die "$f missing"; done
DOCS=(LICENSE README.md)
if [ -f NOTICE ]; then DOCS+=(NOTICE); fi

# Guard the output directory before deleting anything.
case "$OUT" in ""|/|.|..) die "refusing DIST='$OUT'";; esac
if [ -e "$OUT" ]; then
  [ -d "$OUT" ] || die "DIST '$OUT' exists and is not a directory"
  abs=$(cd "$OUT" && pwd -P)
  for bad in / "$(cd "$ROOT" && pwd -P)" "$(cd "$HOME" && pwd -P)"; do
    [ "$abs" != "$bad" ] || die "refusing DIST='$OUT' ($abs)"
  done
  if [ -n "$(ls -A "$OUT")" ]; then
    [ -f "$OUT/$MARKER" ] || die "DIST '$OUT' is non-empty and was not created by release-local; remove it yourself"
    rm -rf "$OUT"
  fi
fi
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd -P)
: > "$OUT/$MARKER"

COMMIT=$(git rev-parse HEAD)
EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct HEAD)}
STAMP=$(TZ=UTC date -r "$EPOCH" +%Y%m%d%H%M.%S 2>/dev/null || TZ=UTC date -d "@$EPOCH" +%Y%m%d%H%M.%S)
ISO=$(TZ=UTC date -r "$EPOCH" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || TZ=UTC date -d "@$EPOCH" +%Y-%m-%dT%H:%M:%SZ)

if tar --version 2>/dev/null | grep -q 'GNU tar'; then
  TARFLAGS=(--format=ustar --sort=name --mtime="@$EPOCH" --owner=0 --group=0 --numeric-owner --no-recursion)
else
  TARFLAGS=(--format=ustar --uid 0 --gid 0 --uname root --gname root -n)
fi

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

NOTICES="$WORK/THIRD_PARTY_NOTICES"
if [ -n "${THIRD_PARTY_NOTICES_FILE:-}" ]; then
  [ -s "$THIRD_PARTY_NOTICES_FILE" ] || die "THIRD_PARTY_NOTICES_FILE '$THIRD_PARTY_NOTICES_FILE' is missing or empty"
  cp "$THIRD_PARTY_NOTICES_FILE" "$NOTICES"
else
  scripts/notices.sh "$NOTICES"
fi
[ -z "$(git status --porcelain -- go.mod go.sum)" ] || die "go.mod/go.sum changed during the build"

# gobuild <goos> <goarch> <pkg> <out> [ldflags-extra]
gobuild() {
  CGO_ENABLED=0 GOOS=$1 GOARCH=$2 GOFLAGS=-mod=readonly go build -trimpath -buildvcs=false \
    -ldflags="-s -w -buildid= ${5:-}" -o "$4" "$3"
}

# raw <src> <name>: copy a binary to $OUT/<name> with a "<hex>  <name>" sidecar
# (the form mesh's parseChecksumLine reads).
raw() {
  cp "$1" "$OUT/$2"
  chmod 0755 "$OUT/$2"
  TZ=UTC touch -t "$STAMP" "$OUT/$2"
  (cd "$OUT" && shasum -a 256 "$2" > "$2.sha256")
  TZ=UTC touch -t "$STAMP" "$OUT/$2.sha256"
}

platforms='{}'
sums=()
for p in $PLATFORMS; do
  os=${p%/*}; arch=${p#*/}
  name="${APP}_${VERSION}_${os}_${arch}"
  stage="$WORK/$name"; mkdir -p "$stage"
  gobuild "$os" "$arch" ./cmd/mesh-axon "$stage/$APP" "-X main.version=${VERSION}"
  gobuild "$os" "$arch" ./cmd/axon-relay "$stage/$RELAY"
  cp "${DOCS[@]}" "$stage/"
  cp "$NOTICES" "$stage/THIRD_PARTY_NOTICES"
  chmod 0755 "$stage" "$stage/$APP" "$stage/$RELAY"
  for f in "${DOCS[@]}" THIRD_PARTY_NOTICES; do chmod 0644 "$stage/$f"; done
  find "$stage" -exec env TZ=UTC touch -t "$STAMP" {} +
  (cd "$WORK" && find "$name" -print | LC_ALL=C sort > "$WORK/$name.list" &&
    tar -c "${TARFLAGS[@]}" -f - -T "$WORK/$name.list") | gzip -n -9 > "$OUT/$name.tar.gz"
  asum=$(shasum -a 256 "$OUT/$name.tar.gz" | awk '{print $1}')
  asize=$(wc -c < "$OUT/$name.tar.gz" | tr -d ' ')

  # Raw binaries: the same bytes as inside the tarball.
  rawname="${APP}-${os}-${arch}"
  raw "$stage/$APP" "$rawname"
  raw "$stage/$RELAY" "${RELAY}-${os}-${arch}"
  rsum=$(awk '{print $1}' "$OUT/$rawname.sha256")
  rsize=$(wc -c < "$OUT/$rawname" | tr -d ' ')

  sums+=("$name.tar.gz" "$rawname" "${RELAY}-${os}-${arch}")
  gh_base="https://github.com/$REPO/releases/download/$VERSION"
  platforms=$(jq -c --arg k "$os-$arch" \
    --arg u "$BASE_URL/$rawname" --arg s "$rsum" --arg f "$rawname" --argjson z "$rsize" \
    --arg au "$gh_base/$name.tar.gz" --arg ash "$asum" --arg af "$name.tar.gz" --argjson az "$asize" \
    '. + {($k): {url: $u, sha256: $s, file: $f, size: $z,
                 archive: {url: $au, sha256: $ash, file: $af, size: $az}}}' <<<"$platforms")
done

# axon-relay only (GitHub release asset, not in the manifest).
for p in $RELAY_ONLY_PLATFORMS; do
  os=${p%/*}; arch=${p#*/}
  ext=""; [ "$os" = windows ] && ext=.exe
  rname="${RELAY}-${os}-${arch}${ext}"
  gobuild "$os" "$arch" ./cmd/axon-relay "$WORK/$rname"
  raw "$WORK/$rname" "$rname"
  sums+=("$rname")
done

# LICENSE, NOTICE and THIRD_PARTY_NOTICES next to manifest.json (also in each tarball).
for f in LICENSE NOTICE; do
  if [ -f "$f" ]; then cp "$f" "$OUT/$f"; chmod 0644 "$OUT/$f"; TZ=UTC touch -t "$STAMP" "$OUT/$f"; fi
done
cp "$NOTICES" "$OUT/THIRD_PARTY_NOTICES"
chmod 0644 "$OUT/THIRD_PARTY_NOTICES"
TZ=UTC touch -t "$STAMP" "$OUT/THIRD_PARTY_NOTICES"

# SHA256SUMS lists tarballs and raw binaries (not the .sha256 sidecars).
# (bash 3.2 on macOS has no mapfile; read stops at EOF with status 1.)
IFS=$'\n' read -r -d '' -a sorted < <(printf '%s\n' "${sums[@]}" | LC_ALL=C sort) || true
[ "${#sorted[@]}" -eq "${#sums[@]}" ] || die "internal: file list mismatch"
(cd "$OUT" && shasum -a 256 "${sorted[@]}" > SHA256SUMS)
jq -S --arg v "$VERSION" --arg n "$APP" --arg c "$COMMIT" --arg d "$ISO" \
  --arg r "https://github.com/$REPO" \
  '{version: $v, platforms: ., name: $n, commit: $c, source_date: $d, repository: $r}' \
  <<<"$platforms" > "$OUT/manifest.json"

echo
echo "Unsigned release written to $OUT:"
(cd "$OUT" && ls -1)
echo
echo "Owner: sign LOCALLY with the family minisign key (this script did not):"
echo "  minisign -S -s <path/to/family-minisign.key> -t \"$APP $VERSION $COMMIT\" -m \"$OUT/SHA256SUMS\" \"$OUT/manifest.json\""
echo "Then verify:"
echo "  make verify DIST=\"$OUT\""
