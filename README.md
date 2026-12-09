<img src="brand/logo/macaw_scarlet.svg" alt="The Macaw logo, a scarlet macaw in flight" width="128">

# macaw_host

> **This software is a very early release, and not ready for general use.**

Public home: [github.com/dcoai/macaw_host](https://github.com/dcoai/macaw_host) · Docs: [hexdocs.pm](https://hexdocs.pm/macaw_host)

Host glue for deployable Phoenix apps, implemented once for the Macaw family's host applications (dco-tek/macaw_compose#33). It is the "deployable containers" pattern's application side: everything a host holds lives in one data directory, app configuration is a literal map on it, and secrets the system can generate are generated there.

| Module | What it does |
|---|---|
| `Macaw.Host.Config` | settings declared once, resolved env var > `config.exs` > default, every fault named at once; `put!`/`delete!` for `<app>-ctl config` |
| `Macaw.Host.Config.Literal` | the literal `config.exs`: parsed, never evaluated, no atoms made; atomic 0600 writes |
| `Macaw.Host.Secrets` | generated secrets: 64 bytes, 0600 before any secret is written, mode checked on every read, restorable |
| `Macaw.Host.Release` | the ctl's `eval`/`rpc` entry points: arguments as JSON in `<PREFIX>_CTL_ARGS`, one JSON object per output line; `migrate`, `config list/get/set/unset`, `status` |
| `Macaw.Host.Health` | named checks in one report shape; `Macaw.Host.Health.Plug` serves it, `200` or `503` |
| `Macaw.Host.Build` | `use Macaw.Host.Build, otp_app: :my_app`: the build's SHA and version, fixed when the app compiles |
| `Macaw.Host.Ctl` | generates the app's `<app>-ctl` from the generic modules in `priv/ctl/`, the `:ctl` description in its `mix.exs` (`Macaw.Host.Ctl.Description`) and its own `Ctl.AppCommands`; `mix macaw.host.ctl` writes it, `--check` fails CI when the committed script differs |
| `Macaw.Host.Ctl.Recorder` | the stand-in for a generated script's `Ctl.World`, so an app's tests assert every command's exact docker argv without docker |
| `Macaw.Plug.ClientIp`, `Macaw.Plug.Ip` | the client's address behind trusted proxies, by the right-most-untrusted rule; addresses and CIDRs compiled once |
| `Macaw.Plug.RateLimit`, `Macaw.Plug.RateLimit.Table` | rate limiting by GCRA, keyed by client (an IPv6 client by its /64), with the table that holds and sweeps the buckets |
| `Macaw.Plug.SecurityHeaders` | a closed-by-default content security policy and the security headers, built once at `init/1`, inline scripts allowed by hash |
| `Macaw.Host.BasePath`, `Macaw.Plug.Session`, `Macaw.Plug.BasePath` | an app served below a path prefix: the `:base_path` setting, the endpoint's config, the session cookie on that path, and a health warning when the proxy's prefix differs |
| `Macaw.Plug.Fault` | a plug's fault, `{path, reason, words}`, answered as a value |

## Serving below a path prefix

An app behind a proxy that mounts it at a path (`http://host/kids/`) and strips the prefix routes as it always did, but every URL it writes must carry the prefix. Five steps, each in [spec/13](https://github.com/dcoai/macaw_host/blob/main/spec/13-base-path.md):

1. **Declare the setting** among the app's settings: `{:base_path, :base_path, nil}`. `nil` serves at the root; on a host, `<app>-ctl config set base_path '"/kids"'` (a string, quoted), or the env var `<PREFIX>_BASE_PATH=/kids`. A wrong shape (`kids`, `/kids/`) stops the boot, named.
2. **Put it in the endpoint**, in its `init/2`, so `~p` paths, static paths, redirects and LiveView all carry it:

   ```elixir
   def init(_key, config),
     do: Macaw.Host.BasePath.endpoint_config(config, Macaw.Host.Config.get(:my_app, :base_path))
   ```

3. **Put the session cookie on it**, in place of `plug Plug.Session, @session_options`, so apps sharing a host don't receive each other's sessions:

   ```elixir
   plug Macaw.Plug.Session, Keyword.put(@session_options, :base_path, {:my_app, :base_path})
   ```

4. **Point the socket at it.** In the root layout, `<meta name="base-path" content={Macaw.Host.Config.get(:my_app, :base_path) || ""} />`; in `app.js`:

   ```javascript
   const basePath = document.querySelector("meta[name='base-path']")?.content ?? ""
   const liveSocket = new LiveSocket(basePath + "/live", Socket, {params: {_csrf_token: csrfToken}})
   ```

5. **Check the proxy agrees**, so a wrong mount or setting shows in `<app>-ctl status` and `/healthz` as a warning rather than as broken links:

   ```elixir
   plug Macaw.Plug.BasePath, base_path: {:my_app, :base_path}, trusted_proxies: ["10.0.0.0/8"]
   # among the health process's checks:
   prefix: fn -> Macaw.Plug.BasePath.health({:my_app, :base_path}) end
   ```

**A path is not a security boundary.** Apps on one host share an origin: script in one can read another's cookies that aren't `HttpOnly`, its storage and its pages, so a cross-site scripting hole in one app reaches all of them. The cookie path keeps each app from receiving the others' sessions; it isolates nothing. Apps that must be isolated from each other need separate host names.

Part of [Macaw](https://github.com/dcoai/macaw) (spec/00 §4, host libraries).

From Hex:

```elixir
{:macaw_host, "~> 0.4.1"}
```
