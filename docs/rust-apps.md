# Rust apps (Rust backend + Svelte/Vite SPA)

Same shape as [Go apps](go-apps.md): one container, the binary `/server` serves the API and (by `SPA_MODE`) the SPA, settings in
`htdocs/<app>/app.env`, data in the named volume `<app>_data` (`/data`), same Traefik routing (dev host / domain / IP port),
same environment contract (`PORT`, `SPA_MODE`, `SPA_DIR`, `CORS_*`, `COOKIE_*`, `TRUSTED_PROXIES`, `/healthz`, `/server -healthcheck`).
Read go-apps.md for SPA modes (embedded / dir / external / none), registry images and the variables table.

```bash
bin/platform new-app myapp rust       # downloads rust-svelte-starter-kit into htdocs/myapp, creates app.env with fresh secrets,
                                      # stacks/apps/myapp/{compose.yml,.env.*.example}
bin/platform init
bin/platform build-app myapp          # htdocs/myapp/Dockerfile: node (Svelte) -> rust:1-bookworm (cargo build --release) -> distroless cc
bin/platform up myapp
```

## What differs from Go
* **Starter kit:** <https://github.com/ss2k26/rust-svelte-starter-kit> (Axum + sqlx, SQLite / MySQL / MariaDB / PostgreSQL). Override with `RUST_STARTER_REPO`, `RUST_STARTER_REF`, or a local checkout `RUST_STARTER_DIR=/path`.
* **Names:** `fondasi` becomes your app name; in Rust source it becomes the crate identifier (`my-app` is `my_app` in `use my_app::...`), the Cargo package keeps `my-app`.
* **Memory:** no GC limit variable (no `GOMEMLIMIT`). Default cap `APP_MEM_LIMIT=128m`; argon2id needs roughly 50 MB per concurrent login, so raise it if many people sign in at once.
* **Build:** the first `cargo build --release` in Docker is slow (several minutes, a few GB of cache) and downloads crates; later builds reuse Docker's layer cache only when `Cargo.lock` / `Cargo.toml` are unchanged. Commit `backend/Cargo.lock` after the first successful build.
* **Image:** `gcr.io/distroless/cc-debian12:nonroot` (glibc, non-root), not the static image Go uses.
* **Database server:** from the platform use `DB_DRIVER=mysql|mariadb|postgres`, `DB_HOST=mysql84` (or `mysql97`, `mariadb`, `postgres`). The DSN format differs from Go (`DB_DSN` is an sqlx URL).

## Status of the starter kit
Its README says the backend was written without compiling it (no crates.io access at the time): run `cd backend && cargo test`
and fix what the compiler reports before relying on it. `platform` only provides the stack and the download; it does not change the app code.
