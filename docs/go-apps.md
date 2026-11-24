# Go apps (Go backend + Svelte/Vite SPA)

One container per app. The Go binary serves the API and, depending on `SPA_MODE`, the single-page app.
A working reference server, Dockerfile and frontend notes are in `stacks/apps/_templates/go/example/`.

```bash
bin/platform new-app myapp go            # stack + .env examples (nothing PHP-specific)
# put the code in htdocs/myapp: backend/  frontend/  Dockerfile   (copy from the example)
bin/platform init
bin/platform build-app myapp             # htdocs/myapp/Dockerfile -> local/myapp:latest
bin/platform up myapp
```

## Where the SPA lives: `SPA_MODE`

| Mode | SPA served by | Use when | Frontend update |
|---|---|---|---|
| `embedded` (default) | the Go binary (`go:embed`) | simplest, one image, one deploy | rebuild the image |
| `dir` | the Go binary, files from `data/spa/<app>/` | frontend changes more often than the backend | copy `dist/` to `data/spa/<app>/`, no restart |
| `external` | CDN / web hosting (Netlify, Cloudflare Pages, S3+CloudFront, any nginx) | edge caching, separate frontend team, free static hosting | upload `dist/` to the host |
| `none` | nobody (API only) | pure API / mobile clients | - |

Set it in the stack `.env` (`stacks/apps/myapp/.env`). The mode only changes what the container does; Traefik routing
is the same in all modes.

### External SPA (CDN / web hosting)

1. **API hostname.** The platform host serves the API only, so give it its own name, e.g. `APP_HOST_PROD=api.yourdomain.com`
   (Let's Encrypt as usual). The SPA gets `app.yourdomain.com` (or the hosting provider's domain) at the CDN.
2. **Stack `.env`:**
   ```
   SPA_MODE=external
   SPA_URL=https://app.yourdomain.com          # optional: "/" on the API host redirects here
   CORS_ALLOWED_ORIGINS=https://app.yourdomain.com,*.pages.dev
   ```
3. **Build the frontend with the API address** and upload `dist/`:
   ```bash
   VITE_API_URL=https://api.yourdomain.com npm run build      # in the frontend code: import.meta.env.VITE_API_URL
   ```
   Or build once and read the address at runtime from a `public/config.json` (`{"apiUrl": "..."}`) that the SPA fetches
   at start; then the same build works for staging and production.
4. **History-mode fallback on the host:** unknown paths must return `index.html` (status 200).
   Netlify `_redirects`: `/* /index.html 200`; Cloudflare Pages does it automatically for SPAs;
   nginx `try_files $uri /index.html;`; CloudFront: custom error response 403/404 -> `/index.html`.
5. **Caching:** `assets/*` (content-hashed by Vite) `immutable, max-age=31536000`; `index.html` `no-cache`.

#### Cookies and CORS
- **Same site** (`app.example.com` + `api.example.com`): `COOKIE_SAMESITE=Lax` (default) works, optionally
  `COOKIE_DOMAIN=.example.com`. The frontend calls the API with `fetch(url, { credentials: 'include' })`.
- **Different sites** (`xyz.pages.dev` + `api.example.com`): cookies need `COOKIE_SAMESITE=None` (and `COOKIE_SECURE=true`),
  and browsers increasingly block such third-party cookies. Prefer a custom domain for the SPA on the same site,
  or token auth (`Authorization: Bearer ...`, which needs no cookie).
- `CORS_ALLOWED_ORIGINS` is an allow-list (exact origins, or `*.suffix`). Empty = no CORS headers (same-origin modes).

## Contract: what the Go binary must honor

The reference server implements all of this; adapt it or port the rules to your own code.

| Variable | Meaning |
|---|---|
| `PORT` | listen port (default 8080, `APP_PORT` in the stack) |
| `SPA_MODE`, `SPA_DIR`, `SPA_URL` | see above (`SPA_DIR` is `/spa`, mounted from `data/spa/<app>`) |
| `CORS_ALLOWED_ORIGINS`, `CORS_ALLOW_CREDENTIALS` | CORS allow-list, credentials flag |
| `COOKIE_DOMAIN`, `COOKIE_SAMESITE`, `COOKIE_SECURE` | attributes for the cookies your code sets |
| `TRUSTED_PROXIES` | CIDRs whose `X-Forwarded-For` is believed (Traefik's private network); default 10/8, 172.16/12, 192.168/16 |
| `GOMEMLIMIT` | Go GC soft limit, keep ~80% of `APP_MEM_LIMIT` |
| `/healthz`, `-healthcheck` | health endpoint and a flag that probes it (distroless images have no curl/wget) |

Other settings and secrets (`DB_HOST=mysql84`, `JWT_SECRET`, ...) go in `stacks/apps/<app>/app.env` (git-ignored, optional).
Databases are reachable by name on the shared `data` network, other apps at `http://<app>.app` (see README).

## Images: build here or pull from a registry

- **Go version:** the Dockerfile builds with `GO_VERSION=1.27` (override: `--build-arg GO_VERSION=...`); `go.mod` says `go 1.26`, the minimum language version. Keep both on a supported release (the two newest majors).
- **Local build:** `bin/platform build-app myapp [--build-arg VITE_API_URL=...]`, then `bin/platform up myapp`.
  `bin/platform update --build` rebuilds it too (fresh base images). Needs Docker on the server only, no Go/Node install.
- **Registry (recommended for production):** build in CI, push `ghcr.io/org/myapp:1.4.2`, set `APP_IMAGE=ghcr.io/org/myapp:1.4.2`
  in the stack `.env`, deploy with `bin/platform update myapp` (pull + recreate). Rollback = previous tag.

## Dev (Windows/WSL)

- Easiest: run the Go server and `npm run dev` on your machine; Vite proxies `/api` to Go, so there is no CORS.
- Through the platform: `APP_HOST_DEV=myapp.mysite.test`, `build-app`, `up` (embedded mode needs a frontend build first).
- Testing an external SPA locally: `SPA_MODE=external`, `CORS_ALLOWED_ORIGINS=http://localhost:5173`.

## Resources
A Go app needs ~15-40 MB, so the 128m default cap is generous (see [memory.md](memory.md)). Existing Go apps follow
template changes with `bin/platform sync-apps` like the PHP apps.
