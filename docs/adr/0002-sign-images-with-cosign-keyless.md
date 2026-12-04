# ADR 0002: Sign images with Cosign keyless

Status: Accepted

## Context
I wanted a way to prove that an image in GHCR was built by my pipeline, and to stop anything else from being deployed. A normal signing key would have to be stored somewhere, protected and rotated.

## Decision
Sign with Cosign in keyless mode from the `publish` job. GitHub gives the job a short-lived identity token (OIDC), Sigstore's Fulcio issues a certificate that lasts a few minutes, Cosign signs, and the event goes into the public Rekor log. There is no private key to keep.

- It signs the image digest, not the tag, because a tag can be moved and a digest can't.
- It signs the multi-arch index, so one signature covers amd64 and arm64.
- `id-token: write` is only on the `publish` job.
- When I verify, I don't accept just any signature. I require the identity `https://github.com/DAMMYTJ/gitops-demo-app/.github/workflows/ci.yml@refs/heads/main` from the GitHub OIDC issuer.

## Consequences
- No key to leak or rotate.
- Signing and verifying depend on Sigstore (Fulcio and Rekor) being reachable.
- A check that never fails proves nothing, so I tested it: an old unsigned image gives `no signatures found`, and the signed image checked against a made-up repo name fails and prints the real signer.
- Images published before this change are not signed and will not pass.
- My manual `cosign verify` notes in `NOTES.md` use a looser branch match. The deploy jobs and the Kyverno policy require exactly `refs/heads/main`.
