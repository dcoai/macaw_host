# Changelog

## v0.4.1 (2026-12-09)

Additive, so a patch: nothing a host calls changes, and a host on `~> 0.4.0` takes it as it is. What the apps moving behind Collpa's path proxy need (milestone "Apps behind Collpa"): serving below a path prefix, and a rate-limit check that takes no slot. The README's new section, "Serving below a path prefix", has the five adoption steps (#64).

- **New: a base path, so an app can be served below a path prefix behind a proxy that strips it** (#61, #58, spec/13). The setting type `:base_path` (`nil` the root, or `/segment[/segment…]`, each wrong shape refused by name at boot) and `Macaw.Host.BasePath.endpoint_config/2`, which puts it in the endpoint's `url[:path]` (and `static_url[:path]` only where the app set a `static_url`), answering what an endpoint's `init/2` answers.
  - **`Macaw.Plug.Session`** (#62, spec/13 §3): `Plug.Session` with the cookie on the base path, read from the app's configuration on each request (`base_path: {app, setting}`), so apps sharing a host don't receive each other's sessions. `Plug.Session` is initialized once, where the pipeline is built. A path is not a security boundary: apps on one host share an origin.
  - The socket URL (spec/13 §4): a `<meta name="base-path">` line in the root layout and the `LiveSocket` URL built from it in `app.js`.
  - **`Macaw.Plug.BasePath`** (#63, spec/13 §5): a trusted proxy's `X-Forwarded-Prefix` that differs from the base path is recorded (once per distinct mismatch, logged then) and `Macaw.Plug.BasePath.health/1` reports it as a warning. It never changes routing. `Macaw.Plug.ClientIp.trusted/1` answers a config's trusted proxies as the plug uses them, so both plugs trust alike.
- **New: `Macaw.Plug.RateLimit.peek/3`, what `check/3` would answer at `now`, taking no slot** (#60, #57, spec/11 §3). `:ok` or `{:error, seconds_to_wait}`, the same seconds, from one lookup with no write. A host can then count only failures with `check/3` and refuse a key over its limit on every request with `peek/3`, on one limiter (snow-removal-tracker-ex#372), without reading the table's rows. `check/3` answers as before; the two now decide in one function.
- The health process's cost test counts what its claim says: each check runs 100 times without the process and once through it, and only the caller's and the health process's reductions are bounded, never the node's, which a loaded CI runner inflated to a failure (#59, #55, spec/04 §4).

## v0.4.0 (2026-12-02)

Breaking, so a minor bump: errors are values, and the request plugs move in from macaw_plug under their own names (dco-tek/macaw/macaw#478), so a host that took macaw_plug takes macaw_host instead. Each entry names what a caller changes.

- The README lists the `Macaw.Plug.*` modules (#56).

- **The request plugs move in from macaw_plug, under their own names** (#54, #53, dco-tek/macaw/macaw#478 decision 6b, spec/09–12). `Macaw.Plug.ClientIp`, `Macaw.Plug.RateLimit` (with `Macaw.Plug.RateLimit.Table`), `Macaw.Plug.SecurityHeaders`, `Macaw.Plug.Ip` and `Macaw.Plug.Fault` are now macaw_host's, along with their tests and spec chapters (09 the plugs, 10 the client address, 11 rate limiting, 12 security headers). They are unchanged in what they answer. macaw_plug's only user, macaw_auth, depends on macaw_host anyway, so a separate package separated no dependency. The three plugs compile only where plug is present, as `Macaw.Host.Health.Plug` does, and macaw_host gains `telemetry` as an optional dependency beside `plug`, which brings it already. **Migration:** replace the `macaw_plug` dependency with `macaw_host`. No module is renamed. The macaw_plug package is retired at the coordinated release.

- **The weekly stress job runs on an image without `ps`, and every branch pipeline runs its self-test** (#50, #49, dco-tek/macaw/macaw_data#420). `ci/stress.exs`, re-vendored from the family reference, tells a run's pid from `/proc/PID`, else `ps`, else reports that it can't, never crashing; the `stress-self-test` job runs `elixir ci/stress.exs --self-test` on the stress job's image in every branch pipeline.
- **New: `Macaw.Host.Health.Server`, the health process a host starts and names, so `/healthz` costs the same however often it is asked** (#47, #48, spec/04 §4). `/healthz` is unauthenticated, and every probe ran the report: a probe file, `SELECT 1`, the migrations directory and `schema_migrations`. The host starts the process in its supervision tree (`name:`, `checks:`, `boot:`, `extra:`, `deadline:`, `clock:`) and points `Macaw.Host.Health.Plug` at `{Macaw.Host.Health.Server, :report, [name]}`. Its `boot:` checks (the migrations) run once, before it answers; `Macaw.Host.Health.Server.report/1` answers a report no older than `Macaw.Host.Health.Server.max_age/0`, 2 s, fixed, running one report at a time, so callers during a run wait for it and a burst runs the checks once. The report and its time live in that process: no `:persistent_term`, no table. Options it can't take answer `{:error, faults}` from `Macaw.Host.Health.Server.start_link/1`. Counted 2026-11-18 in the node's reductions, 100 probes against a SQLite repo: 2,595,000 with the report run on every probe, 101,000 through the health process. `Macaw.Host.Health.report/3` and the plug are unchanged.
- **Breaking: errors are values** (spec/00 §6, #28). A public function that can fail on its input answers `{:ok, value}`, `:ok` or `{:error, faults}`, and raises only as its `!` twin, `ArgumentError` with the twin's words; CI's `raises` job runs the family's `ci/raises.exs` against `ci/raises_allowlist.exs`, where each kept raise is listed with its class and reason. **Upgrading an adopter:**
  - `Macaw.Host.Ctl.generate/2` answers `{:ok, script}` or `{:error, message}` (it raised `ArgumentError`), and **`Macaw.Host.Ctl`'s `build/2` is removed**: call `generate/2`, which answers what `build/2` did. `mix macaw.host.ctl` is unchanged;
  - new value forms beside the `!` functions a host keeps calling: `Macaw.Host.Config.load/3` (`load!/3`), `Macaw.Host.Secrets.ensure/3` (`ensure!/3`) and `put/3` (`put!/3`), `Macaw.Host.Config.Literal.write/3` (`write!/3`);
  - `Macaw.Host.Config.load!/3`, `Macaw.Host.Config.Literal.read!/1` and `Macaw.Host.Secrets.ensure!/3` raise `ArgumentError` naming a file they can't read, where they raised `File.Error`; `load!/3` words a file's parse faults under `invalid configuration:` too. `Macaw.Host.Secrets.put!/3` of an empty secret raises `ArgumentError`, where it raised `FunctionClauseError`;
  - `Macaw.Host.Config.put!/4`, `delete!/3` and `reset!/1`, and with them `<app>-ctl config set`, `unset` and `reset`, answer a `config.exs` that can't be written as `{:error, "cannot write <path>: <reason>"}`, one line, where they raised;
  - `Macaw.Host.Config.Literal.parse/2` (and every reader on it) answers text the parser reports with a split message (`end` alone) as a fault, `"config.exs:1: unexpected reserved word: end"`, where it raised `Protocol.UndefinedError`; found by the new property over malformed input.
- `<app>-ctl status` shows why docker couldn't start a container that isn't running: docker's `State.Error`, as `error:` right after `started:`, and for `cannot assign requested address` (a `BIND` address the host didn't have yet when docker started it, which a restart policy never retries) a line saying so and what to do. A running container, or one with no error, prints as before. `Ctl.Docker.inspect_args/1` builds the inspect argv. Regenerate the script (`mix macaw.host.ctl`) to get it (spec 07 §6, 08 §8; #30, collpa#253).
- `mix hex.publish` first runs the family's drift check, `elixir ci/vendored.exs --reference`, so a vendored CI script edited here, missing or behind claude-tools' `macaw_ci/` stops a release, naming the file; CI's `vendored` job checks every copy against `ci/vendored_manifest.exs`. `ci/rules.exs` is re-vendored to the family's current copy (with its test-file module-order rule), and `ci/raises.exs` is vendored (spec/00 §5, #29).
- CI runs the family's dependency advisories guard (`ci/advisories.exs`, with a reasoned allowlist that defaults empty), so a locked package with a security advisory, or a retired one, fails the pipeline (#24, macaw#214).

## v0.3.0 (2026-10-29)

Breaking. The hooks apu needs to adopt the generated ctl (macaw#92), health as terms (macaw#188), and a cleaner test run.

**Upgrading an adopter:** regenerate the script (`mix macaw.host.ctl`): every script gains `BIND`, loopback by default, so state `bind: "0.0.0.0"` in the description if the proxy is on another host, and a host-network app must state it. `Ctl.AppCommands.status_lines/1` becomes `status_lines(env, report)`. A health report holds terms: word it with `Macaw.Host.Health.to_wire/1` before sending it yourself (Collpa: its admin health controller and `Release`).

- **Breaking:** a health report holds its checks' results as terms, `:ok`, `{:warn, detail}` or `{:error, detail}`, and `healthy` is decided from the terms (a warning keeps it healthy, an error doesn't; `Macaw.Host.Health.healthy?/1`), never from text. Text is made at the edge by `Macaw.Host.Health.to_wire/1`, which `Macaw.Host.Health.Plug` and `Macaw.Host.Release.status/1` call; **the wire form is unchanged** (`"ok"`, `"warning: <detail>"`, `"error: <detail>"`), so the generated script's `status` prints the same. A check that returns anything else, a string above all, is an error naming it (`check :legacy returned "ok", not :ok, {:warn, detail} or {:error, detail}`; it was `check returned …`); `to_wire/1` refuses a result that is text, naming the check, and a map that isn't a report, so `Release.status/1` no longer emits any map. **An adopter that sends its report itself** words it first: **Collpa** changes `json(report)` in `lib/collpa/web/admin/health_controller.ex` to `json(Macaw.Host.Health.to_wire(report))` (the status code still from `report.healthy`), and `Map.merge(report, %{…})` in `Collpa.Release.status/0` (`lib/collpa/release.ex`) to `Map.merge(Macaw.Host.Health.to_wire(report), %{…})`; its tests reading `Collpa.Health.report().checks` (`test/collpa/web/code_url_test.exs`) compare terms, `:ok` and `{:warn, "a page route shadows live codes: 1NV1TE"}`. Its checks already return terms (spec 03 §4, 04 §1–§3; #23, macaw#188 H1).
- **Breaking:** `Ctl.AppCommands.status_lines/1` is now `status_lines(env, report)`. `report` is the running app's own report as `status` read it (the last JSON object of `rpc <Release>.status()`, string keys), or `nil` when the app isn't running or didn't answer, so a host line can say what only the app knows (apu's plain-HTTP warning). `status` asks for the report before printing the app's lines; the printed order is unchanged. A `status_lines/1` is no longer called, and the generator refuses it: `Ctl.AppCommands.status_lines/1 is now status_lines/2 (env, report)`. **Collpa** changes `def status_lines(env)` in `ctl/app_commands.ex` to `def status_lines(env, _report)` (its ports line needs nothing of the report) and regenerates its script (spec 06 §4, 08 §8; #17, macaw#92).
- `update` with a TAG other than `latest` says `pinned to <TAG>, which does not move: <ref> is unchanged` when the pull brings nothing new, instead of `already on the newest <ref>`, which `latest` keeps. The description's new `:update_note` key (a non-empty string, `nil` by default) is a line `update` prints once it has recreated the container, itself or through the script it handed the restart to, and only then: apu's says the new image migrates the volume and rolling back restores code, not data (spec 06 §3, 08 §7; #16, macaw#92).
- `config reset` (the script, `Macaw.Host.Release.config_command/5` and `Macaw.Host.Config.reset!/1`): a `config.exs` that no longer parses, which blocks the app's boot and every other `config` command, is set aside as `config.exs.broken` (0600, its bytes intact) and an empty one written, only once the rename has succeeded; the answer is `{"ok":true,"reset":true,"set_aside":"config.exs.broken","restart":"restart to apply"}`. Refused, both files untouched, with no file, a file that parses (`config unset NAME` removes a setting), or a `config.exs.broken` already there, which is never overwritten. `reset` is the one config command that doesn't read the file first. The usage and help name it (spec 01 §6, 03 §3, 07 §8, 08 §4; #15, macaw#92).
- `Ctl.AppCommands.init_flags/0` and `after_init/2`, optional: `init` takes the app's own flags, declared as data (`[{"--user", :value}, {"--quiet", :switch}]`), beside `--force` and `--migrate`, and gives them to `after_init/2` as a map once the data directory is adopted and seeded (or migrated); its answer is init's, and it runs on every successful init, so it must be safe to rerun. An undeclared flag is refused with the usage as before, a value flag without its value with `init <flag> needs a value`, and a flag given twice (`--force` included) with `init takes <flag> once`. `ready:` is now printed after the app's step (spec 06 §4, 08 §2, #14, macaw#92).
- `Ctl.AppCommands.before_start/1`, optional: the app's precondition for `start`, asked once the image and the data are ready and before the container is touched (spec 06 §4, 08 §5, #13, macaw#92).
- **Every generated script changes:** a seventh host setting, `BIND`, the address PORT is published on. On a docker network the run writes `-p BIND:PORT:<container port>`, and BIND defaults to `127.0.0.1` (default closed: only this host, a proxy on it included, reaches the app). The description's new `:bind` key sets the default (an IP address; `"0.0.0.0"` with `network: "host"`). **An adopter whose proxy is on another host states `bind: "0.0.0.0"`** (or its hosts set BIND); otherwise the app stops answering from that host when its script is regenerated. `env set` and `start` refuse a BIND that isn't an IP address, and, with `NETWORK=host`, one other than `0.0.0.0`. `status` prints where the port is published: `published: 127.0.0.1:4000 (this host only)`, `(every interface)`, `(that address)`, or the host's own network (spec 06 §3, spec 07 §5–6, spec 08 §5, §8; #12, macaw#92).

## v0.2.1 (2026-10-29)

Operator output: status, config set and migrate say what an operator needs, plainly (milestone "macaw_host operator output").

- `Release.migrate/1` answers the versions it applied (`"versions": [...]`) with Ecto's log off, so the JSON answer is the only thing on stdout (spec 03 §2, #10, macaw#107).
- `config set` names what a bare word should have been: "not a literal" whether or not the word is a known atom, and, when the setting's type takes the text as a string, how to quote it (spec 01 §1.6, #9, macaw#106).
- `status` pads each level of the app's report to its widest key plus two spaces, so a key never runs into its value, and prints a list as words and nil as a dash, not JSON; `config`'s help line names `@FILE` (spec 07, spec 08 §8, #8, #7).

## v0.2.0 (2026-10-28)

- App hooks in `Ctl.AppCommands`, each optional: `validate/1` (the app's own checks of its host settings, on every `env set`, `start` and throwaway container), `seeds/1` (app config `init` seeds from this host's settings) and `status_lines/1` (host lines in `status`). `status` prints a list of maps one element a line (#1, #5).
- Description keys `host_network` (`false` refuses `NETWORK=host`) and `:app_keys` (names `env set` refuses as the app's own configuration) (#5).
- **Fixed:** the generated script reaches the terminal by path (`/proc/<pid>/fd`), since a child of the BEAM has no `/dev/tty`: `shell` and other `tty: true` commands work again; `prompt_secret/1` turns echo off before asking and refuses without a terminal (#1, #4; collpa#128, #148).
- `Ctl.World.write_local/2`, and `Ctl.Commands.last_object/1` public, for an app's own commands (#4).
- `config set KEY @FILE` in the generated script reads the value from a host file and sends it in the environment, never on a command line; `config get` of a map or a list prints it formatted on several lines. `Ctl.World.read_local/1`, and the Recorder's `:files` option (#1, #3).
- `{:custom, module}` setting types (`Macaw.Host.Config.Type`): the module checks, casts, shows and describes its values, so a secret inside a structure is masked wherever a value is shown, a value that did not check included (#1, #2).
- **Fixed:** `Macaw.Host.Config.put!/4` stores the literal as typed, never the check's result, which could have resolved a reference to a secret into the file (#2).

## v0.1.5 (2026-10-28)

- The macaw logo in the docs and the README (macaw#175).

## v0.1.4 (2026-10-28)

- The README opens with the early-release notice (macaw#174).

## v0.1.3 (2026-10-28)

- Spec and README links to the public home, `github.com/dcoai/macaw_host`, and the install snippet from Hex (macaw#171, #173).
- Package metadata for Hex: the public home, the changelog link, the files shipped, and docs with `ex_doc` (macaw_compose#155).

## v0.1.2 (2026-10-27)

- Adopt surfex; compare/2 marks either text's end; v0.1.2 (part of macaw_compose#65)

## v0.1.1 (2026-10-27)

- macaw_host 0.1.1: the nine gaps found writing its spec

## v0.1.0 (2026-10-26)

- macaw_host 0.1.0: Config, Secrets, Release, Health, Build, the ctl generator
