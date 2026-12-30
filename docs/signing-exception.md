# Signing exception: P-256

The owner's rules do not allow 256-bit elliptic curves. Release signatures use one, ECDSA P-256. That is accepted until 2027-03-30.

| | |
| --- | --- |
| What is allowed | ECDSA P-256 in the public Sigstore service, for release signatures only |
| Where | `actions/attest` in `.github/workflows/build-attest.yaml`, and `cosign sign` in `ci/scripts/sign.sh` |
| Why | Both use a one-time P-256 key, and the public log signs its entries with P-256. The workflow has no setting that avoids this. |
| What limits the risk | Each key signs once and is thrown away. The certificate is short-lived, and the log records when it was used. Nothing secret is encrypted with it. |
| What stays at risk | Someone who can break P-256 could forge a signature that looks like ours. |
| Accepted by | The repository owner, by merging the pull request that adds this file |

## Not allowed by this exception

- Ed25519. Sigstore's newer log, `log2025-1.rekor.sigstore.dev`, signs with it. It is opt-in today.
- P-256 for anything else this project signs.
- The TLS client in Zig's standard library, which also offers these curves to GitHub, GitLab and npm. That is still open.

## When to look again

Decide again on 2027-03-30, or earlier if one of these happens:

- Sigstore offers a post-quantum or P-384 path from end to end.
- Sigstore makes the Ed25519 log the default.
- `actions/attest` or cosign is updated here.

If nobody renews it, remove both signing steps before the next release.
