#!/usr/bin/env bash
# Verify a signed Axon release directory (built by scripts/release-local.sh).
# Fails closed.
#
# Usage: scripts/verify-release.sh <dist> <pubkey-string> [pubkey-file]
#
# If pubkey-file is non-empty it overrides the pubkey string. DIST_BASE_URL
# (env) overrides the expected raw-binary host, as for release-local.sh;
# default https://axon.steermesh.dev/axon/latest.
#
# VERIFY_UNSIGNED=1 checks an UNSIGNED dry-run directory: every layout,
# checksum and manifest check runs, the two .minisig files must be absent and
# no signature is checked. Local testing only; refused on a tag build
# (GITHUB_REF_TYPE=tag).
set -euo pipefail
DIST=${1:?usage: verify-release.sh <dist> <pubkey> [pubkey-file]}
PUBKEY=${2:-}
PUBKEY_FILE=${3:-}
APP=mesh-axon
RELAY=axon-relay
WANT_PLATFORMS="darwin-amd64 darwin-arm64 linux-amd64 linux-arm64"
RELAY_ONLY="axon-relay-windows-amd64.exe"
# SteerMesh family minisign public key (same as DIST_PUBKEY in the Makefile
# and distSigningPubKey in mesh's internal/ops/steer.go).
FAMILY_PUBKEY=RWTGgPOWtlyww8hrinMztqiibA13KE7uSqy2kakDP8XwDnBb6krNY9/c
DEFAULT_BASE_URL=https://axon.steermesh.dev/axon/latest
BASE_URL=${DIST_BASE_URL:-$DEFAULT_BASE_URL}
BASE_URL=${BASE_URL%/}
UNSIGNED=${VERIFY_UNSIGNED:-}

die() { echo "verify: $*" >&2; exit 1; }
command -v jq >/dev/null || die "jq not installed"
[[ $BASE_URL =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$ ]] ||
  die "DIST_BASE_URL '$BASE_URL' must be an https URL without query, fragment or spaces"

if [ "$UNSIGNED" = 1 ]; then
  [ "${GITHUB_REF_TYPE:-}" != tag ] || die "VERIFY_UNSIGNED is not allowed on a tag build"
  echo "verify: WARNING: VERIFY_UNSIGNED=1, signatures are NOT checked (dry run only)" >&2
else
  command -v minisign >/dev/null || die "minisign not installed"
  if [ -n "$PUBKEY_FILE" ]; then
    [ -f "$PUBKEY_FILE" ] || die "PUBKEY file $PUBKEY_FILE not found"
    KEYARGS=(-p "$(cd "$(dirname "$PUBKEY_FILE")" && pwd)/$(basename "$PUBKEY_FILE")")
    KEY=$(sed -n 2p "$PUBKEY_FILE" | tr -d '[:space:]')
  else
    [ -n "$PUBKEY" ] || die "no public key"
    KEYARGS=(-P "$PUBKEY")
    KEY=$PUBKEY
  fi
fi

# Minisign key ID: bytes 2..9 of the decoded key, printed little-endian.
keyid() {
  printf '%s' "$1" | base64 -d 2>/dev/null | od -An -tx1 -j2 -N8 |
    awk '{ for (i = NF; i >= 1; i--) printf "%s", toupper($i) } END { print "" }'
}
NOT_FAMILY=0
if [ "$UNSIGNED" != 1 ] && [ "$KEY" != "$FAMILY_PUBKEY" ]; then
  NOT_FAMILY=1
  echo "verify: WARNING: verifying with key ID $(keyid "$KEY"), which is NOT the SteerMesh family key (ID $(keyid "$FAMILY_PUBKEY"))." >&2
  echo "verify: WARNING: an OK below does not make this release publishable; unset PUBKEY to check the family signature." >&2
fi

# The release must be tagged at the commit it was built from.
HEAD_SHA=$(git -C "$(dirname "$0")" rev-parse HEAD 2>/dev/null || true)
cd "$DIST" || die "DIST $DIST not found"
for f in SHA256SUMS manifest.json; do [ -f "$f" ] || die "missing $f"; done
if [ "$UNSIGNED" = 1 ]; then
  for f in SHA256SUMS.minisig manifest.json.minisig; do [ ! -e "$f" ] || die "$f present in an unsigned dry run"; done
else
  for f in SHA256SUMS.minisig manifest.json.minisig; do [ -f "$f" ] || die "missing $f"; done
fi

jq -e 'type == "object" and (.version | type == "string") and (.commit | type == "string") and (.platforms | type == "object")' \
  manifest.json >/dev/null || die "manifest.json malformed"
VERSION=$(jq -r .version manifest.json)
[[ $VERSION =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-(rc|beta|alpha)\.(0|[1-9][0-9]*))?$ ]] ||
  die "manifest version '$VERSION' is not a valid release version"
COMMIT=$(jq -r .commit manifest.json)
WANT_TC="$APP $VERSION $COMMIT"
if [ -n "$HEAD_SHA" ] && [ "$HEAD_SHA" != "$COMMIT" ]; then
  echo "verify: WARNING: git HEAD $HEAD_SHA is not the built commit $COMMIT; tag $COMMIT, not HEAD." >&2
fi

if [ "$UNSIGNED" != 1 ]; then
  for f in SHA256SUMS manifest.json; do
    out=$(minisign -V "${KEYARGS[@]}" -m "$f" 2>&1) || die "signature check FAILED for $f"
    tc=$(printf '%s\n' "$out" | sed -n 's/^Trusted comment: //p')
    [ "$tc" = "$WANT_TC" ] || die "trusted comment for $f is '$tc', want '$WANT_TC'"
  done
fi

got=$(jq -r '.platforms | keys | sort | join(" ")' manifest.json)
[ "$got" = "$WANT_PLATFORMS" ] || die "manifest platforms '$got', want '$WANT_PLATFORMS'"

shasum -a 256 -c SHA256SUMS >/dev/null || die "SHA256SUMS check failed"
sumof() { awk -v f="$1" '$2 == f || $2 == "*" f { print $1 }' SHA256SUMS; }
sizeof() { wc -c < "$1" | tr -d ' '; }
# sidecar <raw>: exactly one "<hex>  <raw>" line matching SHA256SUMS.
sidecar() {
  local s
  s=$(sumof "$1")
  [ -n "$s" ] || die "no SHA256SUMS line for $1"
  [ -x "$1" ] || die "raw binary $1 is not executable"
  [ -f "$1.sha256" ] || die "missing sidecar $1.sha256"
  printf '%s  %s\n' "$s" "$1" | cmp -s - "$1.sha256" ||
    die "sidecar $1.sha256 is not exactly '<sha256>  $1'"
}

DOCS=(LICENSE THIRD_PARTY_NOTICES)
[ -e NOTICE ] && DOCS+=(NOTICE)
for f in "${DOCS[@]}"; do [ -s "$f" ] || die "missing $f"; done
gh_base="https://github.com/SteerMesh/axon/releases/download/$VERSION"
expected=(.mesh-axon-release SHA256SUMS manifest.json "${DOCS[@]}")
[ "$UNSIGNED" = 1 ] || expected+=(SHA256SUMS.minisig manifest.json.minisig)
n=0
for k in $WANT_PLATFORMS; do
  os=${k%-*}; arch=${k#*-}
  tarball="${APP}_${VERSION}_${os}_${arch}.tar.gz"
  rawname="${APP}-${os}-${arch}"
  relay="${RELAY}-${os}-${arch}"
  expected+=("$tarball" "$rawname" "$rawname.sha256" "$relay" "$relay.sha256")

  # Tarball: listed in SHA256SUMS and described by platforms[k].archive.
  [ -f "$tarball" ] || die "missing tarball $tarball"
  tsum=$(sumof "$tarball")
  [ -n "$tsum" ] || die "no SHA256SUMS line for $tarball"
  jq -e --arg k "$k" --arg s "$tsum" --arg f "$tarball" --arg u "$gh_base/$tarball" \
    --argjson z "$(sizeof "$tarball")" \
    '.platforms[$k].archive | (.sha256 == $s) and (.file == $f) and (.url == $u) and (.size == $z)' \
    manifest.json >/dev/null || die "manifest archive entry $k disagrees with SHA256SUMS/$tarball"

  # Raw mesh-axon: what `mesh mates install axon` downloads via platforms[k].url
  # (and, on the GitHub fallback, as release asset + .sha256 sidecar).
  [ -f "$rawname" ] || die "missing raw binary $rawname"
  sidecar "$rawname"
  rsum=$(sumof "$rawname")
  jq -e --arg k "$k" --arg s "$rsum" --arg f "$rawname" --arg u "$BASE_URL/$rawname" \
    --argjson z "$(sizeof "$rawname")" \
    '.platforms[$k] | (.sha256 == $s) and (.file == $f) and (.url == $u) and (.size == $z)' \
    manifest.json >/dev/null || die "manifest entry $k disagrees with SHA256SUMS/$rawname"
  [ -f "$relay" ] || die "missing raw binary $relay"
  sidecar "$relay"

  # Raw binaries are the same bytes as inside the tarball, which also carries
  # the same LICENSE / NOTICE / THIRD_PARTY_NOTICES as DIST.
  for pair in "$APP:$rawname" "$RELAY:$relay"; do
    tbin=$(tar -xzOf "$tarball" "${tarball%.tar.gz}/${pair%%:*}" | shasum -a 256 | awk '{print $1}') ||
      die "cannot read ${pair%%:*} from $tarball"
    [ "$tbin" = "$(sumof "${pair#*:}")" ] || die "raw binary ${pair#*:} differs from ${pair%%:*} in $tarball"
  done
  for f in "${DOCS[@]}"; do
    tar -xzOf "$tarball" "${tarball%.tar.gz}/$f" 2>/dev/null | cmp -s - "$f" ||
      die "$f in $tarball is missing or differs from $DIST/$f"
  done
  n=$((n + 3))
done
for r in $RELAY_ONLY; do
  [ -f "$r" ] || die "missing raw binary $r"
  sidecar "$r"
  expected+=("$r" "$r.sha256")
  n=$((n + 1))
done
[ "$(wc -l < SHA256SUMS | tr -d ' ')" -eq "$n" ] || die "SHA256SUMS has $(wc -l < SHA256SUMS | tr -d ' ') entries, want $n"
shopt -s dotglob nullglob
for f in *; do
  ok=0
  for e in "${expected[@]}"; do [ "$f" = "$e" ] && { ok=1; break; }; done
  [ "$ok" -eq 1 ] || die "unexpected file $f in $DIST"
done
if [ "$UNSIGNED" = 1 ]; then
  echo "verify: checksums, raw binaries and manifest ($VERSION) OK in $DIST (UNSIGNED dry run; signatures not checked)"
elif [ "$NOT_FAMILY" -eq 1 ]; then
  echo "verify: checksums, raw binaries, manifest ($VERSION) and signatures OK in $DIST, but signed with key ID $(keyid "$KEY"), NOT the family key"
else
  echo "verify: checksums, raw binaries, manifest ($VERSION) and signatures OK in $DIST"
fi
