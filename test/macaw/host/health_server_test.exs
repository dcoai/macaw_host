defmodule Macaw.Host.HealthServerTest do
  # Not async: the cost test configures TestRepo in the application environment, which is
  # the node's.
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

  # The checks of the cost test, each counting its runs in its own slot of `runs`.
  @counted [database: 1, migrations: 2, data_dir: 3]

  defp counted(runs, name, check) do
    fn ->
      :atomics.add(runs, Keyword.fetch!(@counted, name), 1)
      check.()
    end
  end

  defp runs(runs), do: Map.new(@counted, fn {name, i} -> {name, :atomics.get(runs, i)} end)

  # The reductions of the given processes over `fun`: the work the probes cause there and
  # nowhere else, so a process the node runs beside them (a timer, a logger, the code
  # server loading a module) is never charged to them (#55). Counted, never timed.
  defp reductions(pids, fun) do
    count = fn -> Enum.sum_by(pids, &elem(Process.info(&1, :reductions), 1)) end
    before = count.()
    fun.()
    count.() - before
  end

  defp probes(report, n) do
    opts = Health.Plug.init(report: report)
    for _ <- 1..n, do: Health.Plug.call(conn(:get, "/healthz"), opts)
  end

  @tag verifies: "health-server-cost"
  test "health-server-cost: a burst of probes costs one run, whatever its size",
       %{tmp_dir: dir} = context do
    TestRepo.configure(dir)
    on_exit(fn -> Application.delete_env(:macaw_host, TestRepo) end)
    start_supervised!(TestRepo)

    database = fn -> Health.database(TestRepo) end
    migrations = fn -> Health.migrations(TestRepo) end
    data_dir = fn -> Health.writable(dir) end

    # Without the health process, every probe runs every check.
    direct = :atomics.new(3, signed: false)

    probes(
      {Health, :report,
       [
         [
           database: counted(direct, :database, database),
           migrations: counted(direct, :migrations, migrations),
           data_dir: counted(direct, :data_dir, data_dir)
         ]
       ]},
      100
    )

    assert runs(direct) == %{database: 100, migrations: 100, data_dir: 100}

    server!()
    {_ref, now} = clock()
    served = :atomics.new(3, signed: false)

    name =
      start(
        [
          checks: [
            database: counted(served, :database, database),
            data_dir: counted(served, :data_dir, data_dir)
          ],
          boot: [migrations: counted(served, :migrations, migrations)],
          clock: now
        ],
        context
      )

    # One probe runs the checks; the 100 after it, within the age, answer its report. The
    # migrations ran once, at boot.
    probes({Server, :report, [name]}, 1)

    cost =
      reductions([self(), Process.whereis(name)], fn -> probes({Server, :report, [name]}, 100) end)

    assert runs(served) == %{database: 1, migrations: 1, data_dir: 1}
    # The pending migration found at boot is reported, with every probe.
    assert Server.report(name).checks.migrations == {:error, "1 pending"}

    # Measured 2026-12-09 (#55), the caller's and the health process's reductions for the 100
    # probes after the first: 60,584 to 60,594 in five runs, about 600 a probe, most of it
    # the plug's JSON. The report's tasks ran no check, so nothing is outside the count. The
    # bound is twice that; a probe that ran the report would cost about 26,000 (#47).
    assert cost <= 120_000, "100 probes through the health process: #{cost} reductions"
  end
end
