# Laravel Go apps (BETA)

[Laravel Go](https://laravel.com/go/docs) (beta, December 2026) compiles to one Go binary with an Inertia + Vite frontend.
**Status:** this support was written from the public docs only. Nothing here has been run against a real Laravel Go app or a Docker daemon yet,
and Laravel Go itself is beta, so expect to adjust. Check [laravel.com/go/docs/deployment](https://laravel.com/go/docs/deployment) when something differs.

```bash
bin/platform new-app shop laravel-go          # scaffolds htdocs/shop, creates app.env (APP_KEY generated) and stacks/apps/shop
bin/platform init
bin/platform exec postgres db createdb -U postgres shop     # first time (the default database is PostgreSQL)
bin/platform build-app shop                   # htdocs/shop/Dockerfile: node (npm run build) -> golang (go build -o app .) -> debian-slim
bin/platform app-cmd shop migrate --force     # migrations are compiled into the binary
bin/platform up shop
```

## Where the code comes from
`new-app` picks the first that works:
1. `LARAVEL_GO_STARTER_DIR=/path` - copy an existing Laravel Go app (without `.env`, `.git`, `node_modules`).
2. The Laravel CLI on the host (`laravel --version` must start with `Laravel CLI`): runs `laravel new <name> --go --no-interaction`.
3. A throw-away `golang:1.27` container that installs the CLI and runs `laravel new`. This is the least certain path: that image has no Node.js, which the CLI uses for the frontend. If it fails nothing is created; use 1 or 2.

Go 1.27 or newer is required by Laravel Go; override the image with `LARAVEL_GO_GO_VERSION`. Existing code in `htdocs/<name>` is never overwritten.
`Dockerfile` and `.dockerignore` are added only if missing, and are yours to edit.

## Containers (same image)
| service | command | notes |
|---|---|---|
| `app` | `/srv/app` | port 8000 (`APP_PORT`), health check `GET /up`, `SERVER_HOST=0.0.0.0` |
| `queue` | `queue:work` | database queue by default; delete the block if you have no jobs |
| `scheduler` | `schedule:run` every 60 s | off by default: `COMPOSE_PROFILES=scheduler` in the stack `.env` |

Routing is the same three modes as other apps (dev host, domain + Let's Encrypt, IP + custom port).
Reverb (WebSockets) and Inertia SSR are not set up; they need their own service and a Traefik route.

## Settings
`htdocs/<app>/app.env` (loaded as `env_file`; real environment variables beat `.env` in Laravel Go):
`APP_KEY` (`base64:...`), `APP_URL`, `DATABASE_URL`, `QUEUE_CONNECTION`, mail, etc.
`APP_ENV`, `APP_DEBUG` (default `production` / `false`), `SERVER_SHUTDOWN_TIMEOUT` and `SERVER_MAX_CONNECTIONS` come from the compose file, set them in the stack `.env`.
A different production key: `bin/platform app-cmd shop key:generate --show`.

* **Database:** default `DATABASE_URL=postgres://postgres:<password>@postgres:5432/<app>?sslmode=disable` (platform stack `postgres`). For MySQL / MariaDB / SQLite change the driver in `bootstrap/app.go` (see the Laravel Go installation page), `go mod tidy`, rebuild. SQLite file: `DATABASE_URL=sqlite:storage/database.sqlite` (stored in the volume). A cgo-based driver needs `build-app <app> --build-arg CGO=1`.
* **Writable files:** `public/` and the code are read-only in the image. `storage/` (uploads, logs, SQLite) is the named volume `<app>_storage`. For uploads on several servers use an S3-compatible disk.
* **Trusted proxies:** set `m.Proxies` in `bootstrap/app.go` to the Docker ranges (`172.16.0.0/12`, `10.0.0.0/8`, `192.168.0.0/16`) so `r.IP()` and `https://` URLs are right behind Traefik.
* **Memory:** `APP_MEM_LIMIT` 256m, queue 192m. Lower `SERVER_MAX_CONNECTIONS` on small servers.

## Deploying an update
`platform build-app shop && platform app-cmd shop migrate --force && platform up shop`. Queue workers restart with the container. With `APP_IMAGE=ghcr.io/org/shop:1.2.0` skip `build-app` and run `platform update shop`.

## Node.js
The Dockerfile builds the frontend in its own node stage. To use the central [node builder](node-builder.md) instead, run `platform node shop`, delete the `assets` stage and the `COPY --from=assets` line, and keep `public/build` in the build context.

## Laravel Rust
Laravel announced a Rust edition as well. It is not supported here (the `rust` type is the separate `rust-svelte-starter-kit`).
