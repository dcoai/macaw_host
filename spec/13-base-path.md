# 13 — Serving below a path prefix {#host-base-path}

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
