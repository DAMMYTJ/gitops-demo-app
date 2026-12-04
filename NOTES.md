# Notes: gitops-demo-app CI pipeline

These are my notes on what I built in this repo so far, what went wrong along the way, and what is still missing. This is the CI half of my GitOps setup. The CD half (ArgoCD) lives in my `gitops-platform` repo.

## What the app is

A small demo app with two parts:

- `api/`: a FastAPI service with 5 pytest tests
- `web/`: a static page served by nginx

The app is not the point. It is just something real to build, test, scan and ship.

## Phase 1: test and build

Every push and every pull request runs two jobs in GitHub Actions:

1. `test` installs the dependencies and runs pytest.
2. `build` builds both Docker images. It only runs if `test` passes.

Workflow permissions are `contents: read` at the top. Jobs only get more if they need it.

## Phase 2: publish to GHCR

When something is pushed to `main`, a `publish` job builds both images for amd64 and arm64 and pushes them to GitHub Container Registry. I wanted arm64 because my MacBook is an M1 and my k3d cluster pulls these images.

- Tags look like `sha-<first 7 chars of the commit>`. I did not use `latest`, because with `latest` you can't tell what is actually running.
- The job logs in with the built-in `GITHUB_TOKEN`. Only this job has `packages: write`.
- It uses a matrix so api and web go through the same steps.

## Phase 3: Trivy scan

### What the first scan found

I scanned the images that were already published, with HIGH and CRITICAL only and unfixed issues ignored.

- **api**: 8 HIGH findings, from Python packages and the Debian base.
- **web**: 75 findings (72 HIGH, 3 CRITICAL). Most of it came from the base image. I was on alpine 3.21, which is out of support, so it was not getting patches anymore.

### How I fixed it

- api: upgraded the Python dependencies (`fastapi`, `uvicorn`, `cryptography`) and added `apt-get upgrade` in the Dockerfile.
- web: moved to `nginxinc/nginx-unprivileged:1.31.7-alpine` and added `apk upgrade`. I first tried the `1.30.7-alpine` tag, but it doesn't exist, so I used the mainline 1.31.7 version instead. It also runs as a normal user on port 8080.

Both images now scan with 0 findings.

One mistake I made along the way: I typed the `FROM` line in the terminal instead of editing `web/Dockerfile`, so the image was still building with the old version and my "clean" scan was meaningless. I caught it when the build log still said nginx 1.30.6. After that I rebuilt with `--no-cache` and checked the nginx version inside the image before trusting the result.

### The gate in CI

The scan now runs in the `build` job, after the images are built, using `aquasecurity/trivy-action`. It uses `--severity HIGH,CRITICAL`, `ignore-unfixed` and `exit-code 1`, so any finding fails the job. Because `publish` has `needs: build`, nothing gets pushed to GHCR if the scan fails.

**Why the action is pinned to a commit SHA:** in March 2026 most of the version tags of `trivy-action` were force-pushed to malicious code. Tags can be moved, commits can't. So I pinned it to the full commit of v0.36.0 and left the version in a comment. I checked the SHA myself with `git ls-remote` instead of copying it from a page.

### Proving the gate really fails

A scan that has never failed doesn't prove much. So I made a throwaway branch and pinned `cryptography==41.0.0` (an old version) and opened a PR:

- `build` failed at the api scan: 5 HIGH, including CVE-2023-38325 (fixed in 41.0.2).
- `publish` was skipped.
- `test` still passed, because the app works fine with the old version. Only the scan catches it.

Then I closed the PR without merging and deleted the branch. `main` still has `cryptography==50.0.2`.

## Phase 4: SBOM

The `build` job now makes an SBOM (software bill of materials) for each image after the scans pass. It uses Anchore's `sbom-action`, which runs Syft, and saves the result as a downloadable artifact on the run: `sbom-api.spdx.json` (320 KB) and `sbom-web.spdx.json` (132 KB). The format is SPDX JSON. Like the Trivy action, I pinned it to the commit of v0.24.4 and checked the SHA myself with `git ls-remote`.

Before putting it in CI I ran Syft on my Mac against the published web image to see what comes out. It found 71 packages, all from Alpine's package manager. I also downloaded the api SBOM from the run and opened it. It starts with `spdxVersion: SPDX-2.3` and says it was made by syft 1.57.2, so it is a real SBOM and not an empty file.

### The test failure that came with it

The first run after this change failed, and it was not because of the SBOM steps. All 5 api tests failed with `TypeError: get_logger() takes 1 positional argument but 3 were given`, from inside FastAPI's own telemetry code. Nothing in my repo had changed since the last green run.

The cause: FastAPI 0.165.0 needs `opentelemetry-api>=1.44.0` with no upper limit, and I had not pinned it. My Mac had 1.45.2 and worked. CI installed a newer release a few days later and it broke. I pinned `opentelemetry-api==1.45.2` in `api/requirements.txt` and the tests passed again.

This mattered beyond the tests, because the api Dockerfile installs the same `requirements.txt`. Any image built after the new release came out would have had the same problem. The lesson for me is that pinning only the packages I list is not enough, because the ones installed behind them can change too.

## Phase 5: signing the images with Cosign

After each image is pushed, the `publish` job signs it with Cosign. I used keyless signing, so there is no private key to store. GitHub gives the job a short-lived identity token (OIDC), Sigstore's Fulcio issues a certificate that lasts a few minutes, Cosign signs, and the event is written to the public Rekor log. The key is thrown away after that.

Details I made sure of:

- It signs the image **digest**, not the tag. A tag can be moved to a different image, a digest can't.
- It signs the multi-arch index, so one signature covers amd64 and arm64.
- `id-token: write` is only on the `publish` job. `test` and `build` don't have it.
- The Cosign installer action is pinned to the commit of v4.1.4, and it installs Cosign v3.1.6, the same version I have on my Mac.

### How I checked it

I verified both published images from my Mac. `cosign verify` was told to only accept a signature made by `ci.yml` in my repo, through GitHub's OIDC issuer. Both api and web passed.

Then I tried to make it fail, because a check that never fails doesn't prove much:

- An image I published before signing existed (`sha-499407b`) gives `no signatures found`.
- The signed api image checked against a made-up repo name fails, and the error shows who really signed it: `https://github.com/DAMMYTJ/gitops-demo-app/.github/workflows/ci.yml@refs/heads/main`.

## Phase 6: policy checks with Conftest

The scan finds problems inside an image. This phase checks how the image is built. The rules are in `policy/dockerfile.rego` (written in Rego) and Conftest checks my Dockerfiles against them. They check four things:

- every `FROM` needs a version tag or a digest, and it can't be `latest`
- the container must not end up running as root (there has to be a `USER`, and the last one can't be root)
- `COPY` instead of `ADD`
- no secret-looking names (`PASSWORD`, `TOKEN`, `SECRET` and so on) in `ENV`

My api and web Dockerfiles pass all of them (12 checks, 12 passed).

To make sure the rules can actually fail, I made `policy/testdata/bad.Dockerfile` on purpose. It uses `FROM python` with no tag, `ADD`, a fake `API_TOKEN` and no `USER`. Conftest reports 4 failures on it, one for each mistake. That file is only a test and it is never built.

In CI there is a new `policy` job that runs Conftest v0.71.1 from its official container, pinned by digest like my other tools. The `build` job now waits for both `test` and `policy`, so a bad Dockerfile stops the pipeline before anything is built.

## Phase 7: CI updates the image tag in gitops-platform

Until now CI built, scanned and signed images and then stopped. Nothing told the cluster. This phase connects the two repos. ArgoCD watches `gitops-platform`, so the link is the image tag in the Helm values there.

How I set it up:

- **Dev updates by itself.** After `publish` succeeds on `main`, a new `deploy-dev` job runs. It first runs `cosign verify` on both images (same identity check as phase 5) and stops if either is not signed by this workflow. Then it edits `apps/demo-app/values-dev.yaml` in `gitops-platform` (both image tags and the api version) and pushes a commit as `github-actions[bot]`. ArgoCD sees the commit and rolls dev out.
- **Staging and prod need a pull request.** A separate `promote` workflow is run by hand. I pick the environment and a tag like `sha-abbfe77`. It checks the tag format, verifies the signatures again, edits `values-staging.yaml` or `values-prod.yaml` on a new branch and opens a PR in `gitops-platform`. Nothing changes until I merge that PR.
- `GITHUB_TOKEN` can't write to another repo, so I made a fine-grained personal access token called `GITOPS_PAT`. It only covers `gitops-platform`, with Contents and Pull requests set to read and write, and it expires in 90 days. It is stored as a repo secret and I never put it in a file or a screenshot.
- Values from the run go through env vars in the scripts instead of being pasted into the shell with `${{ }}`. `deploy-dev` also has a concurrency group so two pushes can't race each other when committing to `gitops-platform`.

What I ran to prove it:

1. I pushed the workflows. All jobs went green, and `deploy-dev` verified both signatures and committed `demo-app dev: use images sha-abbfe77` to `gitops-platform`. That commit only touched `values-dev.yaml`.
2. ArgoCD synced dev. The `api` and `web` pods in the `dev` namespace now run `ghcr.io/dammytj/demo-api:sha-abbfe77` and `ghcr.io/dammytj/demo-web:sha-abbfe77`, and the site returns 200 from nginx 1.31.7. Dev used to run the local `1.0.0` images, so this is the first time it runs images from GHCR.
3. I ran `promote` for staging. It opened PR #1 in `gitops-platform` and waited for me. After I merged it, ArgoCD rolled staging out. The canary replaced the old api pod and `demo-app-staging` ended up Synced and Healthy. Prod was not touched at that point.
4. Later I promoted prod the same way: `promote` with `environment` prod and the tag `sha-cf5b376`, PR #2 in `gitops-platform` (it only changed the web image, the api image and the api version in `values-prod.yaml`, and left the replicas alone), then I merged it. The canary moved the 4 api pods over in about 1.5 minutes, and prod ended Synced and Healthy. Before this prod ran local images (`demo-api:1.1.0`). Now dev, staging and prod all run the same signed GHCR image.

## Phase 8: the cluster refuses unsigned images

So far only CI checked the signatures. If someone applied an unsigned image by hand, the cluster would run it. This phase makes Kyverno check as well. The policy is `policies/verify-signed-images.yaml` in `gitops-platform` (a Kyverno `ImageValidatingPolicy`), and ArgoCD applies it like my other policies.

What it does:

- It only looks at images from `ghcr.io/dammytj/*`. MySQL and the other images are not touched.
- It asks for a valid cosign signature made by `ci.yml` in `gitops-demo-app` on `main` (the Fulcio certificate identity), checked against Rekor. This is stricter than my CI check, which accepts any branch.

How I rolled it out:

1. I started in Audit mode, like I did with my first policies. A freshly restarted web pod (signed image) got a pass in the policy report. A pod using the old unsigned image `sha-499407b` was allowed but reported as a fail: `failed to verify cosign signatures: no signatures found`.
2. Then I changed it to Deny. Creating the pod with the unsigned image now fails with `admission webhook ... denied the request`, and a restarted web pod with a signed image still starts normally.

One problem on the way. After I switched to Deny, `demo-app-dev` stayed OutOfSync. By default Kyverno rewrites the image tag to a digest (`demo-web:sha-xxxx@sha256:...`), and it did that on the Deployment as well as the pods. ArgoCD saw a difference from git every time and could never get to Synced. I set `mutateDigest: false` and `verifyDigest: false` on the policy. The signature check still runs, but the tag is not rewritten. ArgoCD didn't re-apply by itself, so I triggered one sync by hand, and dev went back to Synced and Healthy.

## Evidence

Screenshots are in `docs/evidence/`:

- `phase-1/`: CI green, tests passing
- `phase-2/`: multi-arch image, tags in GHCR
- `phase-3/`: web scan before (75 findings) and after (0), api scan after (0), the failed PR checks, and the failing scan log
- `phase-4/`: the run page with all jobs green and the two SBOM files listed as artifacts
- `phase-5/`: `cosign verify` passing for api and web, failing for an unsigned image, and failing for the wrong identity
- `phase-6/`: Conftest passing on my real Dockerfiles and failing on the deliberately bad one
- `phase-7/`: the green run with `deploy-dev`, the bot commit in `gitops-platform`, dev pods running the GHCR images, the staging PR waiting for me to merge, staging healthy after the merge, the prod PR diff, and prod rolled out healthy
- `phase-8/`: all apps Synced and Healthy, the signed web pod running, and an unsigned image denied by Kyverno

## Known limits (being honest)

- The scan checks the image built on the runner (x86). `publish` rebuilds from the same Dockerfile for amd64 and arm64. It is the same input, but not literally the same image.
- `ignore-unfixed` means a vulnerability with no fix yet won't block the build. I'm fine with that for now, but it is a choice.
- It only scans at build time. A new CVE found next week in an image I already pushed won't be caught until the next run.
- Only the packages I list (and `opentelemetry-api`) are pinned. The rest of what pip installs can still change between runs. The proper fix is a fully locked requirements file, for example made with `pip-compile`.
- Signatures are checked in CI (`deploy-dev` and `promote`) and by the Kyverno policy in the cluster. The policy only covers `ghcr.io/dammytj/*`, which now includes everything the app runs in all three environments (MySQL is a separate image and isn't covered).
- The Kyverno check runs when a pod is created, using the tag. I turned off digest rewriting (it broke ArgoCD sync), so a tag could in theory be moved between the check and the image pull. My tags are `sha-<commit>` and are never reused, but CI writing digests into the values files would close the gap properly.
- The policy has `failurePolicy: Ignore`. If Kyverno can't reach GHCR or Rekor, pods are let through instead of blocked. I chose that so a Kyverno or network problem can't stop the whole cluster, but it means the check can fail open.
- Cosign v3 signs with the new bundle format. Kyverno handled it, but I only tested a pass and a fail on my own images, not edge cases like an expired certificate or an unreachable Rekor.
- The signature check in `deploy-dev` and `promote` looks up the image by tag, not by digest. In theory the tag could be moved between the check and the deploy. Using the digest would close that gap.
- `GITOPS_PAT` is a personal token that expires after 90 days and has to be renewed by hand. A GitHub App would be cleaner because it has short-lived tokens and isn't tied to my account.
- Dev, staging and prod all run images from GHCR now. The old local `demo-api:1.1.0` image that prod used is gone from the values files.
- My `cosign verify` check allows any branch of `ci.yml` (`@.*`). `publish` only runs on `main`, but a stricter check would ask for `@refs/heads/main`.
- Images I published before this change (like `sha-499407b`) are not signed.
- The policy checks only cover Dockerfiles. Rules for the Helm values and Kubernetes manifests belong in `gitops-platform` and are not written yet.
- The rules are simple text checks. For example the secret check only looks at the names in `ENV`, so a secret baked in some other way would not be caught.
- I proved the rules fail on my Mac. I have not yet made the CI `policy` job go red on purpose.
- The SBOMs only exist as run artifacts, and GitHub deletes those after its retention period. They are not attached to the images yet and they are not signed.
- Every action in both workflows is now pinned to a commit SHA, with the version in a comment. The pins don't update by themselves, so I have to bump them by hand (Dependabot could do it).
- CI skips changes that only touch `docs/**` or `*.md` files. A push like that won't build or deploy anything, which is what I want, but it also means those changes never get a CI run at all.

## Not done yet

- Lock the Python dependencies with a lockfile
