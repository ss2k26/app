# Centrifugo for several apps (Laravel, Go)

One Centrifugo (`stacks/tools/centrifugo`), **one namespace per app**. A channel is `namespace:name`, e.g. `shop:user-42`, `crm:user-42`.

> **A namespace separates names, it is not a security boundary.** All apps share the same API key and token secret, so a leaked
> app can publish to, or issue tokens for, the channels of every other app. Fine for your own apps; for a client's or a third
> party's app run a separate Centrifugo.

## 1. Declare the namespaces
`stacks/tools/centrifugo/.env` (one JSON line, keep the single quotes):
```env
CENTRIFUGO_NAMESPACES='[{"name":"shop"},{"name":"crm","history_size":50,"history_ttl":"10m"}]'
CENTRIFUGO_ALLOWED_ORIGINS=https://shop.mysite.test https://crm.mysite.test
```
Apply: `bin/platform up centrifugo`. A channel in an undeclared namespace is rejected with `unknown channel`.

## 2. Settings in each app
```env
CENTRIFUGO_API_URL=http://centrifugo.app:9000/api
CENTRIFUGO_API_KEY=...         # same as the stack
CENTRIFUGO_TOKEN_SECRET=...    # same as the stack
CENTRIFUGO_NAMESPACE=shop      # different per app
```
* Laravel: the app `.env`; the PHP stack `.env` also needs `PHP_APPS_NETWORK=apps` (then `bin/platform up <app> -- --force-recreate`).
* Go: `htdocs/<app>/app.env`; the Go template is already on the `apps` network.

Prefix user ids with the namespace too (`shop:42`): user 42 of `shop` and user 42 of `crm` are different people.

## 3. Laravel
```bash
composer require firebase/php-jwt
```
`config/services.php`:
```php
'centrifugo' => [
    'url'       => env('CENTRIFUGO_API_URL'),
    'key'       => env('CENTRIFUGO_API_KEY'),
    'secret'    => env('CENTRIFUGO_TOKEN_SECRET'),
    'namespace' => env('CENTRIFUGO_NAMESPACE'),
],
```
`routes/web.php` (token for the signed-in user):
```php
use Firebase\JWT\JWT;
use Illuminate\Support\Facades\Route;

Route::middleware('auth')->get('/centrifugo/token', function () {
    $c = config('services.centrifugo');
    $ns = $c['namespace'];

    return ['token' => JWT::encode([
        'sub'      => "$ns:".auth()->id(),
        'exp'      => time() + 600,
        'channels' => ["$ns:user-".auth()->id()],
    ], $c['secret'], 'HS256')];
});
```
Publish:
```php
use Illuminate\Support\Facades\Http;

$c = config('services.centrifugo');

$res = Http::withHeaders(['X-API-Key' => $c['key']])->timeout(5)->post($c['url'].'/publish', [
    'channel' => $c['namespace'].':user-'.$userId,
    'data'    => ['message' => 'New order'],
])->throw();

// Centrifugo answers 200 with an "error" field when the publish is refused
if ($res->json('error')) {
    throw new RuntimeException('centrifugo: '.$res->json('error.message'));
}
```

## 4. Go
Uses `github.com/golang-jwt/jwt/v5`.
```go
package realtime

import (
    "bytes"
    "context"
    "encoding/json"
    "fmt"
    "net/http"
    "os"
    "time"

    "github.com/golang-jwt/jwt/v5"
)

// Token signs a connection token that subscribes the user to their own channel.
func Token(userID string) (string, error) {
    ns := os.Getenv("CENTRIFUGO_NAMESPACE")
    return jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
        "sub":      ns + ":" + userID,
        "exp":      time.Now().Add(10 * time.Minute).Unix(),
        "channels": []string{ns + ":user-" + userID},
    }).SignedString([]byte(os.Getenv("CENTRIFUGO_TOKEN_SECRET")))
}

var client = &http.Client{Timeout: 5 * time.Second}

// Publish sends data to the user's channel.
func Publish(ctx context.Context, userID string, data any) error {
    body, err := json.Marshal(map[string]any{
        "channel": os.Getenv("CENTRIFUGO_NAMESPACE") + ":user-" + userID,
        "data":    data,
    })
    if err != nil {
        return err
    }
    req, err := http.NewRequestWithContext(ctx, http.MethodPost, os.Getenv("CENTRIFUGO_API_URL")+"/publish", bytes.NewReader(body))
    if err != nil {
        return err
    }
    req.Header.Set("X-API-Key", os.Getenv("CENTRIFUGO_API_KEY"))
    res, err := client.Do(req)
    if err != nil {
        return err
    }
    defer res.Body.Close()
    if res.StatusCode != http.StatusOK {
        return fmt.Errorf("centrifugo: status %d", res.StatusCode)
    }
    // 200 with an "error" field means the publish was refused
    var out struct {
        Error *struct {
            Message string `json:"message"`
        } `json:"error"`
    }
    if err := json.NewDecoder(res.Body).Decode(&out); err != nil {
        return err
    }
    if out.Error != nil {
        return fmt.Errorf("centrifugo: %s", out.Error.Message)
    }
    return nil
}
```

## 5. Browser (both)
```bash
npm install centrifuge
```
```js
import { Centrifuge } from 'centrifuge';

const getToken = async () => {
  const res = await fetch('/centrifugo/token', { credentials: 'include' });
  if (!res.ok) throw new Error(`token: ${res.status}`);
  return (await res.json()).token;
};

const c = new Centrifuge('wss://centrifugo.mysite.test/connection/websocket', { getToken });
c.on('publication', (ctx) => console.log(ctx.channel, ctx.data));
c.connect();
```
The Go app needs its own `GET /centrifugo/token` route, behind its login, returning `{"token": "..."}`.
An app with a Content-Security-Policy also needs the `wss://` host in `connect-src`.
