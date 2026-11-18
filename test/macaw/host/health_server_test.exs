defmodule Macaw.Host.HealthServerTest do
  # Not async: the cost test counts the node's reductions, which only a suite running
  # nothing else beside it leaves to the probes it counts (ExUnit runs every async module
  # first, then these one at a time).
  use ExUnit.Case, async: false

  import Plug.Test

  alias Macaw.Host.{Health, TestRepo}
  alias Macaw.Host.Health.Server

  @moduletag :tmp_dir

  defp server! do
    assert Code.ensure_loaded?(Server) and function_exported?(Server, :report, 1),
           "Macaw.Host.Health.Server serves a recent report"
  end

  # The injected clock: a time in milliseconds the test sets, never the wall's.
  defp clock do
    ref = :atomics.new(1, signed: true)
    {ref, fn -> :atomics.get(ref, 1) end}
  end

  defp at(ref, ms), do: :atomics.put(ref, 1, ms)

  # A check that says it ran, then answers what its flag holds: :ok, or the database gone.
  defp reporting(test, flag) do
    fn ->
      send(test, {:ran, self()})
      if :atomics.get(flag, 1) == 0, do: :ok, else: {:error, "database gone"}
    end
  end

  defp start(opts, %{test: test}) do
    name = Module.concat(__MODULE__, "#{:erlang.phash2(test)}")
    start_supervised!({Server, Keyword.put(opts, :name, name)})
    name
  end

  @tag verifies: "health-server-once"
  test "health-server-once: probes during a run wait for it, and probes within the age run the checks once",
       context do
    server!()
    test = self()
    {_ref, now} = clock()

    # The check holds its run open until the test lets it go, so every probe below
    # arrives while it runs.
    held = fn ->
      send(test, {:ran, self()})
      receive do: (:go -> :ok)
    end

    name = start([checks: [db: held], clock: now], context)
    server = Process.whereis(name)

    session = :trace.session_create(:health_server_once, self(), [])
    1 = :trace.process(session, server, true, [:receive])

    probes = for _ <- 1..20, do: Task.async(fn -> Server.report(name) end)
    assert_receive {:ran, check}, 5_000

    # Every probe's call has reached the server, which is inside the one run.
    for _ <- 1..20 do
      assert_receive {:trace, ^server, :receive, {:"$gen_call", _, :report}}, 5_000
    end

    true = :trace.session_destroy(session)
    send(check, :go)

    reports = Task.await_many(probes, 5_000)
    assert Enum.uniq(reports) == [%{healthy: true, checks: %{db: :ok}}]
    refute_received {:ran, _}

    # Within the age, a later probe is answered the same report, without a run.
    assert Server.report(name) == hd(reports)
    refute_received {:ran, _}
  end

  @tag verifies: "health-server-age"
  test "health-server-age: a report is served until it is max_age/0 old, so a failure shows within the age",
       context do
    server!()
    {ref, now} = clock()
    flag = :atomics.new(1, [])
    name = start([checks: [db: reporting(self(), flag)], clock: now], context)

    assert Server.max_age() == 2_000
    assert Server.report(name) == %{healthy: true, checks: %{db: :ok}}
    assert_received {:ran, _}

    # The database goes; until the report is max_age/0 old it is the one served.
    :atomics.put(flag, 1, 1)
    at(ref, Server.max_age() - 1)
    assert Server.report(name).healthy
    refute_received {:ran, _}

    at(ref, Server.max_age())
    assert Server.report(name) == %{healthy: false, checks: %{db: {:error, "database gone"}}}
    assert_received {:ran, _}

    # The age counts from when a report was made, not from the first.
    at(ref, 2 * Server.max_age() - 1)
    refute Server.report(name).healthy
    refute_received {:ran, _}
  end

  @tag verifies: "health-server-boot"
  test "health-server-boot: boot checks run once, before the first answer, and are in every report",
       %{tmp_dir: dir} = context do
    server!()
    test = self()
    {ref, now} = clock()
    flag = :atomics.new(1, [])

    name =
      start(
        [
          checks: [data_dir: fn -> Health.writable(dir) end, db: reporting(test, flag)],
          boot: [
            migrations: fn ->
              send(test, :boot)
              {:error, "1 pending"}
            end
          ],
          extra: [version: "1.0.0"],
          clock: now
        ],
        context
      )

    assert Server.report(name) == %{
             healthy: false,
             version: "1.0.0",
             checks: %{data_dir: :ok, db: :ok, migrations: {:error, "1 pending"}}
           }

    assert_received :boot

    for t <- [Server.max_age(), 2 * Server.max_age()] do
      at(ref, t)
      assert Server.report(name).checks.migrations == {:error, "1 pending"}
      assert_received {:ran, _}
    end

    refute_received :boot
  end

  @tag verifies: "health-server-options"
  test "health-server-options: options it can't take answer {:error, faults}, every one" do
    server!()

    assert Server.start_link(checks: [db: fn -> :ok end]) ==
             {:error, ["name: required, the name the host gives its health process"]}

    assert Server.start_link(
             name: "health",
             checks: [db: :ok],
             boot: [db: fn -> :ok end],
             extra: [healthy: true],
             deadline: 0,
             clock: :wall,
             cache: true
           ) ==
             {:error,
              [
                "unknown option :cache",
                ~s(name: "health" is not a process name),
                "checks: [db: :ok] is not a keyword list of functions of no arguments",
                ":db is both a boot check and a check",
                "extra: may not set :healthy: the report computes them",
                "deadline: 0 is not a positive integer",
                "clock: :wall is not a function of no arguments"
              ]}
  end

  # Every process's reductions on the node over `fun`, as a probe's work is spread over
  # the caller, the health process and the checks' tasks: counted, never timed.
  defp node_reductions(fun) do
    {before, _} = :erlang.statistics(:exact_reductions)
    fun.()
    {done, _} = :erlang.statistics(:exact_reductions)
    done - before
  end

  defp probes(report, n) do
    opts = Health.Plug.init(report: report)
    node_reductions(fn -> for _ <- 1..n, do: Health.Plug.call(conn(:get, "/healthz"), opts) end)
  end

  @tag verifies: "health-server-cost"
  test "health-server-cost: a burst of probes costs about one run, whatever its size",
       %{tmp_dir: dir} = context do
    TestRepo.configure(dir)
    on_exit(fn -> Application.delete_env(:macaw_host, TestRepo) end)
    start_supervised!(TestRepo)

    database = fn -> Health.database(TestRepo) end
    migrations = fn -> Health.migrations(TestRepo) end
    data_dir = fn -> Health.writable(dir) end

    # Counted 2026-11-18 (#47), the node's reductions for 100 probes of /healthz against a
    # SQLite repo: 2,595,000 with the report run on every probe (SELECT 1, the migrations
    # directory and schema_migrations, a probe file), about 26,000 a probe; 101,000
    # through the health process, the migrations checked at boot and the rest run once,
    # 99 probes answered the recent report, about 1,000 a probe, most of it the plug's
    # JSON. The bounds leave room for the node's own work in between.
    direct =
      probes(
        {Health, :report, [[database: database, migrations: migrations, data_dir: data_dir]]},
        100
      )

    assert direct >= 1_000_000, "100 probes, each running its report: #{direct} reductions"

    server!()
    {_ref, now} = clock()

    name =
      start(
        [
          checks: [database: database, data_dir: data_dir],
          boot: [migrations: migrations],
          clock: now
        ],
        context
      )

    served = probes({Server, :report, [name]}, 100)
    # The pending migration found at boot is reported, with every probe.
    assert Server.report(name).checks.migrations == {:error, "1 pending"}
    assert served <= 250_000, "100 probes through the health process: #{served} reductions"
    assert served * 10 <= direct, "100 probes: #{served} served, #{direct} run each time"
  end
end
