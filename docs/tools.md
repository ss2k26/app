# Tools (ready-made Docker apps)

`stacks/tools/<name>/` holds third-party apps that run as they are: no source code, no `htdocs/` folder, no build. They are
ordinary stacks, so every command works: `platform up stirling-pdf dbgate`, `logs`, `pull`, `update`, `down`, `mem`.
Data lives in **named Docker volumes** (`<stack>_<volume>`), which also avoids permission trouble on Windows drives.

```bash
bin/platform init                  # creates stacks/tools/*/.env from .env.dev.example (or .prod)
# edit stacks/tools/dbgate/.env: DBGATE_LOGIN / DBGATE_PASSWORD (required)
bin/platform up stirling-pdf dbgate
```
Dev: `https://stirling.mysite.test`, `https://dbgate.mysite.test` (wildcard DNS already covers them). Production: set
`*_HOST_PROD` + `ACME_RESOLVER=le`, or `*_IP_HOST` + `*_IP_EP` (ports `ip-8444` Stirling, `ip-8445` DbGate, `ip-8446` Centrifugo).
To add another tool, copy one of the folders: `compose.yml` (name, image, three Traefik routers, networks) + `.env.dev.example` / `.env.prod.example`.

## Stirling-PDF
Merge, split, compress, convert, OCR, sign and many more PDF operations, in the browser or through its API.
* Image `stirlingtools/stirling-pdf`, tag `STIRLING_TAG`: `latest` (login + admin), `latest-fat` (more converters, ~6 GB), `latest-ultra-lite` (small, **no login**). Pin a version in production.
* **Login is on** (`STIRLING_LOGIN=true`): first sign-in `admin` / `stirling`, you are asked to change it. Only switch it off on a private dev machine.
* Memory cap 4g (`STIRLING_MEM_LIMIT`), as the project suggests for `latest`; a ceiling, not what it uses when idle.
* Apps on the platform can call it without a public route: `http://stirling-pdf.app` (network `apps`), e.g. the API under `/api/v1/...`.
* Volumes: `configs` (settings, users) and `storage` must be kept; `tessdata` holds extra OCR languages; `logs`.
  Backup: `docker run --rm -v stirling-pdf_configs:/d -v "$PWD":/b alpine tar czf /b/stirling-configs.tgz -C /d .`

## DbGate
Web client for MySQL, MariaDB, PostgreSQL, SQLite, MongoDB, Redis and more.
* Image `dbgate/dbgate`, tag `DBGATE_TAG` (default `alpine`, the smaller one).
* **The web login is required**: the stack refuses to start without `DBGATE_LOGIN` and `DBGATE_PASSWORD`. DbGate has no users of its own, whoever signs in can read and change every database it can reach.
* On the `data` network: databases are reached by stack name (`mysql84`, `mysql97`, `mariadb`, `mysql56`, `postgres`). `DBGATE_CONNECTIONS=mysql84,postgres` pre-creates those connections; their user / password come from `DBGATE_<NAME>_USER` / `_PASSWORD` in the git-ignored `.env`. Use a dedicated read-only database user where you can.
* Saved connections and history are in the volume `dbgate_data` (`/root/.dbgate`).
* Databases on the VPS from a Windows PC: see [remote-db](remote-db.md); DbGate only sees what is on the `data` network.
* Memory cap 384m (`DBGATE_MEM_LIMIT`).

## Centrifugo
Realtime server: browsers keep a WebSocket (or SSE / HTTP-stream) open, your backend publishes through an HTTP API. Docs: <https://centrifugal.dev>.

```bash
bin/platform init                  # creates stacks/tools/centrifugo/.env
# production: fill the four secrets (openssl rand -hex 32) and CENTRIFUGO_ALLOWED_ORIGINS
bin/platform up traefik centrifugo
```

| Who | Address |
|---|---|
| Browser | `wss://centrifugo.mysite.test/connection/websocket` (production: your `CENTRIFUGO_HOST_PROD`) |
| Backend, API | `http://centrifugo.app:9000/api` with header `X-API-Key: <CENTRIFUGO_API_KEY>` |
| Admin UI | `http://localhost:9000` (VPS: `ssh -L 9000:127.0.0.1:9000 user@vps`), password `CENTRIFUGO_ADMIN_PASSWORD` |

* **The API is not public.** Traefik routes port 8000 only. Go / Rust apps reach the API out of the box (network `apps`); PHP apps need `PHP_APPS_NETWORK=apps` in their `.env`. A backend on another server cannot reach it without an SSH tunnel or an extra route.
* **Origins:** a browser app on another host is refused unless its origin is in `CENTRIFUGO_ALLOWED_ORIGINS`. An app with a Content-Security-Policy also needs the `wss://` host in `connect-src`.
* **Connecting:** the backend signs a JWT (HS256, `CENTRIFUGO_TOKEN_SECRET`) with `sub` = user id and a short `exp`; the client passes it to [centrifuge-js](https://github.com/centrifugal/centrifuge-js).
* **Channels:** by default a client may not subscribe on its own. Put server-side channels in the token (`"channels": ["user-42"]`), use subscription tokens, or allow it per namespace in `CENTRIFUGO_NAMESPACES`.
* Publish: `curl -H "X-API-Key: $KEY" -d '{"channel":"user-42","data":{"hi":1}}' http://localhost:9000/api/publish`
* **One node, memory engine:** history and presence are lost on restart and there is no volume. Several nodes need Redis (`engine.type=redis`), which this stack does not include.
* Memory cap 256m (`CENTRIFUGO_MEM_LIMIT`).

Several apps sharing it (namespaces, Laravel and Go code): [centrifugo.md](centrifugo.md).

## Security notes
* Both tools are web admin surfaces: put them on a domain with TLS and a strong password, or keep them on the dev host / behind an SSH tunnel. Do not leave Stirling's `admin / stirling` default.
* DbGate runs as root inside its container (image default); `no-new-privileges` is set and the container has no Docker socket and no host mounts.
* `platform update` pulls newer images for running tools like for apps; with `latest` tags that means new versions, so pin versions if you need predictable upgrades.
