.PHONY: build test test-race coverage vet fmt web-build web-test check release-local verify notices

# Release staging directory for release-local / verify.
DIST ?= dist
# Raw-binary host written into manifest.json (empty: the script default,
# https://axon.steermesh.dev/axon/latest).
DIST_BASE_URL ?=
# SteerMesh family minisign public key (mesh's distSigningPubKey).
DIST_PUBKEY := RWTGgPOWtlyww8hrinMztqiibA13KE7uSqy2kakDP8XwDnBb6krNY9/c
PUBKEY ?=

VERSION := $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
LDFLAGS := -X main.version=$(VERSION)

build:
	mkdir -p bin
	go build -ldflags "$(LDFLAGS)" -o bin/mesh-axon ./cmd/mesh-axon
	go build -o bin/axon-relay ./cmd/axon-relay

test:
	go test ./...

test-race:
	go test -race ./...

coverage:
	go test -coverpkg=./internal/...,./pkg/... -coverprofile=coverage.out ./...
	@total="$$(go tool cover -func=coverage.out | awk '/^total:/ {gsub("%", "", $$3); print $$3}')"; \
		awk -v total="$$total" 'BEGIN { if (total + 0 < 90) exit 1 }'; \
		echo "Go coverage: $$total%"

vet:
	go vet ./...

fmt:
	gofmt -w $$(find cmd internal pkg -name '*.go' -type f)

web-build:
	cd web && npm ci && npm run build

web-test:
	cd web && npm test

check: fmt vet test-race coverage build web-test web-build

# Build an UNSIGNED release into DIST (no signing, no keys).
# Usage: make release-local VERSION=v0.2.0 [DIST=dist]
release-local:
	DIST_BASE_URL="$(DIST_BASE_URL)" ./scripts/release-local.sh "$(VERSION)" "$(DIST)"

# Verify SHA256SUMS, manifest and minisign signatures in DIST.
# Usage: make verify DIST=dist [PUBKEY=path/to/minisign.pub]
verify:
	DIST_BASE_URL="$(DIST_BASE_URL)" ./scripts/verify-release.sh "$(DIST)" "$(DIST_PUBKEY)" "$(PUBKEY)"

# Write THIRD_PARTY_NOTICES (licenses of bundled third-party Go code; gitignored).
notices:
	./scripts/notices.sh THIRD_PARTY_NOTICES
