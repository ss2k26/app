# syntax=docker/dockerfile:1
# Laravel Go (BETA) - written by `platform new-app <name> laravel-go`, yours to edit.
#   stage 1: node  - npm ci && npm run build   -> public/build   (Vite). Skip it by building on the host with `platform node <app>`
#                    and deleting this stage + the COPY --from=assets line (keep public/build in the build context).
#   stage 2: golang - go build -o app .
#   stage 3: slim debian, non-root. curl is only for the compose health check (GET /up).
ARG NODE_VERSION=22
ARG GO_VERSION=1.27

FROM node:${NODE_VERSION}-bookworm-slim AS assets
WORKDIR /src
COPY package.json package-lock.json* pnpm-lock.yaml* yarn.lock* ./
RUN if [ -f pnpm-lock.yaml ]; then corepack enable && pnpm install --frozen-lockfile; \
    elif [ -f yarn.lock ]; then corepack enable && yarn install --frozen-lockfile; \
    elif [ -f package-lock.json ]; then npm ci; else npm install; fi
COPY . .
RUN if [ -f pnpm-lock.yaml ]; then pnpm run build; elif [ -f yarn.lock ]; then yarn build; else npm run build; fi

# CGO=1 only if you switch to a cgo-based database driver (platform build-app <app> --build-arg CGO=1)
ARG CGO=0
FROM golang:${GO_VERSION}-bookworm AS build
ARG CGO
WORKDIR /src
COPY go.mod go.sum* ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download
COPY . .
# cache mounts keep the module + compiler caches between builds (only changed packages are recompiled, like on a dev machine)
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=${CGO} go build -trimpath -ldflags="-s -w" -o /out/app .

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --uid 10001 --home-dir /srv --shell /usr/sbin/nologin app \
 && mkdir -p /srv/storage && chown -R app:app /srv/storage
WORKDIR /srv
COPY --from=build /out/app /srv/app
COPY --from=assets /src/public /srv/public
# storage/ is a named volume at runtime and starts EMPTY: the entrypoint creates the usual sub-folders on every start
# (SQLite does not create parent folders, e.g. DATABASE_URL=sqlite:storage/app/database.sqlite needs storage/app).
# Add your own folders to the mkdir line.
COPY --chmod=755 <<'EOF' /srv/entrypoint.sh
#!/bin/sh
mkdir -p /srv/storage/app /srv/storage/logs /srv/storage/framework
exec /srv/app "$@"
EOF
USER app
EXPOSE 8000
ENTRYPOINT ["/srv/entrypoint.sh"]
