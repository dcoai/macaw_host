# 09 — Request plugs {#plug-overview}

<!-- surfex: class orientation -->

## 1. What the plugs are {#plug-holds}

<!-- surfex: class orientation -->

The request plugs are request-level guards that every deployable Macaw-family application used to write for itself, three different ways, implemented once (macaw_compose#34). They were the `macaw_plug` package until it merged into `macaw_host`, keeping their module names, because everyone who used it had `macaw_host` (dco-tek/macaw/macaw#478 decision 6b, #53). They are:
- **the client's address behind trusted proxies:** `Macaw.Plug.ClientIp`, over the address and CIDR handling of `Macaw.Plug.Ip` ([10](10-client-ip.md));
- **rate limiting:** `Macaw.Plug.RateLimit`, a generic cell rate algorithm (GCRA) in ETS, as a function and as a plug, with `Macaw.Plug.RateLimit.Table` owning and sweeping its table ([11](11-rate-limit.md));
- **security headers:** `Macaw.Plug.SecurityHeaders`, a closed Content-Security-Policy, per-response script hashes, the standard headers and a Permissions-Policy by feature, with a Phoenix-compatible preset and a report-only mode to step into it ([12](12-security-headers.md));
- **the session cookie on the app's base path:** `Macaw.Plug.Session`, `Plug.Session` with the cookie's path read from the app's configuration on each request, for an app served below a path prefix ([13 §3](13-base-path.md#host-base-path-session));
- **the proxy's prefix against the base path:** `Macaw.Plug.BasePath`, which records a trusted proxy's `X-Forwarded-Prefix` that differs from the app's base path, for its health check ([13 §5](13-base-path.md#host-base-path-prefix)).

It does not hold an authentication throttle. A request rate per key and exponential backoff after failures are different policies, so the throttle stays in `macaw_auth`, which uses `Macaw.Plug.ClientIp` for its per-address key (macaw_compose#34, owner decision).

## 2. Dependencies {#plug-dependencies}

<!-- surfex: class orientation -->

The plugs need `plug` and `telemetry` (which `plug` itself depends on), both optional dependencies of `macaw_host` ([00 §3](00-overview.md#host-dependencies)), and no Phoenix, Ecto or JSON library (macaw_compose#34). `Macaw.Plug.ClientIp`, `Macaw.Plug.RateLimit`, `Macaw.Plug.SecurityHeaders`, `Macaw.Plug.Session` and `Macaw.Plug.BasePath` are compiled only when Plug is present, as `Macaw.Host.Health.Plug` is; `Macaw.Plug.Ip`, `Macaw.Plug.Fault` and `Macaw.Plug.RateLimit.Table` need neither. None of the composition libraries depends on them.

## 3. Defaults are closed {#plug-closed}

<!-- surfex: class orientation -->

Every option that grants trust or loosens a policy defaults to granting nothing, and a host widens it only by naming what it widens, so every loosening is visible in the host's code:
- **trusted proxies default to none** ([10 §3](10-client-ip.md#plug-client-ip-config)): behind an undeclared proxy every client looks like the proxy, which is wrong but never spoofable;
- **the default policy is closed** ([12 §1](12-security-headers.md#plug-headers-policy)): everything from the app's own origin, nothing inline, nothing evaluated, nothing framed;
- **a directive changes only by naming it** ([12 §2](12-security-headers.md#plug-headers-overrides)), and an inline script is allowed only by its hash, never by `'unsafe-inline'`;
- **a browser feature changes only by naming it** ([12 §9](12-security-headers.md#plug-headers-permissions)), and the milder starting points, the compatible preset and a report-only or absent policy ([12 §7–§8](12-security-headers.md#plug-headers-preset)), are options a host names, never defaults;
- **a rate limiter has no default rate:** `rate:` is required ([11 §2](11-rate-limit.md#plug-rate-new)).

## 4. Where the plugs go {#plug-pipeline}

<!-- surfex: class orientation -->

`Macaw.Plug.ClientIp` runs first, so everything after it (logging, `Macaw.Plug.RateLimit` keyed by address, `macaw_auth`'s throttle) reads the client's address from `conn.remote_ip`:

```elixir
plug Macaw.Plug.ClientIp, trusted_proxies: ["10.0.0.0/8"]
plug Macaw.Plug.RateLimit, id: :site, rate: {10, :second}, burst: 50
plug Macaw.Plug.SecurityHeaders
```

`Macaw.Plug.RateLimit.Table` is started once in the host's supervision tree before any limiter is checked ([11 §5](11-rate-limit.md#plug-rate-table)). `Macaw.Plug.SecurityHeaders` replaces Phoenix's `put_secure_browser_headers`.

## 5. Errors are values {#plug-errors}

A failure is answered as a value, so a caller decides what it means and a host never crashes because an option, a request or a source was wrong (#7, dco-tek/macaw/macaw#243):
- **every public function that can fail on its input** (an option, a setting, a request, a source's answer) answers `{:ok, value}` or `{:error, faults}`, or `:ok`. A fault is `Macaw.Plug.Fault.t()`, `{path, reason, words}`: where it is (`[:csp, 2]`), an atom to match (`:unknown_option`, `:required`, `:invalid`), and the sentence a person reads. Every fault is answered, not the first;
- **a function raises only as the `!` twin** of a value-answering function of the same name and arity: each plug's `config!/1` beside its `config/1`, `Macaw.Plug.RateLimit.new!/2`, `Macaw.Plug.SecurityHeaders.policy!/2` and `permissions_policy!/1`. The twin raises `ArgumentError` with the faults' words, one per line (`Macaw.Plug.Fault.message/1`), exactly where the value form answers an error;
- **a plug's `init/1` answers its `config!/1`:** Plug runs `init/1` where the pipeline is built (at compile time, for a compiled pipeline), so bad options fail there, naming every fault, and never on a request;
- **nothing raises on input a request or a source controls,** implicit raises included: an `X-Forwarded-For` header of any bytes ([10 §1.1](10-client-ip.md#plug-ip-parse)), a dynamic proxy list answering any term ([10 §3](10-client-ip.md#plug-client-ip-config)), an option `config/1` accepted, which Plug would refuse on a response (a line break in a header, [12 §6](12-security-headers.md#plug-headers-standard));
- **a callback a host supplies may raise** (`:key`, `:on_limit` and `:now` in `Macaw.Plug.RateLimit`, a dynamic proxy list's function). The plug doesn't catch it: a raise is never caught with `try`/`rescue`.

What still raises, and why it isn't input: `Macaw.Plug.RateLimit.check/3` without the table running ([11 §3](11-rate-limit.md#plug-rate-check)), which is the host's supervision tree; and a function given an argument outside its declared type (a non-binary script body), which is code calling it wrongly.

**The guard:** `ci/raises.exs`, the family's copy, fails CI on any `raise`, `throw` or `exit` in `lib/` that `ci/raises_allowlist.exs` doesn't list with its class and reason, and on an entry that matches no raise ([00 §6](00-overview.md#host-errors)). Every plug's entry there is a `!` twin (class `:bang`).

```test:errors-config-values
property: each plug's config/1, over generated malformed options, answers {:ok, config} or {:error, faults} with every fault a {path, reason, words}, and never raises; config!/1 raises ArgumentError with Fault.message(faults) exactly where config/1 answers {:error, faults}
```

```test:errors-request-input
property: ClientIp.call/2 behind a trusted proxy, over generated X-Forwarded-For bytes and dynamic proxy-list answers of any term, never raises and sets remote_ip to an address
```

```test:errors-value-twins
RateLimit.new/2, SecurityHeaders.policy/2 and permissions_policy/1 answer {:error, faults} at the right paths where new!/2, policy!/2 and permissions_policy!/1 raise ArgumentError with those faults' words, and answer {:ok, value} where the twin answers value
```

The CI scripts these chapters' guards run are macaw_host's own vendored copies ([00 §5](00-overview.md#host-vendored)).
