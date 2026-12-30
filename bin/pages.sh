# shellcheck shell=bash
# pages.sh - static sites ("like Cloudflare Pages"), sourced by bin/platform (uses its ROOT, STACKS, die/info/warn, run_dc).
#
#   source     htdocs/<app>                      your files, or a project whose build writes dist/ build/ out/ ...
#   release    data/pages/<app>/releases/<id>/   site/ = copy of the output, nginx.conf = generated from _redirects and _headers
#   active     data/pages/<app>/conf/default.conf  (the release nginx serves; "current" holds its id)

is_static_app() { grep -qs 'data/pages/' "$1/compose.yml"; }

pages_env() {                # pages_env <stack dir> KEY  -> value from the stack .env (else the example of this mode)
  local f="$1/.env"; [ -f "$f" ] || f="$1/.env.$(mode).example"
  [ -f "$f" ] && { grep -E "^$2=" "$f" | tail -1 | cut -d= -f2- | tr -d '\r'; } || true
}

pages_re() { printf '%s' "$1" | sed 's/[.+()]/\\&/g'; }      # escape a literal (already validated) path for a regex

# characters accepted in rules: nothing that could end an nginx string or block, or start a variable
PAGES_FROM_OK="^/[][A-Za-z0-9._~%!&'()+,;=:@*/-]*$"
PAGES_TO_OK="^(/|https?://)[][A-Za-z0-9._~%!&'()+,;=:@*/?#-]*$"

# _redirects  ->  server-level rules. They match the ORIGINAL request ($request_uri), so internal rewrites never re-trigger them.
pages_redirects() {          # pages_redirects <file>
  local file="$1" line from to code extra rest re lit tok n i len name ln=0 loose
  local -a names
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    ln=$((ln+1)); line="${line%$'\r'}"
    read -r from to code extra <<<"$line" || true
    [ -n "$from" ] && [[ "$from" != \#* ]] || continue
    code="${code:-302}"
    if ! [[ "$from" =~ $PAGES_FROM_OK && "$to" =~ $PAGES_TO_OK ]] || { [ -n "$extra" ] && [[ "$extra" != \#* ]]; }; then
      warn "_redirects line $ln skipped (unsupported syntax or characters)"; continue; fi
    case "$code" in 200|301|302|303|307|308) ;; *) warn "_redirects line $ln skipped (status $code)"; continue;; esac
    if [ "$code" = 200 ] && [[ "$to" != /* ]]; then warn "_redirects line $ln skipped (200 only rewrites to a file of this site)"; continue; fi

    rest="$from"; re=""; n=0; names=(); loose=0
    while [[ "$rest" =~ ^([^:*]*)(\*|:[A-Za-z][A-Za-z0-9_]*)(.*)$ ]]; do
      lit="${BASH_REMATCH[1]}"; tok="${BASH_REMATCH[2]}"; rest="${BASH_REMATCH[3]}"
      re+="$(pages_re "$lit")"; n=$((n+1))
      if [ "$tok" = '*' ]; then
        names[n]=splat
        # after a "/" the splat may not start with another "/" (else "/:splat" would become "//other-host")
        if [[ "$lit" == */ ]]; then re+='((?:[^/?][^?]*)?)'; else re+='([^?]*)'; loose=1; fi
      else names[n]="${tok#:}"; re+='([^/?]+)'; fi
    done
    re+="$(pages_re "$rest")"
    if [ "$n" -gt 9 ]; then warn "_redirects line $ln skipped (more than 9 placeholders)"; continue; fi
    if [ "$loose" = 1 ] && [[ "$to" == /:* ]]; then warn "_redirects line $ln skipped (write the source as .../* to use /:splat)"; continue; fi

    # :name -> $N, longest names first so :id does not eat :identifier
    for len in $(for i in $(seq 1 "$n"); do echo "${#names[i]}"; done 2>/dev/null | sort -rnu); do
      for i in $(seq 1 "$n"); do name="${names[i]}"; [ "${#name}" -eq "$len" ] && to="${to//":$name"/"\$$i"}"; done
    done

    if [ "$code" = 200 ]; then
      printf '    if ($request_uri ~ "^%s(?:\\?.*)?$") { set $pages_to "%s"; rewrite ^ $pages_to last; }\n' "$re" "$to"
    else
      [[ "$to" == *[?#]* ]] || to+='$is_args$args'
      printf '    if ($request_uri ~ "^%s(?:\\?.*)?$") { return %s "%s"; }\n' "$re" "$code" "$to"
    fi
  done < "$file"
}

# _headers  ->  one "map" per header name (http level) + add_header. A later matching rule wins; "! Name" removes a header.
# Writes the maps to <maps> and the add_header lines to <adds>.
pages_headers() {            # pages_headers <file> <maps> <adds> <app>
  local file="$1" maps="$2" adds="$3" var line trimmed re="" name value key ln=0 i=0 rest
  local -A disp=() rules=() def=()
  local -a order=()
  _hdr() { key="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"; [ -n "${disp[$key]:-}" ] || { disp[$key]="$1"; order+=("$key"); }; }
  # defaults, like Cloudflare Pages
  _hdr Cache-Control;          def[$key]='public, max-age=0, must-revalidate'
  _hdr X-Content-Type-Options; def[$key]='nosniff'
  _hdr Referrer-Policy;        def[$key]='strict-origin-when-cross-origin'
  if [ -f "$file" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      ln=$((ln+1)); line="${line%$'\r'}"
      trimmed="${line#"${line%%[![:space:]]*}"}"; trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
      [ -n "$trimmed" ] && [[ "$trimmed" != \#* ]] || continue
      if [[ "$line" != [[:space:]]* ]]; then                     # a path
        re=""
        if ! [[ "$trimmed" =~ $PAGES_FROM_OK ]]; then warn "_headers line $ln: path skipped (only paths such as /assets/* are supported)"; continue; fi
        rest="$trimmed"
        while [[ "$rest" =~ ^([^:*]*)(\*|:[A-Za-z][A-Za-z0-9_]*)(.*)$ ]]; do
          re+="$(pages_re "${BASH_REMATCH[1]}")"
          [ "${BASH_REMATCH[2]}" = '*' ] && re+='[^?]*' || re+='[^/?]+'
          rest="${BASH_REMATCH[3]}"
        done
        re+="$(pages_re "$rest")"
        continue
      fi
      [ -n "$re" ] || continue
      if [[ "$trimmed" == '!'* ]]; then name="${trimmed#!}"; name="${name//[[:space:]]/}"; value=""
      else
        name="${trimmed%%:*}"; value="${trimmed#*:}"; value="${value#"${value%%[![:space:]]*}"}"
        [ "$name" != "$trimmed" ] && [ -n "$value" ] || { warn "_headers line $ln skipped (expected 'Name: value')"; continue; }
      fi
      if ! [[ "$name" =~ ^[A-Za-z0-9-]+$ ]] || [[ "$value" == *'$'* ]]; then warn "_headers line $ln skipped (bad name, or '\$' in value)"; continue; fi
      case "$(printf '%s' "$name" | tr 'A-Z' 'a-z')" in
        content-type|content-length|content-encoding|transfer-encoding|connection) warn "_headers line $ln skipped ($name is set by nginx)"; continue;; esac
      value="${value//\\/\\\\}"; value="${value//\"/\\\"}"
      _hdr "$name"
      # prepend: nginx uses the first matching regex, we want the last rule of the file to win
      rules[$key]="    \"~^${re}(?:\\?.*)?\$\" \"${value}\";"$'\n'"${rules[$key]:-}"
    done < "$file"
  fi
  : > "$maps"; : > "$adds"
  for key in "${order[@]}"; do
    i=$((i+1)); var="\$pages_h$i"
    printf 'map $request_uri %s {\n    default "%s";\n%s}\n' "$var" "${def[$key]:-}" "${rules[$key]:-}" >> "$maps"
    printf '    add_header %s %s always;\n' "${disp[$key]}" "$var" >> "$adds"
  done
  unset -f _hdr
}

# Cloudflare Pages style trailing slashes: /docs -> /docs/ (docs/index.html), /about/ -> /about (about.html)
pages_slashes() {            # pages_slashes <site dir>
  local f p
  while IFS= read -r -d '' f; do
    p="${f#.}"
    [[ "$p" != *[\"\\\$]* && "$p" != *$'\n'* ]] || continue
    if [[ "$p" == */index.html ]]; then
      p="${p%/index.html}"; [ -n "$p" ] && [ ! -f "$1$p.html" ] || continue
      printf '    location = "%s" { return 308 "$uri/$is_args$args"; }\n' "$p"
    else
      p="${p%.html}"; [ ! -f "$1$p/index.html" ] || continue
      printf '    location = "%s/" { return 308 "%s$is_args$args"; }\n' "$p" "${p// /%20}"
    fi
  done < <(cd "$1" && find . -type f -name '*.html' -print0 | sort -z)
}

pages_nginx_conf() {         # pages_nginx_conf <app> <release id> <src of _redirects/_headers> <site dir>
  local app="$1" id="$2" out="$3" site="$4" maps adds
  maps="$(mktemp)"; adds="$(mktemp)"
  pages_headers "$out/_headers" "$maps" "$adds" "$app"
  echo "# generated by 'platform deploy $app' - do not edit (release $id)"
  cat "$maps"
  cat <<EOF
server {
    listen 80;
    root /srv/releases/$id/site;
    charset utf-8;
    absolute_redirect off;
    etag on;
    gzip on;
    gzip_static on;
    gzip_vary on;
    gzip_min_length 1024;
    gzip_types text/plain text/css text/xml application/javascript text/javascript application/json application/xml image/svg+xml application/manifest+json application/wasm;

EOF
  cat "$adds"
  echo
  echo "    # _redirects"
  pages_redirects "$out/_redirects"
  cat <<'EOF'

    # clean URLs: /page.html -> /page, /dir/index.html -> /dir/
    if ($request_uri ~ "^(/(?:[^/?][^?]*/)?)index(?:\.html)?(?:\?.*)?$") { return 308 "$1$is_args$args"; }
    if ($request_uri ~ "^(/[^/?][^?]*)\.html(?:\?.*)?$") { return 308 "$1$is_args$args"; }

EOF
  pages_slashes "$site"
  cat <<'EOF'

    location ~ \.mjs$ { default_type text/javascript; try_files $uri =404; }

EOF
  if [ -f "$site/404.html" ]; then
    echo '    location / { try_files $uri $uri.html $uri/index.html =404; }'
    echo '    error_page 404 /404.html;'
  else
    echo '    # no 404.html: single-page app, unknown paths get index.html'
    echo '    location / { try_files $uri $uri.html $uri/index.html /index.html =404; }'
  fi
  echo '}'
  rm -f "$maps" "$adds"
}

pages_docker() { command -v docker >/dev/null && docker info >/dev/null 2>&1; }
pages_running() { pages_docker && [ -n "$(run_dc "$1" ps -q --status running web 2>/dev/null)" ]; }

pages_activate() {           # pages_activate <stack dir> <app> <release id>   (tests the config first, keeps the old one on error)
  local d="$1" app="$2" id="$3" base="$ROOT/data/pages/$2" conf old running=0 ok=1
  conf="$base/conf/default.conf"; old="$(mktemp)"
  [ -f "$conf" ] && cp "$conf" "$old"
  cp "$base/releases/$id/nginx.conf" "$conf"
  if pages_docker; then
    ensure_networks
    if pages_running "$d"; then running=1; run_dc "$d" exec -T web nginx -t -q || ok=0
    else run_dc "$d" run --rm --no-deps -T -l traefik.enable=false web nginx -t -q || ok=0; fi
  else warn "docker is not reachable: nginx config not tested"; fi
  if [ "$ok" -eq 0 ]; then
    if [ -s "$old" ]; then cp "$old" "$conf"; else rm -f "$conf"; fi
    rm -f "$old"; die "config test of release $id failed (see above); nothing was changed, the previous release stays active"
  fi
  rm -f "$old"; echo "$id" > "$base/current"
  [ "$running" -eq 0 ] || run_dc "$d" exec -T web nginx -s reload
}

pages_stack() {              # -> prints the stack dir of a static app
  local d; d="$STACKS/apps/$1"
  [ -f "$d/compose.yml" ] && is_static_app "$d" || die "'$1' is not a static site (create it with: platform new-app $1 static)"
  echo "$d"
}

cmd_deploy() {
  local app="" src="" build=1
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) [ $# -ge 2 ] && [ -d "$2" ] || die "--dir needs an existing folder"; src="$(cd "$2" && pwd)"; shift 2;;
      --no-build) build=0; shift;;
      -*) die "unknown option '$1' (platform deploy <app> [--dir PATH] [--no-build])";;
      *) [ -z "$app" ] || die "one app at a time"; app="$1"; shift;;
    esac
  done
  [ -n "$app" ] || die "usage: platform deploy <app> [--dir PATH] [--no-build]"
  local d base out sub c
  d="$(pages_stack "$app")"; base="$ROOT/data/pages/$app"
  src="${src:-$ROOT/htdocs/$app}"; [ -d "$src" ] || die "$src not found"

  local has_build=0
  [ -f "$src/package.json" ] && grep -qE '"build"[[:space:]]*:' "$src/package.json" && has_build=1
  if [ "$has_build" = 1 ] && [ "$build" = 1 ]; then cmd_node --dir "$src"; fi

  sub="$(pages_env "$d" PAGES_OUTPUT)"
  if [ -n "$sub" ]; then
    [[ "$sub" != /* && "/$sub/" != */../* ]] || die "PAGES_OUTPUT must be a folder inside the project"
    out="$src/$sub"
  elif [ "$has_build" = 1 ]; then
    out=""; for c in dist build out _site .output/public; do [ -f "$src/$c/index.html" ] && { out="$src/$c"; break; }; done
    [ -n "$out" ] || die "no build output with index.html (dist, build, out, _site): set PAGES_OUTPUT in stacks/apps/$app/.env"
  elif [ -f "$src/package.json" ]; then
    die "package.json without a build script: set PAGES_OUTPUT in stacks/apps/$app/.env (refusing to publish the whole project)"
  else out="$src"; fi
  [ -d "$out" ] || die "output folder $out not found"
  [ -f "$out/index.html" ] || warn "no index.html in $out: / will answer 404"

  mkdir -p "$base/conf" "$base/releases"
  [ -w "$base/conf" ] || die "$base is not writable (created by docker as root?): sudo chown -R \$(id -u):\$(id -g) $base"
  local id rel; id="$(date +%Y%m%d-%H%M%S-%3N)"; rel="$base/releases/$id"      # milliseconds: ids never repeat and sort by age
  [ ! -e "$rel" ] || die "release $id already exists, try again"
  mkdir -p "$rel/site"
  # dotfiles (.env, .git ...) except .well-known, node_modules, app.env and the two rule files are never published
  ( cd "$out" && find . -mindepth 1 \( -name node_modules -o \( -name '.*' ! -name .well-known \) \) -prune -o \
      ! -name app.env ! -path ./_headers ! -path ./_redirects -print0 | tar --null --no-recursion -T - -cf - ) | ( cd "$rel/site" && tar -xf - )
  chmod -R a+rX "$rel"
  pages_nginx_conf "$app" "$id" "$out" "$rel/site" > "$rel/nginx.conf"
  pages_activate "$d" "$app" "$id"
  info "$app: release $id is active ($(find "$rel/site" -type f | wc -l | tr -d ' ') files)"

  local keep active old; keep="$(pages_env "$d" PAGES_KEEP)"; [[ "$keep" =~ ^[1-9][0-9]*$ ]] || keep=5
  active="$(cat "$base/current")"
  ls -1 "$base/releases" | sort -rV | tail -n +$((keep+1)) | while read -r old; do [ "$old" = "$active" ] || rm -rf "${base:?}/releases/$old"; done
  pages_running "$d" || echo "   start it:  platform up $app"
}

cmd_deployments() {
  local app="${1:-}"; [ -n "$app" ] || die "usage: platform deployments <app>"
  pages_stack "$app" >/dev/null
  local base="$ROOT/data/pages/$app" id active
  [ -d "$base/releases" ] || die "no releases yet (platform deploy $app)"
  active="$(cat "$base/current" 2>/dev/null || true)"
  for id in $(ls -1 "$base/releases" | sort -rV); do echo "$([ "$id" = "$active" ] && echo '*' || echo ' ') $id"; done
}

cmd_rollback() {             # platform rollback <app> [release id]   (default: the one before the active release)
  local app="${1:-}" id="${2:-}"; [ -n "$app" ] || die "usage: platform rollback <app> [release]   (list: platform deployments <app>)"
  local d base active; d="$(pages_stack "$app")"; base="$ROOT/data/pages/$app"
  active="$(cat "$base/current" 2>/dev/null || true)"; [ -n "$active" ] || die "nothing deployed yet"
  [ -n "$id" ] || id="$(ls -1 "$base/releases" | sort -V | awk -v a="$active" '$0==a{print prev; exit} {prev=$0}')"
  [ -n "$id" ] || die "there is no release older than $active"
  [[ "$id" =~ ^[0-9]{8}-[0-9]{6}(-[0-9]+)?$ ]] && [ -f "$base/releases/$id/nginx.conf" ] || die "no release '$id' (platform deployments $app)"
  pages_activate "$d" "$app" "$id"
  info "$app: release $id is active"
}

new_static_app() {           # new_static_app <name> <stack dir> <ip entrypoint>
  local name="$1" d="$2" ep="$3" dest="$ROOT/htdocs/$1"
  cat > "$d/.env.dev.example" <<EOF
APP_NAME=$name
APP_ROOT=/app
TZ=Asia/Jakarta
# dev: https://$name.mysite.test
APP_HOST_DEV=$name.mysite.test
# PAGES_OUTPUT=dist          # folder to publish (default: build output dist/build/out/_site, or htdocs/$name itself)
# PAGES_KEEP=5               # releases kept for rollback
# WEB_MEM_LIMIT=64m
EOF
  cat > "$d/.env.prod.example" <<EOF
APP_NAME=$name
APP_ROOT=/app
TZ=Asia/Jakarta
# --- A) public domain + Let's Encrypt (delete these 3 lines to disable) ---
APP_HOST_PROD=$name.yourdomain.com
# APP_HOST_PROD_ALT=www.$name.yourdomain.com
ACME_RESOLVER=le
# --- B) server IP + custom port, private-CA cert (delete these 2 lines to disable) ---
APP_IP_HOST=203.0.113.10
APP_IP_EP=$ep
# PAGES_OUTPUT=dist
# PAGES_KEEP=5
# WEB_MEM_LIMIT=64m
EOF
  if [ -z "$(ls -A "$dest" 2>/dev/null)" ]; then
    printf '<!doctype html>\n<meta charset="utf-8">\n<meta name="viewport" content="width=device-width, initial-scale=1">\n<title>%s</title>\n<h1>%s</h1>\n<p>Situs statis siap. Ganti berkas di htdocs/%s lalu jalankan: platform deploy %s</p>\n' "$name" "$name" "$name" "$name" > "$dest/index.html"
    printf '<!doctype html>\n<meta charset="utf-8">\n<title>404</title>\n<h1>404</h1>\n<p>Halaman tidak ditemukan.</p>\n' > "$dest/404.html"
  fi
  info "created stacks/apps/$name  (static, IP entrypoint $ep)"
  echo "   files or project: htdocs/$name  (optional _redirects, _headers, 404.html)"
  echo "   then:  platform init && platform up $name      publish changes: platform deploy $name      (docs/static-sites.md)"
}
