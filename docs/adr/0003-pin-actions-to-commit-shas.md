# ADR 0003: Pin GitHub Actions to commit SHAs

Status: Accepted

## Context
In March 2026 most of the version tags of `aquasecurity/trivy-action` were force-pushed to malicious code that stole credentials from the CI runner. Pipelines that referenced the action by version tag ran that code. My pipeline has a job with `packages: write` and another that can push to `gitops-platform`, so a hijacked action would have been serious.

## Decision
Every action in both workflows is pinned to a full commit SHA, with the version in a comment. I take each SHA from `git ls-remote --tags` on the real repo, not from a web page. For annotated tags I use the commit the tag points to (the `^{}` line). I also pinned the Conftest container by digest.

## Consequences
- A moved tag can no longer change what my pipeline runs.
- Updates are manual. I have to look up the new SHA myself when I bump a version. Dependabot could do that for me later.
- The version comment next to each SHA is only a label. I trust the SHA.
