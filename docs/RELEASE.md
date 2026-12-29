# Releasing Axon

Axon ships like the other SteerMesh mates (reflex, pulse, synapse): a signed
manifest and raw binaries on `https://axon.steermesh.dev/axon/latest/`, plus a
GitHub release as the versioned store and fallback. Everything is done by
`.github/workflows/release.yml` when an owner pushes an annotated `v*` tag.

## What gets published

| Where | Files |
|-------|-------|
| `https://axon.steermesh.dev/axon/latest/` (Firebase Hosting, project `steermesh`, site `steermesh-axon`, target `axon`) | `manifest.json`, `manifest.json.minisig`, `SHA256SUMS`, `SHA256SUMS.minisig`, `mesh-axon-<os>-<arch>` + `.sha256` for darwin/linux x amd64/arm64, `LICENSE`, `NOTICE`, `THIRD_PARTY_NOTICES` |
| GitHub release `vX.Y.Z` | the above, plus `mesh-axon_vX.Y.Z_<os>_<arch>.tar.gz` (mesh-axon, axon-relay, LICENSE, NOTICE, THIRD_PARTY_NOTICES, README.md) and raw `axon-relay-<os>-<arch>` + `.sha256` (also `axon-relay-windows-amd64.exe`) |

`mesh mates install axon` (mesh `internal/ops/axon_install.go`) fetches
`https://axon.steermesh.dev/axon/latest/manifest.json`, verifies
`manifest.json.minisig` with the SteerMesh family key
(`RWTGgPOWtlyww8hrinMztqiibA13KE7uSqy2kakDP8XwDnBb6krNY9/c`), then downloads
`platforms["<goos>-<goarch>"].url` and checks its `sha256`. If the host is
unreachable it falls back to `gh release download --repo SteerMesh/axon
--pattern mesh-axon-<goos>-<goarch> --pattern mesh-axon-<goos>-<goarch>.sha256`
from the latest GitHub release. Pre-release tags (`-rc.N`, `-beta.N`,
`-alpha.N`) are published as GitHub pre-releases only, never deployed.

THIRD_PARTY_NOTICES covers the Go packages compiled into `mesh-axon` and
`axon-relay` (pinned `go-licenses` v2.0.1, `-mod=readonly`, plus the Go
standard library). The web PWA is not part of the release artifacts.

## One-time owner setup

Prerequisites: `firebase` and `gcloud` authenticated as an owner of project
`steermesh`, `gh` with admin on `SteerMesh/axon`. The family WIF pool
(`github`), publisher service account (`dist-publisher`) and minisign key
already exist (mesh `docs/guides/DISTRIBUTION_SETUP.md`); axon is added to
them. reflex `docs/RELEASING.md` section 1 has the full, copy-pasteable
versions of steps 2 and 3 (replace `reflex` with `axon`).

1. **Firebase site and domain.**
   `firebase hosting:sites:create steermesh-axon --project steermesh`, then in
   the Firebase console (Hosting, site `steermesh-axon`) add the custom domain
   `axon.steermesh.dev` and create the DNS records it shows where
   `steermesh.dev` is managed. Once the domain shows as connected and serves
   TLS, `gh variable set AXON_DOMAIN_LIVE --repo SteerMesh/axon --body true`
   so the post-deploy check requires the custom domain (until then it accepts
   `steermesh-axon.web.app` and warns).
2. **Workload Identity Federation.** Let the repository impersonate the
   publisher service account:
   ```sh
   gcloud iam service-accounts add-iam-policy-binding \
     dist-publisher@steermesh.iam.gserviceaccount.com --project=steermesh \
     --role=roles/iam.workloadIdentityUser \
     --member="principalSet://iam.googleapis.com/projects/290859049147/locations/global/workloadIdentityPools/github/attribute.repository/SteerMesh/axon"
   ```
   and add `axon` to the `github` provider's attribute condition
   (`^SteerMesh/(...|axon)/\.github/workflows/release\.yml@refs/tags/v.*`; use
   the read-modify-confirm helper from reflex `docs/RELEASING.md` 1b, never
   retype the condition). The service account needs Firebase Hosting admin on
   `steermesh` (already granted for the family).
3. **`release` environment, restricted to `v*` tags, with the signing key
   as an environment secret and the WIF identifiers as variables** (as reflex
   `docs/RELEASING.md` 1c and 1e, with `SteerMesh/axon`). The workflow reads
   `secrets.MINISIGN_SECRET_KEY`, `vars.WIF_PROVIDER` and `vars.WIF_SA`:
   ```sh
   gh secret set MINISIGN_SECRET_KEY --repo SteerMesh/axon --env release < /path/to/family-minisign.key
   gh variable set WIF_PROVIDER --repo SteerMesh/axon \
     --body "projects/290859049147/locations/global/workloadIdentityPools/github/providers/github"
   gh variable set WIF_SA --repo SteerMesh/axon \
     --body "dist-publisher@steermesh.iam.gserviceaccount.com"
   ```
   (`--env release` on the two variables is optional.) Never store the key as
   a repository secret (`gh secret set` without `--env`); it must be the
   passwordless family key (`minisign -G -W`).
4. **Tag ruleset (required):** only admins may create, move or delete `v*`
   tags, as reflex `docs/RELEASING.md` 1d with `SteerMesh/axon`.
5. **Protect the default branch (required):** a branch ruleset on `bootstrap`
   (pull request required, no force push or deletion), as reflex
   `docs/RELEASING.md` 1f with `main` replaced by `bootstrap`. It is the trust
   root: the scripts that run next to the signing key come from it. The
   workflow's tag and branch guards are mistake catchers, not the security
   boundary.
6. **Tag.** On the default branch:
   ```sh
   git tag -a v0.2.0 -m "mesh-axon v0.2.0" && git push origin v0.2.0
   ```
   The workflow refuses lightweight tags, tags not on the default branch and
   versions older than the published latest.

## Local dry run (no keys)

```sh
make release-local VERSION=v0.0.0-rc.0 DIST=/tmp/axon-dist   # needs a clean tree
VERIFY_UNSIGNED=1 scripts/verify-release.sh /tmp/axon-dist ""
```

This builds the tarballs, raw binaries, sidecars, `SHA256SUMS` and an
unsigned `manifest.json`, and checks their layout. Signing and deploy only
happen in the workflow.
