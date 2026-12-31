# What protects what

Each row names the code and the test. Run them all:

```sh
zig build test --system zig-pkg -Doptimize=ReleaseSafe --summary all
```

| Risk | What the server does | Code | Test |
| --- | --- | --- | --- |
| A URL puts markup into an SVG | Colors must be a known name or hex digits | `src/render/colors.zig` | `resolve accepts names and hex, and nothing else` |
| A gradient in a URL puts markup into an SVG | It is parsed into numbers, and only those are written | `src/server/params.zig` | `a gradient with any invalid part is no gradient` |
| A request makes it call another host | Exact host list, https only | `src/net/egress.zig` | `isAllowedHost matches the host, not the text` |
| A path changes which API is called | Owner, repository and tag must be plain names | `src/net/egress.zig` | `isPlainName rejects path tricks` |
| A redirect leaks a token | The token goes to the first host only | `src/providers/fetch.zig` | `a credential does not follow a 301, 302, 307 or 308` |
| A huge size exhausts memory | Sizes are capped, and PNGs over 1 million pixels are refused | `src/server/params.zig`, `src/render/png.zig` | `sizes are bounded` |
| Long text exhausts memory | Drawn text stops at 256 characters, and a shape costs only the pixels it touches | `src/server/badge.zig`, `src/render/coverage.zig` | `long text is cut between characters, and only when drawn`, `a shape costs the pixels it touches, not the whole surface` |
| Slow clients block everyone | Each has a thread and 5 seconds, and the 65th at once gets a 503 | `src/server/http.zig`, `src/server/socket.zig` | `requests` in `readme.yaml` |
| A request in several packets is cut short | It is read until the announced body is complete, up to 4 KB | `src/server/socket.zig` | `a request split over several packets is read whole` |
| A silent or slow provider blocks everyone | It gets 5 seconds, then a pause | `src/providers/fetch.zig` | `a provider that never answers is cut off at the deadline`, `a body that trickles in is cut off at the deadline` |
| A provider sends too much | An answer over 4 MB is refused, also after decompression | `src/providers/fetch.zig` | `a body over 4 MB is refused`, `a small gzip answer that expands past the limit is refused` |
| Half an answer is shown and cached | A connection that ends too early is an error, and so is an answer that does not say where it ends | `src/providers/fetch.zig` | `a body with neither a length nor chunks is refused`, `a connection dropped in the middle of the body is an error`, `the badge route shows unavailable when the fetch fails` |
| A provider's answer has an unexpected shape | It is read through checks, and the badge says `unavailable` | `src/providers/json.zig` | `an npm answer of the wrong shape is no badge` |
| Many failures at once upset the pause | They count as one, and the pause grows from 15 seconds to 5 minutes | `src/cache/backoff.zig` | `failures that arrive during a pause count once` |
| Stored memo values exhaust memory | The store takes 1000 keys | `src/db/memo.zig` | `a full store refuses new keys and still updates old ones` |
| A request forges an audit line | Bytes that are not plain text are printed as `\xNN` | `src/util/audit.zig` | `the printed line escapes control characters and bytes above 0x7E` |

## Check a release

This asks GitHub whether the release workflow in this repository built the image:

```sh
gh attestation verify oci://ghcr.io/mchorfa/shieldcn-zig:v0.2.0-rc.1 \
  --repo MChorfa/shieldcn-zig \
  --signer-workflow MChorfa/shieldcn-zig/.github/workflows/build-attest.yaml
```

The image also has a cosign signature. Cosign 2.5.3 does not find it.

## Not covered

- The server has no TLS, no login and no rate limit. Put a proxy in front of it.
- The limit of 64 connections, the 5 seconds a client gets and the limit of 1 million pixels have no automated test.
- The host list applies to the first address. A redirect without a token may lead to any host.
- The provider tests use plain HTTP on 127.0.0.1, so they do not cover TLS.
- Only the test release `v0.2.0-rc.1` has build provenance. The releases before it have none.
- The published image is not started. CI starts an image built from the same source.
- The packages in `v0.2.0-rc.1` are numbered `0.1.0`. A release since then needs a tag that matches the package version.
- Release signatures use P-256, under a [time-limited exception](signing-exception.md).
