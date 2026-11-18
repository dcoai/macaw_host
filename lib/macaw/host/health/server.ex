defmodule Macaw.Host.Health.Server do
  @moduledoc """
  The health process a host starts and names (#47): it checks what can't change without
  a deploy once, at boot, and serves a report no older than `max_age/0`, so a probe costs
  the same however often it comes. `/healthz` is unauthenticated, and a report runs real
  work (a probe file, `SELECT 1`, the migrations directory and `schema_migrations`), so
  without it anyone who can reach the endpoint makes the host do that work as fast as
  they can send requests.

      children = [
        MyApp.Repo,
        {Macaw.Host.Health.Server,
         name: MyApp.Health,
         checks: [
           database: fn -> Macaw.Host.Health.database(MyApp.Repo) end,
           data_dir: fn -> Macaw.Host.Health.writable(data_dir) end
         ],
         boot: [migrations: fn -> Macaw.Host.Health.migrations(MyApp.Repo) end],
         extra: [version: MyApp.Build.version(), build: MyApp.Build.sha()]}
      ]

      get "/healthz", Macaw.Host.Health.Plug,
        report: {Macaw.Host.Health.Server, :report, [MyApp.Health]}

  - **`boot` checks run once,** when the process starts, before it answers anyone: the
    migrations a release carries can't change while it runs, so their answer is fixed
    for the release's life. Their results are in every report, beside the others'.
  - **`checks` run at most once per `max_age/0`.** `report/1` answers the last report
    while it is younger than that, and otherwise runs the checks (`Macaw.Host.Health.report/3`,
    under its deadline) and keeps the report with the time it was made. A failure is
    reported within the age.
  - **Runs are serialized:** the process runs one report at a time, and a caller arriving
    during a run waits for it and is answered its report, so a burst of probes runs the
    checks once.

  The report and its time are held in this process, which the host starts in its own
  supervision tree under a name it chooses; the library holds no state of its own. The
  age is fixed, not a setting: it only has to be shorter than any monitor's probe interval
  and long enough to absorb a burst, and a failure shows at most that late.

  Options: `:name` (required), `:checks` and `:boot` (keyword lists of
  `t:Macaw.Host.Health.check/0`, by default none), `:extra` (merged into each report, as
  `Macaw.Host.Health.report/3` takes it), `:deadline` (each run's, in milliseconds, as
  `report/3`'s) and `:clock`, a function of no arguments answering a monotonic time in
  milliseconds (by default `System.monotonic_time(:millisecond)`), which a test injects.
  Options that are not these answer `{:error, faults}` from `start_link/1`.
  """

  use GenServer

  alias Macaw.Host.Health

  @max_age 2_000

  @doc "The oldest report `report/1` answers, in milliseconds: fixed, 2 s."
  @spec max_age() :: pos_integer()
  def max_age, do: @max_age

  @doc """
  Starts the health process under its `:name`, running its `:boot` checks before it
  answers. `{:error, faults}`, each a string, for options it can't take: no `:name`, a
  `:checks` or `:boot` that isn't a keyword list of functions of no arguments, a name in
  both, an `:extra` setting `:healthy` or `:checks`, a `:deadline` that isn't a positive
  integer, or a `:clock` that isn't a function of no arguments.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) when is_list(opts) do
    case faults(opts) do
      [] -> GenServer.start_link(__MODULE__, opts, name: opts[:name])
      faults -> {:error, faults}
    end
  end

  @doc false
  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc """
  The report, no older than `max_age/0`: the last one while it is younger, else a new
  run's, a caller during a run waiting for it. Its checks hold the `:boot` checks' results
  beside the others'.
  """
  @spec report(GenServer.server()) :: map()
  # A run answers within its deadline, so a caller waits at most that long behind it.
  def report(server), do: GenServer.call(server, :report, :infinity)

  @impl true
  def init(opts) do
    state = %{
      checks: Keyword.get(opts, :checks, []),
      extra: Keyword.get(opts, :extra, []),
      run: Keyword.take(opts, [:deadline]),
      clock: Keyword.get(opts, :clock, fn -> System.monotonic_time(:millisecond) end),
      boot: %{},
      report: nil,
      at: nil
    }

    {:ok, state, {:continue, {:boot, Keyword.get(opts, :boot, [])}}}
  end

  @impl true
  def handle_continue({:boot, []}, state), do: {:noreply, state}

  def handle_continue({:boot, boot}, state),
    do: {:noreply, %{state | boot: Health.report(boot, [], state.run).checks}}

  @impl true
  def handle_call(:report, _from, %{report: report, at: at, clock: clock} = state)
      when report != nil do
    if clock.() - at < @max_age, do: {:reply, report, state}, else: run(state)
  end

  def handle_call(:report, _from, state), do: run(state)

  defp run(state) do
    report = Health.report(state.checks, state.extra, state.run)
    checks = Map.merge(state.boot, report.checks)
    report = %{report | checks: checks, healthy: Health.healthy?(checks)}
    {:reply, report, %{state | report: report, at: state.clock.()}}
  end

  @known [:name, :checks, :boot, :extra, :deadline, :clock]

  defp faults(opts) do
    unknown = for {key, _} <- opts, key not in @known, do: "unknown option #{inspect(key)}"
    checks = Keyword.get(opts, :checks, [])
    boot = Keyword.get(opts, :boot, [])

    unknown ++
      name(Keyword.fetch(opts, :name)) ++
      checks(:checks, checks) ++
      checks(:boot, boot) ++
      both(checks, boot) ++
      extra(Keyword.get(opts, :extra, [])) ++
      deadline(Keyword.fetch(opts, :deadline)) ++
      clock(Keyword.fetch(opts, :clock))
  end

  defp name({:ok, name}) when is_atom(name) and name != nil, do: []
  defp name({:ok, {:global, _}}), do: []
  defp name({:ok, {:via, module, _}}) when is_atom(module), do: []
  defp name({:ok, other}), do: ["name: #{inspect(other)} is not a process name"]
  defp name(:error), do: ["name: required, the name the host gives its health process"]

  defp checks(key, list) when is_list(list) do
    if Enum.all?(list, &match?({name, check} when is_atom(name) and is_function(check, 0), &1)),
      do: [],
      else: ["#{key}: #{inspect(list)} is not a keyword list of functions of no arguments"]
  end

  defp checks(key, other),
    do: ["#{key}: #{inspect(other)} is not a keyword list of functions of no arguments"]

  defp both(checks, boot) when is_list(checks) and is_list(boot) do
    for {name, _} <- boot, Keyword.has_key?(checks, name) do
      "#{inspect(name)} is both a boot check and a check"
    end
    |> Enum.uniq()
  end

  defp both(_checks, _boot), do: []

  defp extra(extra) when is_list(extra) do
    keyword? = Keyword.keyword?(extra)

    case for(key <- [:healthy, :checks], Keyword.has_key?(extra, key), do: inspect(key)) do
      _ when not keyword? -> ["extra: #{inspect(extra)} is not a keyword list"]
      [] -> []
      taken -> ["extra: may not set #{Enum.join(taken, " or ")}: the report computes them"]
    end
  end

  defp extra(other), do: ["extra: #{inspect(other)} is not a keyword list"]

  defp deadline({:ok, ms}) when is_integer(ms) and ms > 0, do: []
  defp deadline({:ok, other}), do: ["deadline: #{inspect(other)} is not a positive integer"]
  defp deadline(:error), do: []

  defp clock({:ok, clock}) when is_function(clock, 0), do: []
  defp clock({:ok, other}), do: ["clock: #{inspect(other)} is not a function of no arguments"]
  defp clock(:error), do: []
end
