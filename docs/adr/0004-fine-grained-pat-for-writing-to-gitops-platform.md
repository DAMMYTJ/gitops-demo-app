# ADR 0004: Fine-grained token to write to gitops-platform

Status: Accepted

## Context
`deploy-dev` and `promote` have to push a commit and open a PR in a different repo. The built-in `GITHUB_TOKEN` only works in the repo the workflow runs in.

## Decision
Use a fine-grained personal access token called `GITOPS_PAT`:

- only `gitops-platform`
- Contents: read and write, Pull requests: read and write
- expires after 90 days
- stored as a repo secret, never in a file, in a log or in a screenshot

## Consequences
- If it leaks, the damage is limited to that one repo.
- It has to be renewed every 90 days, and the workflows fail until it is.
- It is tied to my own account.
- A GitHub App would be cleaner: short-lived tokens and no personal account behind it. I did not use one because creating and installing an App and storing its key is more setup than this lab needs. If this were a team repo, I would switch.
- Repo secrets are not passed to workflows triggered by pull requests from forks.
