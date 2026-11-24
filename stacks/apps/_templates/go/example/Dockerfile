# Reference build for a Go API + Svelte (Vite) SPA. Build context = the app root (backend/ and frontend/ side by side).
#   local:     bin/platform build-app <app>
#   registry:  docker build -t ghcr.io/org/app:1.4.2 . && docker push ...   (then APP_IMAGE=... in the stack .env)
# SPA_MODE=embedded needs the frontend built before `go build` (stage 1); for external/dir modes the embedded copy is just unused.

# --- 1) frontend: vite build -> /src/backend/web/dist (set build.outDir to '../backend/web/dist' in vite.config)
FROM node:22-alpine AS web
WORKDIR /src/frontend
COPY frontend/package*.json ./
RUN npm ci
COPY frontend/ ./
ARG VITE_API_URL=
ENV VITE_API_URL=$VITE_API_URL
RUN npm run build

# --- 2) backend (Go release used for the build; bump with GO_VERSION, e.g. --build-arg GO_VERSION=1.27)
ARG GO_VERSION=1.27
FROM golang:${GO_VERSION}-alpine AS gobuild
WORKDIR /src/backend
COPY backend/go.mod backend/go.sum* ./
RUN go mod download
COPY backend/ ./
COPY --from=web /src/backend/web/dist ./web/dist
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/server ./cmd/server

# --- 3) runtime: static binary, CA certs + tzdata, non-root
FROM gcr.io/distroless/static:nonroot
COPY --from=gobuild /out/server /server
EXPOSE 8080
ENTRYPOINT ["/server"]
