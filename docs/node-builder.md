# Node builder (one Node.js for every app, and for the host)

`stacks/tools/nodebuilder` is a toolbox, not a running service. `platform node ...` starts a throw-away container
(`docker compose run --rm`) from the official `node` image, runs your command, and removes it. Idle cost: zero RAM.
So a Laravel (PHP + nginx), Go or Rust app never needs Node.js inside its own image, and an Ubuntu / Debian host does not need
Node.js installed at all. The only thing needed is Docker.

```bash
bin/platform node shop                    # htdocs/shop: install from the lockfile + `build` script
bin/platform node shop npm run build -- --mode staging
bin/platform node shop npx vite --version
bin/platform node --dir ~/work/site       # any folder
cd ~/work/site && /path/to/platform/bin/platform node --here -- npm install
bin/platform node shop --node 20          # force a Node major for this run
bin/platform node shop --pull             # refresh the node image first
```

## What it does
* **Default command** (`platform node <app>` with nothing after it): `npm ci && npm run build` (lockfile `package-lock.json`),
  `pnpm install --frozen-lockfile && pnpm run build` (`pnpm-lock.yaml`), `yarn install --frozen-lockfile|--immutable && yarn run build` (`yarn.lock`);
  without a lockfile `npm install && npm run build`. pnpm and yarn run through **corepack**, so the version in `"packageManager"` of `package.json` is used.
* **Node version:** `--node N`, else `.nvmrc` / `.node-version` of the project (`v20.11.0` or `20` means major 20), else `NODE_VERSION` in `stacks/tools/nodebuilder/.env` (default 22). Each major is its own cached image (`node:20-bookworm-slim` ...).
* **Isolation:** only that one project folder is mounted (at `/work`), plus the shared package cache `data/node-cache`. No Docker socket, no other apps, no secrets (`app.env` of an app lives in the same folder, so keep it out of build scripts that print the environment). npm lifecycle scripts of a hostile package can only touch that folder. The container has network access (npm registry).
* **Ownership:** the container runs as your user id, so `node_modules/`, `public/build/` and lockfiles are yours, not root's.
* **Memory:** capped at 1.5 GB while a build runs (`NODE_MEM_LIMIT`); large Vite/webpack builds may need more.
* **Flavour:** `bookworm-slim` (glibc, native modules such as `sharp` work). `NODE_FLAVOR=alpine` is smaller but uses musl.

## Laravel (no Node in the PHP image)
```bash
bin/platform node shop                    # builds public/build with Vite (or Mix: set the script in package.json)
bin/platform exec shop php php artisan optimize
```
Dev server with hot reload: `bin/platform node shop -p 5173:5173 npm run dev -- --host` and in `vite.config.js` `server: { host: true, hmr: { host: 'localhost' } }`
(the browser talks to the published port, PHP and nginx stay untouched). Production: build once on the server (or in CI) and deploy `public/build`; `node_modules` can stay out of the image.

## Ubuntu / Debian host without Node.js
```bash
bin/platform node-shims                   # writes node, npm, npx, pnpm, yarn into ~/.local/bin (or: node-shims /usr/local/bin with sudo)
export PATH="$HOME/.local/bin:$PATH"
cd ~/work/site && npm install && npm run build
```
Each shim runs the real tool in the node builder with the **current folder** mounted, so scripts, editors' terminal tasks and CI
steps that call `npm` work unchanged. Limits: only the current folder is visible (a build that reads `../shared` fails), interactive
dev servers need `-p` through `platform node`, and the first run pulls the image. If the host already has Node.js the shims shadow it while their folder comes first in `PATH`.

## Notes
* On Windows keep the platform in the WSL filesystem (`~/platform`), not under `/mnt/c`: npm creates symlinks in `node_modules/.bin`. If you must use a Windows drive: `NODE_NPM_FLAGS=--no-bin-links bin/platform node shop`.
* `platform update` only updates running stacks, so refresh the builder with `platform node <app> --pull` (or `docker compose pull` in the stack).
* Clear the cache with `rm -rf data/node-cache` (it is only a download cache).
* Corepack is bundled with Node 20 / 22; Node 25+ dropped it, so use `--node 22` for pnpm / yarn projects there.
