# What protects what

Each row names the code and the test. Run them all:

```sh
zig build test --system zig-pkg -Doptimize=ReleaseSafe --summary all
```

| Risk | What the server does | Code | Test |
| --- | --- | --- | --- |
| A URL puts markup into an SVG | Colors must be a known name or hex digits | `src/render/colors.zig` | `resolve accepts names and hex, and nothing else` |
| A request makes it call another host | Exact host list, https only | `src/net/egress.zig` | `isAllowedHost matches the host, not the text` |
| A path changes which API is called | Owner, repository and tag must be plain names | `src/net/egress.zig` | `isPlainName rejects path tricks` |
| A redirect leaks a token | Requests with a token follow no redirect | `src/providers/fetch.zig` | none, tried by hand |
| A huge size exhausts memory | Sizes are capped, and PNGs over 1 million pixels are refused | `src/server/params.zig`, `src/render/png.zig` | `sizes are bounded` |
| A silent client blocks everyone | It is dropped after 5 seconds | `src/server/http.zig` | none, tried by hand |
| The audit log records the wrong request | It copies the strings it prints | `src/util/audit.zig` | `storePending outlives the caller's buffer` |

## Not covered

- The server has no TLS, no login and no rate limit. Put a proxy in front of it.
- A provider that never answers blocks every other request.
- Release images have no build provenance.
