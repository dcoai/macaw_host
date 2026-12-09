# 13 — Serving below a path prefix {#host-base-path}

<!-- surfex: class chapter-intro -->

An app can be served below a path prefix, behind a proxy that mounts it there (#58). On one internal host, each app sits at its own path behind Collpa's proxy backend: `http://cn2/kids/` is one app, `/snow` another. The proxy strips the prefix and sends `X-Forwarded-Prefix` (collpa#334), and it doesn't rewrite bodies. A request for `/kids/x` therefore reaches the app as `/x`, so its routes match as they always did, but every URL it writes must carry `/kids`, or the browser leaves the app.

A plug that follows the header on each request can't do this. Phoenix takes the prefix from the endpoint's configured `url: [path: …]`, which it turns into the endpoint's `script_name` at boot, and three things depend on it: `~p` paths, `static_path`, `static_url` and `url`; LiveView, which strips `script_name` from a join's URL before routing it; and the socket URL in the app's JavaScript. So the prefix is **configuration, one setting**, and macaw_host holds it once for every app rather than each app solving it alone.

## 1. The setting {#host-base-path-setting}

A base path is `nil`, the root, or `/` followed by one or more **segments** joined by single slashes: each segment is letters, digits, `-`, `.`, `_` and `~` (RFC 3986's unreserved characters, so it needs no escaping), and neither `.` nor `..`. There is no trailing slash. `/kids` and `/apps/kids` are base paths.

`Macaw.Host.BasePath.check/1` answers `{:ok, path}`, or `{:error, why}` naming the first thing wrong:
- `"must start with /"` (`kids`);
- `"must not end with /"` (`/kids/`);
- `"has an empty segment (//)"` (`/a//b`);
- `"has a . or .. segment"` (`/a/../b`);
- `"has \"?\", outside letters, digits, -, ., _ and ~"`, naming the character (`/a?b`, `/a b`, `/%61`);
- `"is the root: leave it unset (nil) to serve at the root"` (`/`), since the root has one spelling, `nil`;
- `"must be nil or a path such as /app"`, for anything not a string or `nil`.

```test:base-path-check
nil, /kids, /apps/kids and /a-b.c_d~e/F9 are accepted as they are; kids, /kids/, /a//b, /a/../b, /a?b, /a b, /%61, / and :kids are each refused with the fault that names them
```

**It is a setting type,** `:base_path` ([01 §2](01-config.md#host-config-types)): an app declares `{:base_path, :base_path, nil}` among its settings, and it resolves like every other, env var > `config.exs` > default ([01 §3](01-config.md#host-config-resolve)). From the file it is checked by `check/1`; from an env var (`Macaw.Host.BasePath.cast/1`) the text is trimmed and empty is `nil`. A wrong value fails the load at boot with the others, named. On a host, `<app>-ctl config set base_path '"/kids"'` sets it, a string quoted as every string setting is.

```test:base-path-type
Types.check/2 and cast/2 of :base_path answer as check/1 does, cast trimming and taking "" as nil; describe/1 is "nil or a path such as /app"; resolved, the default is nil, an env var wins over the file, and a file value /kids/ is a fault naming base_path and "must not end with /"
```

## 2. The endpoint {#host-base-path-endpoint}

`Macaw.Host.BasePath.endpoint_config(config, path)` answers the endpoint's config with the base path in it, `{:ok, config}`:
- **`url[:path]` is set,** keeping the rest of `url` (host, port, scheme) and its order; a config with no `url` gets `url: [path: path]`;
- **`static_url[:path]` is set only where the config has a `static_url`** (static files on another host, a CDN). Without one, Phoenix builds static paths and URLs from `url`, so they follow it. Setting a `static_url` here would replace `url` for them, host and all: Phoenix reads a `static_url` that is set instead of `url`, not merged with it;
- **`nil` leaves the config as it is;**
- a path `check/1` refuses is `{:error, "base path <path inspected> <why>"}`, never a raise ([00 §6](00-overview.md#host-errors)).

It answers what an endpoint's `init/2` callback answers, so it can be that callback's body:

```elixir
def init(_key, config),
  do: Macaw.Host.BasePath.endpoint_config(config, Macaw.Host.Config.get(:my_app, :base_path))
```

```test:base-path-endpoint
with url [host: "cn2", port: 80]: nil keeps the config; /kids gives url [host: "cn2", port: 80, path: "/kids"], other keys untouched; [] gives url [path: "/kids"]; a config with a static_url gets its path too, its host and scheme kept; /kids/ is {:error, "base path \"/kids/\" must not end with /"}
```

```test:base-path-values
property: check/1, cast/1 and endpoint_config/2 answer {:ok, _} or {:error, _} for any term or text, never raising
```

## 3. The session cookie {#host-base-path-session}

Apps served below path prefixes on one host share an origin. `Plug.Session` sets its cookie on `/` unless told otherwise, so on that host every app's session cookie would go to every other app. On the base path it goes to its own app only.

An endpoint builds its plugs when it compiles, but the base path is read at runtime, from the app's configuration. So **`Macaw.Plug.Session`** is `Plug.Session` with the cookie's `:path` read on each request:

```elixir
plug Macaw.Plug.Session, Keyword.put(@session_options, :base_path, {:my_app, :base_path})
```

- **`:base_path`** is `{app, setting}`, read with `Macaw.Host.Config.get/2` on each request (a `:persistent_term` read). `nil`, the root, is the path `/`.
- Every other option is `Plug.Session`'s, which needs `:store` and `:key`. **`:path` is refused,** since the base path sets it.
- `Macaw.Plug.Session.config/1` answers `{:ok, config}` or `{:error, faults}` naming every option that is wrong, each a `Macaw.Plug.Fault` ([09 §5](09-plugs.md#plug-errors)): a missing or malformed `:base_path` (`{app, setting}`), `:store` (a module or `:cookie`) or `:key` (a cookie name), and a `:path`. `config!/1` is its twin.
- **`init/1` initializes `Plug.Session` once,** from `config!/1`'s options, so a store option `Plug.Session` refuses (the cookie store without `:signing_salt`) fails where the pipeline is built, in `Plug.Session`'s words, not on every request. `call/2` puts the path in that config's cookie options and runs `Plug.Session`.
- LiveView reads the session from the cookie by its name and store, so `@session_options` for the socket's `connect_info` stays as it was.

**A path is not a security boundary.** Apps on one host share an origin: script in one can read another's cookies that aren't `HttpOnly`, its storage, and its pages, so a cross-site scripting hole in one app reaches all of them. The cookie path keeps each app from *receiving* the others' sessions; it isolates nothing. Apps that must be isolated from each other need separate host names.

```test:session-cookie-path
a request through the plug that writes the session, in an app whose base_path is /kids, sets the cookie with path /kids (in resp_cookies and the set-cookie header); in an app at the root, path /
```

```test:session-config
config/1 with no options names :base_path, :store and :key as required; with a string base_path, a string store, an empty key and a :path, each invalid; options that aren't a keyword list are one fault; good options answer the config; config!/1 raises the faults' words
```

```test:session-init-store
init/1 with the cookie store and no :signing_salt raises Plug.Session's ArgumentError naming it; with good options it answers Plug.Session's initialized config and the base path's place
```

## 4. The socket URL {#host-base-path-socket}

<!-- surfex: class adopter-rule -->

The LiveView socket's URL is written in the app's JavaScript, which the base path never reaches on its own. The root layout carries it, and `app.js` reads it:

```heex
<meta name="base-path" content={Macaw.Host.Config.get(:my_app, :base_path) || ""} />
```

```javascript
const basePath = document.querySelector("meta[name='base-path']")?.content ?? ""
const liveSocket = new LiveSocket(basePath + "/live", Socket, {params: {_csrf_token: csrfToken}})
```

That is the only change an app makes in its JavaScript. The content is a base path or empty, and a base path is letters, digits, `-`, `.`, `_`, `~` and `/` (§1), so it needs no escaping in the attribute or the URL. macaw_host provides no function component for the line, which would make it depend on Phoenix LiveView.

## 5. The proxy's prefix {#host-base-path-prefix}

The proxy sends the prefix it stripped as `X-Forwarded-Prefix`. When that differs from the app's base path, every URL the app writes leaves it: the proxy's mount or the app's config is wrong. **`Macaw.Plug.BasePath`** compares the two on each request and records a mismatch, and its health check reports it, so the mismatch shows in `<app>-ctl status` and `/healthz` instead of as quietly broken pages:

```elixir
plug Macaw.Plug.BasePath, base_path: {:my_app, :base_path}, trusted_proxies: ["10.0.0.0/8"]

Macaw.Host.Health.report(prefix: fn -> Macaw.Plug.BasePath.health({:my_app, :base_path}) end)
```

- **The header is read only from a trusted proxy:** the socket peer must be one of `:trusted_proxies`, the same option, the same compiled list and the same dynamic form as `Macaw.Plug.ClientIp`'s ([10 §3](10-client-ip.md#plug-client-ip-config)), asked through `Macaw.Plug.ClientIp.trusted/1`. Anyone else could send the header. A request without it, or from anyone else, is not compared.
- **It never changes routing:** the conn passes on as it came, `path_info` and `script_name` untouched. The proxy has already stripped the prefix; the base path is the endpoint's (§2).
- **The root is `nil` on both sides:** a proxy at the root sends `""` or `/`, and both match an unset base path. A health message calls it "the root".
- **A matching request writes nothing.** A mismatch is recorded, in `:persistent_term` under `{Macaw.Plug.BasePath, {app, setting}}`, only when it differs from the one recorded, and logged once then at warning. However often a proxy sends the same wrong prefix, that is one write and one log line. The record stays until the app restarts, which a corrected base path needs anyway.
- **`Macaw.Plug.BasePath.health/1`** of `{app, setting}` is `:ok`, or `{:warn, "a trusted proxy sent X-Forwarded-Prefix <sent>, but <setting> is <configured>"}`: a warning, so the app stays healthy ([04 §1](04-health.md#host-health-checks)). Its pages work where they are reached directly; it is the proxy's links that break.
- `Macaw.Plug.BasePath.config/1` answers `{:ok, config}` or `{:error, faults}` naming a missing or malformed `:base_path`, `Macaw.Plug.ClientIp`'s faults for `:trusted_proxies`, and any other option; `config!/1` is its twin, which `init/1` answers ([09 §5](09-plugs.md#plug-errors)).

```test:prefix-health
an app at /kids is :ok before any request and after a trusted proxy sends /kids; after /kid, a warning is logged naming both and health/1 is {:warn, "a trusted proxy sent X-Forwarded-Prefix \"/kid\", but base_path is \"/kids\""}; an app at the root is :ok after "/" and "", and warns "… \"/snow\", but base_path is the root" after /snow
```

```test:prefix-trust
a different prefix from an untrusted peer leaves health :ok, and the conn passes on unhalted with path_info and script_name as they came; a trusted request with no header leaves it :ok; a dynamic trusted_proxies is asked as ClientIp asks it
```

```test:prefix-writes-once
fifty matching requests write no record; fifty sending the same wrong prefix write it once and log it once
```

```test:prefix-config
config/1 with no base_path, an unknown option and a trusted_proxies entry ClientIp refuses names all three; a string base_path is invalid; good options answer the config with the compiled trust; config!/1 raises the faults' words
```
