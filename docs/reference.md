# Routes and query parameters

Every route ends in `.svg`, `.png` or `.json`, except where noted.

```sh
curl -s 'http://127.0.0.1:5335/badge/build-passing-green.svg?size=sm'
```

## Routes

| Route | Shows | Network |
| --- | --- | --- |
| `/badge/{label}-{message}-{color}` | Text you supply. `_` becomes a space | no |
| `/group/{badge}\|{badge}.svg` | Several static badges in one SVG. Encode the bar as `%7C` | no |
| `/memo/{key}` | A value stored with `PUT`, kept in memory until the server stops | no |
| `/npm/{package}` | Latest version | yes |
| `/npm/downloads/{package}` | Downloads. `period` defaults to `last-month` | yes |
| `/npm/license/{package}` | License | yes |
| `/github/{metric}/{owner}/{repo}` | `stars` `forks` `issues` `pulls` `release` `commits` `contributors` | yes |
| `/gitlab/{metric}/{owner}/{repo}` | `stars` `forks` `issues` `merge-requests` `pipeline` | yes |
| `/health` | `{"status":"ok"}`, with no file extension | no |

With `--offline`, the npm, GitHub and GitLab routes answer with a badge that says `offline`.
An unknown route or a path the server cannot parse still answers HTTP 200, with a badge that says `n/a` or `invalid`.
Request the `.json` form and compare it when that matters.

## Query parameters

| Name | Values | Default |
| --- | --- | --- |
| `variant` | `default` `secondary` `outline` `ghost` `destructive` `branded` | `default` |
| `size` | `xs` `sm` `default` `lg` (20, 28, 32 and 40 pixels high) | `default` |
| `mode` | `dark` `light` | `dark` |
| `theme` | `dark` `light` `high-contrast` | follows `mode` |
| `wcag` | `3` picks darker fills that pass an APCA contrast of 60 with white text | off |
| `color` `labelColor` `valueColor` `labelTextColor` | a name or a hex value | from the path |
| `label` | replaces the label | from the path |
| `logo` | an icon name | chosen from the route |
| `split` `statusDot` | `true` | off |
| `gradient` | a color | none |
| `height` `fontSize` `radius` `padX` `iconSize` `gap` `labelGap` | pixels | from `size` |

Two combinations draw badly today. `variant=outline&mode=light` gives white text on a white page.
`statusDot=true` lets the label overlap the message.

## Differences from shieldcn

Text uses SF Pro outlines, where shieldcn uses Inter, so widths differ by a few pixels.
Each letter is its own path, so files are larger.
`wcag=3` is an addition and does not exist in shieldcn.
