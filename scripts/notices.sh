#!/usr/bin/env bash
# Write THIRD_PARTY_NOTICES: the license of every third-party Go package
# compiled into the release binaries, plus the Go standard library and
# runtime. Uses a pinned go-licenses; never modifies go.mod or go.sum (it
# runs with -mod=readonly and fails if either file changes).
#
# Usage: scripts/notices.sh [output-file]   (default: THIRD_PARTY_NOTICES)
#
# Packages are collected for every shipped GOOS/GOARCH (the union), so
# platform-specific dependencies are covered: mesh-axon and axon-relay for
# darwin/linux amd64/arm64, and axon-relay alone for windows/amd64 (mesh-axon
# does not build for windows). NOTICES_PKGS overrides the package list for
# every target (testing only). The output has no URLs, local paths or timestamps: the same
# sources and Go toolchain give the same bytes.
#
# Fails if a package's license cannot be identified, unless the package is
# listed in scripts/notices-overrides.tsv (optional; one line per package:
# <import path> TAB <SPDX id> TAB <license text file, relative to scripts/>
# TAB <where that license is stated>), for packages that declare a license
# without shipping a license file. Also fails if the scanned packages have
# third-party module dependencies but the report lists none.
set -euo pipefail

GO_LICENSES_VERSION=v2.0.1
# <goos>-<goarch>:<packages, comma-separated>; the same matrix as
# scripts/release-local.sh.
BOTH=./cmd/mesh-axon,./cmd/axon-relay
TARGETS="darwin-amd64:$BOTH darwin-arm64:$BOTH linux-amd64:$BOTH linux-arm64:$BOTH windows-amd64:./cmd/axon-relay"

die() { echo "notices: $*" >&2; exit 1; }

OUT=${1:-THIRD_PARTY_NOTICES}
case "$OUT" in /*) ;; *) OUT="$(pwd -P)/$OUT" ;; esac

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$ROOT"
command -v go >/dev/null || die "go not installed"
# The real toolchain binary (not a version-manager shim), usable from any directory.
GO="$(go env GOROOT)/bin/go"
[ -x "$GO" ] || die "cannot find the go binary under GOROOT"

OVERRIDES="$ROOT/scripts/notices-overrides.tsv"
[ -f "$OVERRIDES" ] || OVERRIDES=/dev/null

modsum() { cksum go.mod go.sum 2>/dev/null || true; }
before=$(modsum)

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Build the tool for the host, outside the module (go install pkg@version
# never touches this repository's go.mod/go.sum).
(cd "$WORK" &&
  GOOS="$("$GO" env GOHOSTOS)" GOARCH="$("$GO" env GOHOSTARCH)" GOFLAGS='' GOBIN="$WORK/bin" \
    "$GO" install "github.com/google/go-licenses/v2@${GO_LICENSES_VERSION}") ||
  die "cannot install go-licenses ${GO_LICENSES_VERSION}"

# One entry per package and license; @@@ lines are markers for the
# post-processing below and do not reach the output.
cat >"$WORK/notices.tmpl" <<'EOF'
{{ range . }}@@@ENTRY {{ .Name }} {{ .LicenseName }}
{{ .Name }} {{ .Version }}
License: {{ .LicenseName }}
{{ if ne .LicensePath "Unknown" }}
{{ .LicenseText }}
@@@NOTICE {{ .LicensePath }}{{ end }}
{{ end }}
EOF

# go-licenses runs `go list`: make sure it finds this same toolchain.
PATH="$(dirname "$GO"):$PATH"
export PATH

MODULE=$(GOFLAGS=-mod=readonly "$GO" list -m)
targets=""
ALL_PKGS=""
for spec in $TARGETS; do
  t=${spec%%:*}; goos=${t%-*}; goarch=${t#*-}; targets="$targets $t"
  PKGS=${NOTICES_PKGS:-${spec#*:}}; PKGS=${PKGS//,/ }
  ALL_PKGS="${ALL_PKGS:+$ALL_PKGS; }$t: $PKGS"
  # shellcheck disable=SC2086 # PKGS is a word list
  GOOS=$goos GOARCH=$goarch CGO_ENABLED=0 GOFLAGS=-mod=readonly \
    "$WORK/bin/go-licenses" report $PKGS \
    --ignore "$MODULE" \
    --template "$WORK/notices.tmpl" >"$WORK/$t.txt" 2>"$WORK/$t.log" ||
    { cat "$WORK/$t.log" >&2; die "go-licenses failed for $t"; }
  cat "$WORK/$t.log" >&2

  # Guard against a silently empty report: third-party modules in the
  # build graph must show up as entries.
  # shellcheck disable=SC2086
  deps=$(GOOS=$goos GOARCH=$goarch CGO_ENABLED=0 GOFLAGS=-mod=readonly "$GO" list -deps \
    -f '{{if .Module}}{{if not .Module.Main}}{{.Module.Path}}{{end}}{{end}}' $PKGS | sort -u) ||
    die "go list -deps failed for $t"
  if [ -n "$deps" ] && ! grep -q '^@@@ENTRY ' "$WORK/$t.txt"; then
    die "$t: third-party modules in the build ($(tr '\n' ' ' <<<"$deps")) but go-licenses reported none"
  fi
done

[ "$(modsum)" = "$before" ] || die "go.mod/go.sum changed while generating notices"

sep="================================================================================"
{
  echo "THIRD-PARTY SOFTWARE NOTICES"
  echo
  echo "This SteerMesh product includes the third-party software listed below."
  echo "Each component is licensed under the terms reproduced with it. These"
  echo "terms apply to that component only, not to the SteerMesh product."
  echo
  echo "$sep"
  echo "Go standard library and runtime $("$GO" env GOVERSION)"
  echo "License: BSD-3-Clause"
  echo
  cat "$("$GO" env GOROOT)/LICENSE"
  for t in $targets; do cat "$WORK/$t.txt"; done |
    awk -F'\t' -v sep="$sep" -v ovr="$OVERRIDES" -v sdir="$ROOT/scripts" '
      FILENAME == ovr {
        if ($0 !~ /^#/ && NF >= 4) { spdx[$1] = $2; text[$1] = sdir "/" $3; note[$1] = $4 }
        next
      }
      /^@@@ENTRY / {
        split($0, f, " "); k = f[2] " " f[3]; pkg = f[2]
        skip = (k in seen); seen[k] = 1
        if (!skip) { print ""; print sep }
        next
      }
      skip { next }
      /^@@@NOTICE / {
        # Apache-2.0 section 4(d): carry the NOTICE file next to the license file.
        dir = substr($0, 11); sub(/\/[^\/]*$/, "", dir)
        n = split("NOTICE NOTICE.txt NOTICE.md", names, " ")
        for (i = 1; i <= n; i++) {
          nf = dir "/" names[i]
          if ((getline l < nf) > 0) {
            print ""; print "NOTICE (" names[i] "):"; print ""; print l
            while ((getline l < nf) > 0) print l
            close(nf); break
          }
          close(nf)
        }
        next
      }
      /^License: Unknown$/ && (pkg in spdx) {
        print "License: " spdx[pkg]
        print "Note: this package ships no license file; its license is stated in " note[pkg] "."
        print ""
        got = 0
        while ((getline l < text[pkg]) > 0) { print l; got = 1 }
        close(text[pkg])
        if (!got) { print "License: Unknown (override text " text[pkg] " missing)" }
        next
      }
      { print }' "$OVERRIDES" -
} >"$WORK/out"

if grep -q '^License: Unknown' "$WORK/out"; then
  grep -B1 '^License: Unknown' "$WORK/out" >&2
  die "unidentified license(s) above: check the package, then add it to scripts/notices-overrides.tsv"
fi
mv "$WORK/out" "$OUT"

echo "notices: wrote $OUT ($(grep -c '^License: ' "$OUT") entries, packages: $ALL_PKGS)" >&2
grep '^License: ' "$OUT" | sort | uniq -c | sort -rn >&2
