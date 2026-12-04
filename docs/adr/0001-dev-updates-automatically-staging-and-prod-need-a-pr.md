# ADR 0001: Dev updates by itself, staging and prod need a PR

Status: Accepted

## Context
CI and ArgoCD are two separate halves. The link between them is the image tag in the Helm values files in `gitops-platform`. Once CI can change those files, I had to decide which environments it may change on its own.

## Decision
- `deploy-dev` runs after `publish` on every push to `main`. It checks that both images are signed by this workflow, then commits the new tag to `values-dev.yaml` as `github-actions[bot]`.
- Staging and prod are only changed by the `promote` workflow, which I run by hand. It checks the tag format and the signatures, edits `values-staging.yaml` or `values-prod.yaml` on a new branch and opens a PR in `gitops-platform`. Nothing changes until I merge it.

## Consequences
- Dev always runs the latest build from `main`, with no manual step.
- Every change to staging and prod is a PR with a diff and a merge I did myself. Merging is the approval.
- I'm the only person on the repo, so the PR is a deliberate pause and not a second pair of eyes. With a team I would add required reviews.
- I ran this for all three environments. The staging and prod canary rollouts went through ArgoCD and Argo Rollouts with no manual steps after the merge.
- The bot commits directly to `main` in `gitops-platform` for dev, so a bad build reaches dev without anyone approving it. That is fine for dev.
