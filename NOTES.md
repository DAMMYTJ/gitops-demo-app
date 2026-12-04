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

## Evidence

Screenshots are in `docs/evidence/`:

- `phase-1/`: CI green, tests passing
- `phase-2/`: multi-arch image, tags in GHCR
- `phase-3/`: web scan before (75 findings) and after (0), api scan after (0), the failed PR checks, and the failing scan log
- `phase-4/`: the run page with all jobs green and the two SBOM files listed as artifacts

## Known limits (being honest)

- The scan checks the image built on the runner (x86). `publish` rebuilds from the same Dockerfile for amd64 and arm64. It is the same input, but not literally the same image.
- `ignore-unfixed` means a vulnerability with no fix yet won't block the build. I'm fine with that for now, but it is a choice.
- It only scans at build time. A new CVE found next week in an image I already pushed won't be caught until the next run.
- Only the packages I list (and `opentelemetry-api`) are pinned. The rest of what pip installs can still change between runs. The proper fix is a fully locked requirements file, for example made with `pip-compile`.
- The SBOMs only exist as run artifacts, and GitHub deletes those after its retention period. They are not attached to the images yet and they are not signed.
- Only trivy-action is pinned to a SHA. The other actions (checkout, setup-python, docker/*) are still on version tags, and checkout v4 gives a Node 20 deprecation warning. I need to update and pin those.
- CI also runs when I only change docs or screenshots. I should add `paths-ignore`.

## Not done yet

- Signing images with Cosign (keyless)
- Policy checks on the Dockerfiles and Helm values with Conftest
- CI updating the image tag in `gitops-platform` automatically. For this one I want dev to update by itself, and staging and prod to only change through an approved PR.
- Optional: Kyverno `verifyImages` so the cluster only runs signed images
