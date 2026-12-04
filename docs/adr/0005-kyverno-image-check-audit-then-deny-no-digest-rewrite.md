# ADR 0005: Kyverno image check, audit first, no digest rewriting

Status: Accepted

## Context
Signatures were only checked in CI. Someone applying an unsigned image by hand would still get it running. I wanted the cluster to refuse unsigned images itself.

## Decision
Add `verify-signed-images` to `gitops-platform`, a Kyverno `ImageValidatingPolicy`:

- It only looks at images from `ghcr.io/dammytj/*`.
- It requires a keyless Cosign signature from `ci.yml` in this repo on `main`, checked against Rekor.
- I started with `validationActions: [Audit]`. A restarted dev pod with a signed image got a pass, and a pod with the old unsigned `sha-499407b` was allowed but reported as `no signatures found`. Then I switched to `[Deny]`. The same pod was then rejected, and a signed web pod still started.
- `mutateDigest` and `verifyDigest` are both set to `false`, and `failurePolicy` is `Ignore`.

## Consequences
- By default Kyverno rewrites the tag to a digest, and it did that on the Deployment as well as the pods. ArgoCD saw a difference from git and `demo-app-dev` stayed OutOfSync. Turning the rewrite off fixed it, but I had to trigger one sync by hand afterwards.
- Without digest pinning, a pod pulls by tag after the check, so a moved tag could slip through in theory. My tags are `sha-<commit>` and I never reuse them. Writing digests into the values files from CI would close the gap.
- `failurePolicy: Ignore` keeps a Kyverno or network problem from blocking the whole cluster, but the check can fail open.
- The policy only covers GHCR images. MySQL and other images are not checked.
