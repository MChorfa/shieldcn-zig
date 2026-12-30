# Routes and query parameters

Every route ends in `.svg`, `.png` or `.json`, except where noted.

```sh
curl -s 'http://127.0.0.1:5335/badge/build-passing-green.svg?size=sm'
```

## Routes

| Route | Shows | Network |
| --- | --- | --- |
| `/badge/{label}-{message}-{color}` | Text you supply. The label is optional. `_` is a space, `--` a hyphen, `__` an underscore | no |
| `/group/{badge}\|{badge}.svg` | Several static badges in one SVG. Encode the bar as `%7C` | no |
| `/memo/{key}` | A value stored with `PUT`, kept in memory until the server stops | no |
| `/npm/{package}` | Latest version | yes |
| `/npm/downloads/{package}` | Downloads. `period` defaults to `last-month` | yes |
| `/npm/license/{package}` | License | yes |
| `/github/{metric}/{owner}/{repo}` | `stars` `forks` `issues` `pulls` `release` `commits` `contributors` | yes |
| `/gitlab/{metric}/{owner}/{repo}` | `stars` `forks` `issues` `merge-requests` `pipeline` | yes |
| `/health` | `{"status":"ok"}`, with no file extension | no |

Text may use any Western European character. The server draws one it lacks as `?`.
When a provider fails or takes over 5 seconds, its badge says `unavailable`.
`contributors` and `merge-requests` show `100+` from 100 up. `merge-requests` counts the open ones.

With `--offline`, the npm, GitHub and GitLab routes answer with a badge that says `offline`.
An unknown route or a path the server cannot parse still answers HTTP 200, with a badge that says `n/a`, `invalid` or `format`.
A group in another format than SVG answers HTTP 400.
Request the `.json` form and compare it when that matters.

## Query parameters

| Name | Values | Default |
| --- | --- | --- |
| `variant` | `default` `secondary` `outline` `ghost` `destructive` `branded` | `default` |
| `size` | `xs` `sm` `default` `lg` (20, 28, 32 and 40 pixels high) | `default` |
| `mode` | `dark` `light` | `dark` |
| `theme` | `dark` `light` `high-contrast` | follows `mode` |
| `wcag` | `3` picks a darker shade for each named color, with an APCA contrast of 60 against white text. Hex colors stay as they are | off |
| `color` | the badge: a name or a hex value | from the path |
| `labelColor` | the label half. Implies `split` | none |
| `valueColor` `labelTextColor` | the message text and the label text | whichever of black or white reads better |
| `label` | replaces the label | from the path |
| `font` | `inter` `geist` `geist-mono` | `inter` |
| `logo` `logoColor` | an icon name and its color. Icons with their own colors keep them | chosen from the route |
| `split` `statusDot` | `true` | off |
| `height` `fontSize` `radius` `padX` `iconSize` `gap` `labelGap` | pixels, 256 at most, or 128 for `fontSize` and `radius` | from `size` |

A color that is neither a known name nor hex digits is ignored.

`gradient=ff6b6b,4ecdc4,135` paints the whole badge with 2 to 8 colors and an optional angle from 0 to 360, 90 if left out.
A last part of one to three digits is the angle, so write black as `000000`.
If any part is invalid, there is no gradient. Group badges ignore it.

Drawn text ends in `…` after 256 characters. JSON has all of it.
An accent may be part of the letter or a separate mark after it. Both are drawn the same.
A logo's own gradients are drawn as one averaged color, and its masks, clips and filters are left out.
`outline` and `ghost` have no fill, so pick the `mode` that matches the page.

## Tokens

The server reads `GITHUB_TOKEN` and `GITLAB_TOKEN` when it starts. Separate several with commas.
Successful provider answers are cached in memory for up to an hour.

## Differences from shieldcn

Each letter is its own path, so files are larger.
`wcag=3` is an addition and does not exist in shieldcn.
