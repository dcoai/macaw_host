defmodule Macaw.Plug.RateLimit.TableTest do
  # Not async: these tests start, stop and restart the one named table, which
  # Macaw.Plug.RateLimitTest's async tests share while they run. ExUnit runs
  # sync modules after every async one, so the table is never pulled from
  # under them.
  use ExUnit.Case, async: false

  alias Macaw.Plug.RateLimit
  alias Macaw.Plug.RateLimit.Table

  @second 1_000_000

  # Rows no monotonic reading can fall on the wrong side of: the clock counts native
  # units in a signed 64 bits, so in microseconds it stays well inside ±2^62.
  @before_any -Bitwise.bsl(1, 62)
  @after_any Bitwise.bsl(1, 62)

  defp limiter(opts), do: RateLimit.new!(make_ref(), opts)

  @tag verifies: "plug-rate-check"
  test "check needs the table running; without it, it raises" do
    refute Process.whereis(Table)
    l = limiter(rate: {1, :second})
    assert_raise ArgumentError, fn -> RateLimit.check(l, :k, 0) end

    # started by start_link/0, its defaults
    start_supervised!(%{id: Table, start: {Table, :start_link, []}})
    assert RateLimit.check(l, :k, 0) == :ok
  end

  @tag verifies: "plug-rate-table"
  test "the table: named, public, a set with read and write concurrency; a sweep counts what it deletes; a restart starts empty" do
    # started by start_link/0, its defaults
    pid = start_supervised!(%{id: Table, start: {Table, :start_link, []}})

    assert Process.whereis(Table) == pid
    assert :ets.info(Table, :owner) == pid
    assert :ets.info(Table, :named_table)
    assert :ets.info(Table, :protection) == :public
    assert :ets.info(Table, :type) == :set
    assert :ets.info(Table, :read_concurrency)
    assert :ets.info(Table, :write_concurrency)

    # the sweep runs every minute by default, at the monotonic clock, announced to no one
    assert %{every: 60_000, notify: nil} = :sys.get_state(Table)

    l = limiter(rate: {1, :second})
    for key <- [:a, :b], do: RateLimit.check(l, key, 0)
    RateLimit.check(l, :c, 10 * @second)

    assert Table.sweep(5 * @second) == 2
    assert Table.sweep(5 * @second) == 0

    # a swept key is decided as a key never seen: allowed, at any time
    assert RateLimit.check(l, :a, 0) == :ok

    stop_supervised!(Table)
    start_supervised!(Table)
    assert :ets.info(Table, :size) == 0

    # sweep/0 sweeps at the monotonic clock by default: a row before any monotonic time
    # goes, one after any stays (on the fresh table, so nothing else is swept)
    RateLimit.check(l, :passed, @before_any)
    RateLimit.check(l, :ahead, @after_any)
    assert Table.sweep() == 1
    assert :ets.lookup(Table, {l.id, :passed}) == []
    assert [_] = :ets.lookup(Table, {l.id, :ahead})

    assert RateLimit.check(l, :c, 10 * @second) == :ok
  end

  @tag verifies: "rate-table-clock-notify"
  test "sweep/0 sweeps at the table's :clock, and each sweep is announced to :notify" do
    start_supervised!(
      {Table, sweep_every: 3_600_000, clock: fn -> 5 * @second end, notify: self()}
    )

    l = limiter(rate: {1, :second})
    RateLimit.check(l, :passed, 0)
    RateLimit.check(l, :ahead, 10 * @second)

    assert Table.sweep() == 1
    assert_received {Table, :swept, 1}
    assert :ets.lookup(Table, {l.id, :passed}) == []
    assert [_] = :ets.lookup(Table, {l.id, :ahead})
  end

  @tag verifies: "plug-rate-table"
  test "the table sweeps itself every :sweep_every milliseconds" do
    start_supervised!({Table, sweep_every: 10, clock: fn -> 5 * @second end, notify: self()})

    l = limiter(rate: {1, :second})
    RateLimit.check(l, :idle, 0)

    # its own sweeps are announced: sweeps that ran before the row was written found
    # nothing, and the first after it deletes it
    assert_receive {Table, :swept, 1}, 5_000
    assert :ets.lookup(Table, {l.id, :idle}) == []

    # and it keeps sweeping
    assert_receive {Table, :swept, 0}, 5_000
  end
end
