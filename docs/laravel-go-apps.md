# Laravel Go apps (BETA)

[Laravel Go](https://laravel.com/go/docs) (beta, December 2026) compiles to one Go binary with an Inertia + Vite frontend.
**Status:** this support was written from the public docs only. Nothing here has been run against a real Laravel Go app or a Docker daemon yet,
and Laravel Go itself is beta, so expect to adjust. Check [laravel.com/go/docs/deployment](https://laravel.com/go/docs/deployment) when something differs.

```bash
cd htdocs && laravel new shop --go && cd ..   # the code: Laravel CLI, by hand
bin/platform new-app shop laravel-go          # stacks/apps/shop + Dockerfile and app.env in htdocs/shop
bin/platform init
bin/platform exec postgres db createdb -U postgres shop     # first time (the default database is PostgreSQL)
bin/platform build-app shop                   # htdocs/shop/Dockerfile: node (npm run build) -> golang (go build -o app .) -> debian-slim
bin/platform app-cmd shop migrate --force     # migrations are compiled into the binary
bin/platform up shop
```

## Where the code comes from
The platform does not download or generate the app. Create it with the Laravel CLI (v0.5 has no non-interactive flag, so answer its prompts):
```bash
cd htdocs && laravel new shop --go && cd ..
bin/platform new-app shop laravel-go      # the stack; if htdocs/shop already has the app it also runs app-setup
bin/platform app-setup shop               # only needed when the code was created after new-app
```
`app-setup` adds `Dockerfile`, `.dockerignore` and `app.env` (reusing the `APP_KEY` from the app's `.env`) and never overwrites existing files.
Laravel Go needs Go 1.27+ (the Dockerfile uses `golang:1.27`; change `GO_VERSION` there if needed). Edit the Dockerfile freely.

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

* **Database:** default `DATABASE_URL=postgres://postgres:<password>@postgres:5432/<app>?sslmode=disable` (platform stack `postgres`). For MySQL / MariaDB / SQLite change the driver in `bootstrap/app.go` (see the Laravel Go installation page), `go mod tidy`, rebuild. SQLite: `DATABASE_URL=sqlite:storage/sqlite/database.sqlite`; the file is on the host in `data/sqlite/<app>/` (bind-mounted at `storage/sqlite`, created by `new-app` / `app-setup` with mode 777 because the app runs as uid 10001). Back it up by copying that folder (stop the app first, or copy the `-wal`/`-shm` files too). On a Windows drive bind mounts can break SQLite file locking: use WSL's Linux filesystem. An existing app: `mkdir -p data/sqlite/<app> && chmod 777 data/sqlite/<app>`, then `platform sync-apps <app> --apply`. A cgo-based driver needs `build-app <app> --build-arg CGO=1`.
* **Storage folders:** the volume starts empty, so the image entrypoint (`/srv/entrypoint.sh`) creates `storage/app`, `storage/logs`, `storage/framework` on every start. Add yours to the `mkdir` line in the Dockerfile. SQLite does not create parent folders: `sqlite:storage/app/database.sqlite` needs `storage/app`. An app made before this change: copy the `COPY --chmod=755 <<'EOF' ...` block and the `ENTRYPOINT` line from the template Dockerfile, or create the folder once with `platform dc <app> run --rm --no-deps -T --entrypoint sh app -c 'mkdir -p /srv/storage/app'`.
* **Writable files:** `public/` and the code are read-only in the image. `storage/` (uploads, logs, SQLite) is the named volume `<app>_storage`. For uploads on several servers use an S3-compatible disk.
* **Trusted proxies:** set `m.Proxies` in `bootstrap/app.go` to the Docker ranges (`172.16.0.0/12`, `10.0.0.0/8`, `192.168.0.0/16`) so `r.IP()` and `https://` URLs are right behind Traefik.
* **Memory:** `APP_MEM_LIMIT` 256m, queue 192m. Lower `SERVER_MAX_CONNECTIONS` on small servers.

## Deploying an update
`platform build-app shop && platform app-cmd shop migrate --force && platform up shop`. Queue workers restart with the container. With `APP_IMAGE=ghcr.io/org/shop:1.2.0` skip `build-app` and run `platform update shop`.

## Build time
The Dockerfile uses BuildKit cache mounts for the Go module and compiler caches, so after the first build only changed packages are recompiled (the first build compiles everything and can take minutes; a cold build with no cache took 714 s on WSL). Docker Desktop / WSL2: give it enough CPU and memory (`%UserProfile%\.wslconfig`), and keep the project in the Linux filesystem (`~/...`), not `/mnt/c`. An app created earlier keeps its old `htdocs/<app>/Dockerfile`: copy the two `RUN --mount=type=cache` lines from `stacks/apps/_templates/laravel-go/Dockerfile`.

## Node.js
The Dockerfile builds the frontend in its own node stage. To use the central [node builder](node-builder.md) instead, run `platform node shop`, delete the `assets` stage and the `COPY --from=assets` line, and keep `public/build` in the build context.

## Laravel Rust
Laravel announced a Rust edition as well. It is not supported here (the `rust` type is the separate `rust-svelte-starter-kit`).
