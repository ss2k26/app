// Reference server for the platform's Go app template (standard library only).
// Contract with the platform (see docs/go-apps.md): PORT, SPA_MODE, SPA_DIR, SPA_URL, CORS_*, COOKIE_*,
// TRUSTED_PROXIES, `-healthcheck`. Replace the /api handlers with your own; keep the rest or adapt it.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path"
	"strings"
	"syscall"
	"time"

	"example.com/app/web"
)

type config struct {
	port        string
	spaMode     string // embedded | dir | external | none
	spaDir      string
	spaURL      string
	corsOrigins []string
	corsCreds   bool
	cookieDom   string
	cookieSite  http.SameSite
	cookieSec   bool
	trusted     []*net.IPNet
}

func env(k, def string) string {
	if v := strings.TrimSpace(os.Getenv(k)); v != "" {
		return v
	}
	return def
}

func split(s string) (out []string) {
	for _, p := range strings.Split(s, ",") {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	return
}

func loadConfig() config {
	c := config{
		port:      env("PORT", "8080"),
		spaMode:   strings.ToLower(env("SPA_MODE", "embedded")),
		spaDir:    env("SPA_DIR", "/spa"),
		spaURL:    env("SPA_URL", ""),
		corsCreds: env("CORS_ALLOW_CREDENTIALS", "true") == "true",
		cookieDom: env("COOKIE_DOMAIN", ""),
		cookieSec: env("COOKIE_SECURE", "true") == "true",
	}
	c.corsOrigins = split(env("CORS_ALLOWED_ORIGINS", ""))
	switch strings.ToLower(env("COOKIE_SAMESITE", "Lax")) {
	case "none":
		c.cookieSite = http.SameSiteNoneMode
	case "strict":
		c.cookieSite = http.SameSiteStrictMode
	default:
		c.cookieSite = http.SameSiteLaxMode
	}
	for _, cidr := range split(env("TRUSTED_PROXIES", "10.0.0.0/8,172.16.0.0/12,192.168.0.0/16")) {
		if _, n, err := net.ParseCIDR(cidr); err == nil {
			c.trusted = append(c.trusted, n)
		}
	}
	return c
}

// ---- client IP: X-Forwarded-For is only believed when the direct peer is a trusted proxy (Traefik)
func (c config) clientIP(r *http.Request) string {
	peer, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		peer = r.RemoteAddr
	}
	if !c.isTrusted(peer) {
		return peer
	}
	hops := split(r.Header.Get("X-Forwarded-For"))
	for i := len(hops) - 1; i >= 0; i-- { // rightmost address that is not one of our proxies
		if !c.isTrusted(hops[i]) {
			return hops[i]
		}
	}
	return peer
}

func (c config) isTrusted(ip string) bool {
	p := net.ParseIP(ip)
	for _, n := range c.trusted {
		if p != nil && n.Contains(p) {
			return true
		}
	}
	return false
}

// ---- CORS (only active when CORS_ALLOWED_ORIGINS is set, i.e. the SPA lives on another origin)
func (c config) originAllowed(origin string) bool {
	u, err := url.Parse(origin)
	if err != nil || u.Host == "" {
		return false
	}
	for _, a := range c.corsOrigins {
		if a == origin {
			return true
		}
		if strings.HasPrefix(a, "*.") && strings.HasSuffix(u.Hostname(), a[1:]) { // *.pages.dev
			return true
		}
	}
	return false
}

func (c config) cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if origin := r.Header.Get("Origin"); origin != "" && len(c.corsOrigins) > 0 {
			w.Header().Add("Vary", "Origin")
			if c.originAllowed(origin) {
				w.Header().Set("Access-Control-Allow-Origin", origin)
				if c.corsCreds {
					w.Header().Set("Access-Control-Allow-Credentials", "true")
				}
				if r.Method == http.MethodOptions && r.Header.Get("Access-Control-Request-Method") != "" {
					w.Header().Set("Access-Control-Allow-Methods", "GET,POST,PUT,PATCH,DELETE,OPTIONS")
					w.Header().Set("Access-Control-Allow-Headers", firstNonEmpty(r.Header.Get("Access-Control-Request-Headers"), "Content-Type,Authorization"))
					w.Header().Set("Access-Control-Max-Age", "600")
					w.WriteHeader(http.StatusNoContent)
					return
				}
			}
		}
		next.ServeHTTP(w, r)
	})
}

func firstNonEmpty(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// ---- SPA: static files + history-API fallback to index.html
func (c config) spaHandler() http.Handler {
	var root fs.FS
	switch c.spaMode {
	case "embedded":
		sub, err := fs.Sub(web.Dist, "dist")
		if err != nil {
			log.Fatal(err)
		}
		root = sub
	case "dir":
		root = os.DirFS(c.spaDir)
	default: // external | none: this server is API only
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if c.spaMode == "external" && c.spaURL != "" && r.URL.Path == "/" {
				http.Redirect(w, r, c.spaURL, http.StatusFound)
				return
			}
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
		})
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			writeJSON(w, http.StatusMethodNotAllowed, map[string]string{"error": "method not allowed"})
			return
		}
		p := strings.TrimPrefix(path.Clean("/"+r.URL.Path), "/")
		if p == "" {
			p = "index.html"
		}
		if st, err := fs.Stat(root, p); err != nil || st.IsDir() {
			if path.Ext(p) != "" { // a missing asset must be a 404, not index.html
				http.NotFound(w, r)
				return
			}
			p = "index.html" // client-side route
		}
		switch {
		case p == "index.html":
			w.Header().Set("Cache-Control", "no-cache")
		case strings.HasPrefix(p, "assets/"): // vite content-hashed files
			w.Header().Set("Cache-Control", "public, max-age=31536000, immutable")
		default:
			w.Header().Set("Cache-Control", "public, max-age=3600")
		}
		http.ServeFileFS(w, r, root, p)
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func (c config) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) { writeJSON(w, 200, map[string]string{"status": "ok"}) })

	// ---- your API goes here ----
	mux.HandleFunc("GET /api/hello", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, 200, map[string]any{"message": "hello", "client_ip": c.clientIP(r), "spa_mode": c.spaMode})
	})
	mux.HandleFunc("POST /api/session", func(w http.ResponseWriter, r *http.Request) { // shows the COOKIE_* settings
		http.SetCookie(w, &http.Cookie{Name: "session", Value: "demo", Path: "/", Domain: c.cookieDom,
			HttpOnly: true, Secure: c.cookieSec, SameSite: c.cookieSite, MaxAge: 3600})
		writeJSON(w, 200, map[string]string{"status": "cookie set"})
	})
	mux.HandleFunc("/api/", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "not found"})
	})
	mux.Handle("/", c.spaHandler())
	return c.cors(mux)
}

func main() {
	hc := flag.Bool("healthcheck", false, "probe /healthz on localhost and exit 0/1 (used by the container HEALTHCHECK)")
	flag.Parse()
	c := loadConfig()

	if *hc {
		client := http.Client{Timeout: 3 * time.Second}
		resp, err := client.Get("http://127.0.0.1:" + c.port + "/healthz")
		if err != nil || resp.StatusCode != 200 {
			os.Exit(1)
		}
		return
	}

	srv := &http.Server{
		Addr:              ":" + c.port,
		Handler:           c.routes(),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second, // Traefik idle timeout is 180s; stay below it
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	go func() {
		log.Printf("listening on %s (spa_mode=%s)", srv.Addr, c.spaMode)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatal(err)
		}
	}()
	<-ctx.Done()
	shutdown, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	_ = srv.Shutdown(shutdown)
}
