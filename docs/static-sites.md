# Static sites (like Cloudflare Pages)

One nginx container per site behind Traefik, with releases and rollback. Plain HTML or any project whose build writes
static files (Vite, Astro, SvelteKit static, Next export, Hugo ...).

```bash
bin/platform new-app mysite static      # or: new-app mysite pages
bin/platform init
bin/platform up mysite                  # first time: deploys, then starts  -> https://mysite.mysite.test
# edit htdocs/mysite, then publish:
bin/platform deploy mysite
bin/platform deployments mysite         # list releases (* = active)
bin/platform rollback mysite            # previous release (or: rollback mysite 20261230-150000-123)
```

`new-app` creates `stacks/apps/mysite/` and, if `htdocs/mysite` is empty, a starter `index.html` and `404.html`.
Domain / Let's Encrypt and IP:port work like every other app ([production.md](production.md)).

**Changes in `htdocs/` are not live until you run `platform deploy`.**

## What `deploy` does
1. If `htdocs/<app>/package.json` has a `build` script: builds it in the [node builder](node-builder.md) (`--no-build` skips this).
2. Picks the folder to publish: `PAGES_OUTPUT` from the stack `.env`; else, for a built project, the first of
   `dist`, `build`, `out`, `_site`, `.output/public` that has an `index.html`; else `htdocs/<app>` itself.
3. Copies it to `data/pages/<app>/releases/<id>/site`. Never published: dotfiles (`.env`, `.git` ...; `.well-known` is kept),
   `node_modules`, `app.env`, `_headers`, `_redirects`. **Everything else in that folder is public.**
4. Generates the nginx config from `_redirects` / `_headers`, tests it, activates it and reloads nginx.
   A failed build or config test leaves the previous release online.

The newest 5 releases are kept (`PAGES_KEEP`). `--dir PATH` publishes from another folder:
`bin/platform deploy mysite --dir ~/work/mysite`.

Hugo or another generator without `package.json`: build it yourself, then set `PAGES_OUTPUT=public`.
Build variables (e.g. `VITE_API_URL`) go in the project's `.env.production` (read by Vite, never published).

## Behaviour
| Request | Result |
|---|---|
| `/about` | `about.html` |
| `/about.html`, `/about/` | 308 to `/about` |
| `/docs` | 308 to `/docs/`, serves `docs/index.html` |
| unknown path, site has `404.html` | that page, status 404 |
| unknown path, no `404.html` | `index.html` (single-page app) |

Default headers: `Cache-Control: public, max-age=0, must-revalidate` (with ETag), `X-Content-Type-Options: nosniff`,
`Referrer-Policy: strict-origin-when-cross-origin`.

## `_redirects` and `_headers`
Put them in the published folder (Vite: `public/_redirects`).

```text
# _redirects:  from  to  [301|302|303|307|308|200]      default 302; first match wins
/old            /new                 301
/blog/*         /news/:splat
/u/:user        /profile/:user
/app/*          /app/index.html      200
```

```text
# _headers
/*
  X-Frame-Options: DENY
/assets/*
  Cache-Control: public, max-age=31536000, immutable
  ! X-Frame-Options
```

## Differences from Cloudflare Pages
- Lines `deploy` cannot translate are skipped with a warning.
- Rules are matched against the path as sent by the browser (percent-encoded), without the query string.
- Redirect sources are paths only (no domain-level rules). `200` rewrites to a file of the same site, not to another server.
- Two `_headers` rules setting the same header: the later one wins (Cloudflare joins the values).
- One `404.html` at the top level (no per-folder 404 pages).
- No Functions / Workers, no preview deployments, no build on `git push`. For an API use a Go, Rust or PHP app.

## Portainer
`deploy` and `rollback` are command-line only. To manage the container in Portainer, deploy once from the CLI first,
otherwise Docker creates `data/pages/<app>` as root.
