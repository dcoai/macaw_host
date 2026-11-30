defmodule Macaw.Plug.RateLimit.Table do
  @moduledoc """
  Owns `Macaw.Plug.RateLimit`'s ETS table and sweeps it.

  A key whose theoretical arrival time has passed has its full burst again,
  so it is the same as an absent key, and the sweep deletes it. The sweep
  runs every `:sweep_every` milliseconds (default one minute), at the
  table's `:clock`: a zero-arity function returning monotonic microseconds,
  the system's monotonic clock by default.

  With `notify: pid`, each sweep the table runs is announced to `pid` as
  `{Macaw.Plug.RateLimit.Table, :swept, count}`, so a test waits on the
  sweep rather than polling for its effect.
  """

  use GenServer

  @default_sweep 60_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Deletes every key idle at the table's clock, as the table's own sweep does
  (announced to `:notify`); returns how many.
  """
  @spec sweep() :: non_neg_integer()
  def sweep, do: GenServer.call(__MODULE__, :sweep)

  @doc "Deletes every key idle at `now` (monotonic microseconds); returns how many."
  @spec sweep(integer()) :: non_neg_integer()
  def sweep(now), do: :ets.select_delete(__MODULE__, [{{:_, :"$1"}, [{:<, :"$1", now}], [true]}])

  @impl true
  def init(opts) do
    :ets.new(__MODULE__, [
      :named_table,
      :public,
      :set,
      write_concurrency: true,
      read_concurrency: true
    ])

    state = %{
      every: Keyword.get(opts, :sweep_every, @default_sweep),
      clock: Keyword.get(opts, :clock, &monotonic/0),
      notify: Keyword.get(opts, :notify)
    }

    Process.send_after(self(), :sweep, state.every)
    {:ok, state}
  end

  @impl true
  def handle_call(:sweep, _from, state), do: {:reply, run_sweep(state), state}

  @impl true
  def handle_info(:sweep, state) do
    run_sweep(state)
    Process.send_after(self(), :sweep, state.every)
    {:noreply, state}
  end

  defp run_sweep(%{clock: clock, notify: notify}) do
    count = sweep(clock.())
    if notify, do: send(notify, {__MODULE__, :swept, count})
    count
  end

  defp monotonic, do: System.monotonic_time(:microsecond)
end
