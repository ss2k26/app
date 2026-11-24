Svelte + Vite app goes here (`npm create vite@latest . -- --template svelte` or SvelteKit with adapter-static, SPA mode).

vite.config.js essentials:
```js
export default defineConfig({
  plugins: [svelte()],
  build: { outDir: '../backend/web/dist', emptyOutDir: true },   // embedded / dir mode
  server: { proxy: { '/api': 'http://localhost:8080' } },        // dev: same origin, no CORS
})
```
API base URL in code: `const API = import.meta.env.VITE_API_URL ?? ''`   ('' = same origin, '/api/...').
