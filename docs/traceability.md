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
| Slow clients block everyone | Each has a thread and 5 seconds, and the 65th at once gets a 503 | `src/server/http.zig` | `requests` in `readme.yaml` |
| A slow or broken provider blocks everyone | It gets 5 seconds and 4 MB, then a pause | `src/providers/fetch.zig` | none, tried by hand |
| Stored memo values exhaust memory | The store takes 1000 keys | `src/db/memo.zig` | `a full store refuses new keys and still updates old ones` |
| A request forges an audit line | Bytes that are not plain text are printed as `\xNN` | `src/util/audit.zig` | none, tried by hand |

## Not covered

- The server has no TLS, no login and no rate limit. Put a proxy in front of it.
- Release images have no build provenance.
