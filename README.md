# gitops-demo-app

A small three-tier app (web, FastAPI, MySQL) and the CI pipeline that tests, scans, signs and ships it. The pipeline ends by updating image tags in my other repo, [gitops-platform](https://github.com/DAMMYTJ/gitops-platform), where ArgoCD deploys them to dev, staging and prod on a local k3d cluster.

The app is not the point. It is something real to build, test, scan and ship.

## What it demonstrates

- **Checks before anything is built:** pytest on the API, and Conftest (OPA/Rego) rules that check the Dockerfiles (pinned tags, non-root user, no `ADD`, no secret-looking `ENV`).
- **Vulnerability gate:** Trivy fails the build on any fixable HIGH or CRITICAL finding, so nothing gets published. I proved it fails by pinning a vulnerable dependency on a throwaway branch.
- **SBOMs:** an SPDX file for each image, kept as run artifacts.
- **Multi-arch images on GHCR:** amd64 and arm64, tagged `sha-<commit>`, never `latest`.
- **Keyless signing with Cosign:** no private key to store. The signature is tied to this workflow on `main` and logged in Rekor.
- **Signatures checked again before every deploy,** and the cluster refuses unsigned images (Kyverno, in gitops-platform).
- **Dev updates by itself, staging and prod only through a PR.**
- **Every GitHub Action pinned to a commit SHA.**

## The pipeline

```mermaid
flowchart LR
  push(["push or pull request"]) --> test["test: pytest"]
  push --> policy["policy: Conftest on Dockerfiles"]
  test --> build["build: Trivy scan and SBOM"]
  policy --> build
  build -->|main only| publish["publish: multi-arch push to GHCR, Cosign sign"]
  publish --> dev["deploy-dev: verify signatures, commit new tag to gitops-platform"]
  dev --> argo1["ArgoCD syncs dev"]
  manual(["promote workflow, run by hand"]) --> verify["verify signatures"]
  verify --> pr["PR in gitops-platform"]
  pr -->|I merge| argo2["ArgoCD syncs staging or prod"]
  argo1 --> kyverno["Kyverno checks the signature when the pod starts"]
  argo2 --> kyverno
```

Pull requests run `test`, `policy` and `build` only. `publish` and `deploy-dev` run on `main`.

## Try it yourself

Run the API tests:

```
cd api
pip install -r requirements.txt -r requirements-dev.txt
python -m pytest
```

Check the Dockerfiles against the policy:

```
conftest test --parser dockerfile --policy policy api/Dockerfile web/Dockerfile
```

Verify a published image was signed by this repo's workflow (the images are public):

```
cosign verify ghcr.io/dammytj/demo-api:sha-cf5b376 \
  --certificate-identity https://github.com/DAMMYTJ/gitops-demo-app/.github/workflows/ci.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

An older image from before signing (`sha-499407b`) fails with `no signatures found`.

## What is in the repo

| Path | What it is |
|---|---|
| `api/` | FastAPI service with 5 pytest tests |
| `web/` | Static page served by nginx |
| `policy/` | Rego rules for the Dockerfiles, and a deliberately bad Dockerfile used to prove they fail |
| `.github/workflows/ci.yml` | The pipeline |
| `.github/workflows/promote.yml` | Manual workflow that opens a PR to move staging or prod to a new image |
| `docs/adr/` | Why I made the main decisions |
| `docs/evidence/` | Screenshots from each phase |
| `NOTES.md` | What I built phase by phase, what went wrong, and the known limits |

## Known limits

The full list is in [NOTES.md](NOTES.md). The main ones:

- Trivy scans the x86 image from the `build` job. The published multi-arch image comes from the same Dockerfile but is not literally the same build.
- Unfixed vulnerabilities do not fail the scan (`ignore-unfixed`), and the scan only runs at build time.
- Python dependencies are not fully locked yet. A lockfile is the proper fix.
- `GITOPS_PAT` expires after 90 days and has to be renewed by hand.
- The Kyverno policy uses `failurePolicy: Ignore`, so it can fail open if Kyverno cannot reach GHCR or Rekor.
- SBOMs are run artifacts only. They are not attached to the images or signed.

## Decisions

- [0001 Dev updates by itself, staging and prod need a PR](docs/adr/0001-dev-updates-automatically-staging-and-prod-need-a-pr.md)
- [0002 Sign images with Cosign keyless](docs/adr/0002-sign-images-with-cosign-keyless.md)
- [0003 Pin GitHub Actions to commit SHAs](docs/adr/0003-pin-actions-to-commit-shas.md)
- [0004 Fine-grained token to write to gitops-platform](docs/adr/0004-fine-grained-pat-for-writing-to-gitops-platform.md)
- [0005 Kyverno image check: audit first, no digest rewriting](docs/adr/0005-kyverno-image-check-audit-then-deny-no-digest-rewrite.md)
