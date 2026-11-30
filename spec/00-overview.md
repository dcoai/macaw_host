# 00 — Overview {#host-overview}

## 1. What macaw_host holds {#host-holds}

<!-- surfex: class orientation -->

Every deployable project carried the same host-side code, implemented by hand, and the copies had drifted, security fixes included: seven literal-config readers, eight `secret_key_base` generators, seven release modules, four health endpoints, five build-info copies and nine control scripts in three generations (macaw_compose#33). `macaw_host` implements them once:
- **configuration:** the literal `config.exs` on the data volume, parsed and never evaluated, settings resolved env var > file > default ([01](01-config.md));
- **secrets** the system generates itself, kept 0600 in the data directory ([02](02-secrets.md));
- **release entry points** for the control script: one protocol for arguments and answers, `migrate`, the config commands and `status` ([03](03-release.md));
- **health:** named checks in one report shape, and a plug that serves it ([04](04-health.md));
- **build info:** the build's SHA and version, fixed at the app's compile time ([05](05-build.md));
- **the `<app>-ctl` generator:** the single-file host control script, generated from generic modules, the app's description and its own commands ([06](06-ctl-generator.md), [07](07-ctl-script.md), [08](08-ctl-commands.md));
- **request plugs** under their own names, `Macaw.Plug.*`: the client's address behind trusted proxies, rate limiting, and a strict Content-Security-Policy with the standard security headers ([09](09-plugs.md), [10](10-client-ip.md), [11](11-rate-limit.md), [12](12-security-headers.md)). They were the macaw_plug package, which merged in here because everyone who used it had macaw_host (dco-tek/macaw/macaw#478 decision 6b, #53).

Backups of the data directory and database were part of the proposal and left this release: two adopters on two database stacks, filed later as Research (macaw_compose#33, owner decision).

`macaw_host` sits outside the composition model: `macaw_layers`, `macaw_data`, `macaw_compose` and `macaw_live` never depend on it ([macaw_compose 00 §4](https://github.com/dcoai/macaw/blob/main/spec/00-overview.md#overview-packaging)). It is on Hex since v0.1.4 (macaw#155). v0.2.0 adds what Collpa needs to adopt the config commands and the generated script safely (macaw_host#1): custom setting types that show their own values, `config set KEY @FILE`, the terminal reached by path, and app hooks for validation, seeds and status lines. Before Hex it was released by git tag (v0.1.2: `compare/2` marks the end of either text and no longer crashes on a missing final newline, macaw_compose#65; v0.1.1: the fixes of macaw_compose#70, each with a test of its failing path).

## 2. The deployable-containers pattern {#host-pattern}

<!-- surfex: class orientation -->

A deployable app ships a container image and a host-side control script, `<app>-ctl`, and every such app is run the same way. `macaw_host` is the pattern's implementation: the library half runs inside the app's release (01–05), and the generator emits the host half (06–08).

### 2.1 The data directory {#host-data-dir}

<!-- surfex: class orientation -->

Everything a host holds for an app lives in one data directory:

```
<data_dir>/            owned by the host user
├── <app>.conf         host settings only (KEY=value, 0600)
└── data/              bind-mounted into the container; owned by the image's user
    ├── config.exs     app config (a literal map, never evaluated)
    ├── secret_key_base
    └── …              database, files, …
```

- **Host settings vs app config.** `<app>.conf` holds only what docker needs to run the container: IMAGE, TAG, NAME, PORT, NETWORK and DOCKER_RUN_ARGS, plus any host settings the app declares ([07 §5](07-ctl-script.md#host-script-env)). Everything the application itself uses is app config, in `data/config.exs`, owned by the app, traveling and backed up with the data ([01](01-config.md)).
- **Secrets the system can generate are not settings.** The app generates them on first boot into `data/` ([02](02-secrets.md)); an explicit env var still wins. The host never holds a secret it must not lose.
- **The script names the directory in one line:** `@data_dir`, in `Ctl.Home`, the script's first module ([07 §2](07-ctl-script.md#host-script-home)).

### 2.2 Who does what {#host-split}

<!-- surfex: class orientation -->

- The **app** declares its settings and loads them at boot with `Macaw.Host.Config`, generates its secrets with `Macaw.Host.Secrets`, delegates its release module's `config/0` and `status/0` to `Macaw.Host.Release`, builds its health report with `Macaw.Host.Health`, and stamps its build with `Macaw.Host.Build`.
- The **script** runs the container, edits the host settings itself, and asks the app (in a throwaway container, or the running one) for everything about app config and health, through `Macaw.Host.Release`'s protocol ([03 §1](03-release.md#host-release-protocol)).
- What an adopting app's image and CI must provide is in [08 §10](08-ctl-commands.md#host-cmd-adopter).

## 3. Dependencies {#host-dependencies}

- **Runtime:** OTP and Elixir's standard library only (`:logger`, `:crypto`, `:eex`). `JSON` is Elixir's own, so **Elixir 1.18 or newer** is required, and nothing adds a JSON library.
- **Optional:** `plug` (for `Macaw.Host.Health.Plug` and the plugs of [10](10-client-ip.md)–[12](12-security-headers.md), each compiled only when Plug is present), `telemetry` (for `Macaw.Plug.ClientIp`'s event, beside plug, which brings it) and `ecto_sql` (for `Macaw.Host.Release.migrate/1`, `Macaw.Host.Health.database/1` and `Macaw.Host.Health.migrations/1`, which need it at call time) (macaw_compose#33, owner decision).
- **Development and test only:** `surfex`, which keeps the spec, tests and code aligned (macaw_compose spec/00 §4.1).
- **Test only:** `stream_data`, and `ecto_sqlite3` for the database checks (`Macaw.Host.Health.database/1`, `Macaw.Host.Health.migrations/1` and `Macaw.Host.Release.migrate/1` run against a real SQLite repo).
- **The application** starts one process, a `Task.Supervisor` named `Macaw.Host.Health.Tasks`, under which health checks run ([04 §2](04-health.md#host-health-isolation)).

## 4. Documentation {#host-docs}

**Every function `macaw_host`'s documentation names as `Module.fun/arity` exists,** whether it is `macaw_host`'s own or the generated script's (`Ctl.…`), so a doc never points a reader at a function that isn't there (`Config.show/2`, when it is `show/1`).

```test:doc-refs
every Module.fun/arity named in a moduledoc or a function's doc of the macaw_host application exists, as a function or a macro
```

## 5. Vendored CI scripts {#host-vendored}

**The family's CI scripts are vendored, and a drifted copy fails** (#29, as macaw_layers#38, macaw_plug#8 and macaw_data#165). `ci/advisories.exs`, `ci/raises.exs`, `ci/release_guard.exs`, `ci/rules.exs`, `ci/spec_links.exs` and `ci/stress.exs` are copied byte for byte from claude-tools' `macaw_ci/`, the family's reference, because CI can't reach it. A copy drifts two ways, and each is caught where it can be seen:
- **edited here:** `ci/vendored_manifest.exs` holds each copy's SHA-256 as vendored, and CI's `vendored` job (`elixir ci/vendored.exs`) fails on a listed copy that is missing or differs from its hash, and on a manifest that lists none;
- **left behind:** a reference that moved on is seen only where the reference is, so `mix hex.publish` first runs `elixir ci/vendored.exs --reference` (the reference at `$MACAW_CI_REFERENCE`, else `~/Projects/claude-tools/macaw_ci`, resolved by the script, never written in `mix.exs`), before the release guard. A family script not vendored, a vendored one the family dropped and a copy unlike the reference's each stop the release, naming the file, and so does a reference that isn't there: never a skipped check.

`elixir ci/vendored.exs --vendor` copies the reference in and rewrites the manifest, so the manifest is never edited by hand. `ci/vendored.exs` is macaw_data's script, copied here, not a family copy.

```test:host-vendored-checks
this library's copies are the ones its manifest names and the manifest lists every family script; --vendor writes copies and a manifest both checks pass; an edited copy, a missing one and an empty manifest fail in CI; at a release a reference that moved on, gained a script or dropped one fails, and an absent reference fails
```

## 6. Errors are values {#host-errors}

**A failure is a value** (#28, dco-tek/macaw/macaw#243). A caller decides what a failure means, and a host never crashes because a document, a setting or a source was wrong:
- every public function that can fail on its input (a configuration file, a setting, the ctl's arguments, a secret's file, a `:ctl` description, an app's commands) answers `{:ok, value}`, `:ok` or `{:error, faults}`;
- a function raises only as the **`!` twin** of a value-answering function of the same name and arity, raising `ArgumentError` with its twin's words exactly where the twin answers an error. They are kept where a caller wants the raise by name: `Macaw.Host.Config.load!/3` and `Macaw.Host.Secrets.ensure!/3`, which a host calls at boot (a boot-time configuration, class d), and `Macaw.Host.Config.Literal.read!/1`, `parse!/2` and `write!/3`, `Macaw.Host.Secrets.put!/3` and `Macaw.Host.Ctl.Description.new!/2`, beside their value forms. `Macaw.Host.Ctl.generate/2` answers a value and has no twin;
- nothing raises, throws or exits on input a document, a viewer or a source controls, an implicit raise included (`Map.fetch!/2`, a failed match, a parser message of an unexpected shape);
- **the exceptions are listed, each with its class and reason,** in `ci/raises_allowlist.exs`: the `!` twins (`:bang`); the Mix task's `Mix.raise/1`, how a command-line task fails, its logic beneath answering values (`:mix_task`); and the raises no input can reach (`:invariant`): `Macaw.Host.Config.get/2` and `source/2` of a name the app's own code didn't declare, and `Macaw.Host.Health.report/3`'s `extra` setting `:healthy` or `:checks` and `to_wire/1` of a map that isn't a report, which only the app's own code can pass. Nothing is caught with `try`/`rescue`: a health check that raises is isolated by its process ([04 §2](04-health.md#host-health-isolation)).

**The guard:** CI's `raises` job runs the family's `ci/raises.exs` (vendored, §5), which reads `lib/**/*.ex` and fails on a `raise`, `throw`, `exit`, `:erlang.error` or `Mix.raise` outside the allowlist, on an entry whose class doesn't hold (a `:bang` with no value twin, a `:mix_task` outside `Mix.Tasks`), and on an entry that matches no raise. It sees explicit calls only: implicit raises are the property's job.

```test:host-errors-guard
lib/ passes ci/raises.exs against ci/raises_allowlist.exs; a planted raise outside the list and an entry naming a function that no longer raises each fail, named
```

```test:host-errors-twins
Config.load/3, Literal.read/1, parse/2 and write/3, Secrets.ensure/3 and put/3, and Description.new/2 answer {:error, faults} (a broken or unreadable file, a bad environment, an unwritable directory, a 0640 secret, an empty secret, a missing :port) where load!/3, read!/1, parse!/2, write!/3, ensure!/3, put!/3 and new!/2 raise ArgumentError with those words, and answer the value where the twin returns it; generate/2 answers {:error, ":ctl is missing :port"}; config set and Config.delete!/3 over a directory that can't be written answer "cannot write …"
```

```test:host-errors-properties
property: over generated malformed text, argv, file maps, environments and :ctl descriptions, Literal.parse/2, parse_value/2 and read/1, Config.load/3 and resolve/4, Release.config_command/5, Description.new/2 and Ctl.app_commands/1 each answer a value and never raise; it passes over 40 seeds
```
