# A plug, compiled where plug is present (macaw_host's plug is optional; spec/09).
if Code.ensure_loaded?(Plug) do
  defmodule Macaw.Plug.RateLimit do
    @moduledoc """
    Rate limiting by a generic cell rate algorithm (GCRA), in ETS.

    Each key has one *theoretical arrival time* (TAT), advanced by one emission
    interval per request with compare-and-swap, so concurrent requests on one
    key can never both take the last slot. A limiter allows `count` requests
    per `period` on average, and bursts of up to `burst`.

    Start the table once, in the host's supervision tree:

        children = [Macaw.Plug.RateLimit.Table, ...]

    Then limit with the plug, keyed by the client's address (after
    `Macaw.Plug.ClientIp`) unless told otherwise: an IPv4 client by its address,
    an IPv6 client by its /64 prefix, the block one host normally holds, so
    rotating addresses within it earns no fresh bucket:

        plug Macaw.Plug.RateLimit, id: :api, rate: {50, :second}, burst: 200

    or call `check/3` directly. Over the limit, the plug answers `429` with a
    `Retry-After` header and halts; `:on_limit`, a `{module, function}` taking
    the conn and the seconds to wait, answers instead (a JSON API's error
    shape, say).

    Limiters share one table, each key stored as `{id, key}`. Keys idle long
    enough to have a full burst again are the same as absent, and the table's
    sweep removes them, so memory follows the active keys, not every key ever
    seen.
    """

    @behaviour Plug

    import Plug.Conn

    alias __MODULE__.Table
    alias Macaw.Plug.{Fault, Ip}

    @periods %{second: 1_000_000, minute: 60_000_000, hour: 3_600_000_000}

    defstruct [:id, :interval, :tolerance]

    @type t :: %__MODULE__{id: term(), interval: pos_integer(), tolerance: non_neg_integer()}

    @typedoc "What `init/1` answers and `call/2` takes."
    @type config :: %{
            limiter: t(),
            key: :client_ip | {module(), atom()},
            on_limit: nil | {module(), atom()},
            now: :monotonic | (-> integer())
          }

    @doc """
    A limiter: `id` names it, `rate: {count, :second | :minute | :hour}` is its
    average, and `burst` (default `count`) the most requests it takes at once.
    `{:ok, limiter}`, or `{:error, faults}` naming every option it can't honor
    (`Macaw.Plug.Fault`).
    """
    @spec new(term(), keyword()) :: {:ok, t()} | {:error, [Fault.t()]}
    def new(id, opts) when is_list(opts) do
      rate = rate(Keyword.fetch(opts, :rate))
      burst = burst(Keyword.fetch(opts, :burst))

      case {rate, burst} do
        {{:ok, count, period}, {:ok, burst}} ->
          interval = max(1, div(@periods[period], count))
          burst = if burst == :count, do: count, else: burst
          {:ok, %__MODULE__{id: id, interval: interval, tolerance: (burst - 1) * interval}}

        _ ->
          {:error, for({:error, fault} <- [rate, burst], do: fault)}
      end
    end

    def new(_id, opts), do: {:error, [not_keyword(opts)]}

    @doc """
    `new/2`, or an `ArgumentError` with every fault's words: a limiter written
    in a host's code.
    """
    @spec new!(term(), keyword()) :: t()
    def new!(id, opts) do
      case new(id, opts) do
        {:ok, limiter} -> limiter
        {:error, faults} -> raise ArgumentError, Fault.message(faults)
      end
    end

    defp rate(:error),
      do: {:error, {[:rate], :required, "rate: is required, {count, :second | :minute | :hour}"}}

    defp rate({:ok, {count, period}})
         when is_integer(count) and count > 0 and is_map_key(@periods, period),
         do: {:ok, count, period}

    defp rate({:ok, other}),
      do:
        {:error,
         {[:rate], :invalid, "rate: #{inspect(other)} is not {count, :second | :minute | :hour}"}}

    defp burst(:error), do: {:ok, :count}
    defp burst({:ok, burst}) when is_integer(burst) and burst > 0, do: {:ok, burst}

    defp burst({:ok, other}),
      do: {:error, {[:burst], :invalid, "burst: #{inspect(other)} is not a positive integer"}}

    defp not_keyword(opts),
      do: {[], :invalid, "options: #{inspect(opts)} is not a keyword list"}

    @doc """
    Takes a slot for `key` at `now` (monotonic microseconds, default the
    clock): `:ok`, or `{:error, seconds_to_wait}`, at least 1.
    """
    @spec check(t(), term(), integer()) :: :ok | {:error, pos_integer()}
    def check(%__MODULE__{} = limiter, key, now \\ System.monotonic_time(:microsecond))
        when is_integer(now) do
      row_key = {limiter.id, key}

      case :ets.lookup(Table, row_key) do
        [] ->
          if :ets.insert_new(Table, {row_key, now + limiter.interval}),
            do: :ok,
            else: check(limiter, key, now)

        [{^row_key, stored} = old] ->
          case decide(limiter, stored, now) do
            {:error, _seconds} = refused ->
              refused

            {:ok, next} ->
              match = [{old, [], [{:const, {row_key, next}}]}]

              if :ets.select_replace(Table, match) == 1,
                do: :ok,
                else: check(limiter, key, now)
          end
      end
    end

    @doc """
    What `check/3` would answer for `key` at `now`, taking no slot: `:ok`, or
    `{:error, seconds_to_wait}`, the same seconds. One lookup and no write, so a
    host can ask on every request whether a key is over its limit while only
    some requests (a refused token, say) take a slot.
    """
    @spec peek(t(), term(), integer()) :: :ok | {:error, pos_integer()}
    def peek(%__MODULE__{} = limiter, key, now \\ System.monotonic_time(:microsecond))
        when is_integer(now) do
      case :ets.lookup(Table, {limiter.id, key}) do
        [] ->
          :ok

        [{_row_key, stored}] ->
          case decide(limiter, stored, now) do
            {:ok, _next} -> :ok
            {:error, _seconds} = refused -> refused
          end
      end
    end

    # The decision for a key whose stored TAT is `stored`, at `now`: `{:ok, next}`, the
    # TAT a slot taken now leaves, or `{:error, seconds}`, rounded up and at least 1.
    # check/3 and peek/3 both decide here, so they can't disagree.
    defp decide(limiter, stored, now) do
      tat = max(stored, now)

      if tat - now > limiter.tolerance,
        do: {:error, max(1, div(tat - now - limiter.tolerance + 999_999, 1_000_000))},
        else: {:ok, tat + limiter.interval}
    end

    @doc """
    The plug's config from its options (`:id`, `:rate`, `:burst`, `:key`,
    `:on_limit`, `:now`): `{:ok, config}`, or `{:error, faults}` naming every
    option that is wrong (`Macaw.Plug.Fault`).
    """
    @spec config(keyword()) :: {:ok, config()} | {:error, [Fault.t()]}
    def config(opts) when is_list(opts) do
      key = Keyword.get(opts, :key, :client_ip)
      on_limit = Keyword.get(opts, :on_limit)
      now = Keyword.get(opts, :now, :monotonic)
      rest = check_key(key) ++ check_on_limit(on_limit) ++ check_now(now)

      case {Keyword.fetch(opts, :id), rest} do
        {{:ok, id}, rest} ->
          case {new(id, opts), rest} do
            {{:ok, limiter}, []} ->
              {:ok, %{limiter: limiter, key: key, on_limit: on_limit, now: now}}

            {{:ok, _limiter}, rest} ->
              {:error, rest}

            {{:error, faults}, rest} ->
              {:error, faults ++ rest}
          end

        {:error, rest} ->
          missing = {[:id], :required, "id: is required, a term naming the limiter"}
          {:error, [missing | limiter_faults(opts)] ++ rest}
      end
    end

    def config(opts), do: {:error, [not_keyword(opts)]}

    @doc """
    `config/1`, or an `ArgumentError` with every fault's words: what `init/1`
    answers, so a pipeline with bad options fails where it is built.
    """
    @spec config!(keyword()) :: config()
    def config!(opts) do
      case config(opts) do
        {:ok, config} -> config
        {:error, faults} -> raise ArgumentError, Fault.message(faults)
      end
    end

    defp limiter_faults(opts) do
      case new(nil, opts) do
        {:ok, _limiter} -> []
        {:error, faults} -> faults
      end
    end

    defp check_key(:client_ip), do: []
    defp check_key({m, f}) when is_atom(m) and is_atom(f), do: []

    defp check_key(other),
      do: [{[:key], :invalid, "key: #{inspect(other)} is not :client_ip or {module, function}"}]

    defp check_on_limit(nil), do: []
    defp check_on_limit({m, f}) when is_atom(m) and is_atom(f), do: []

    defp check_on_limit(other),
      do: [{[:on_limit], :invalid, "on_limit: #{inspect(other)} is not {module, function}"}]

    defp check_now(:monotonic), do: []
    defp check_now(now) when is_function(now, 0), do: []

    defp check_now(other),
      do: [
        {[:now], :invalid, "now: #{inspect(other)} is not :monotonic or a zero-arity function"}
      ]

    @impl true
    # Plug may run init/1 at compile time and embed its result, so the clock
    # is resolved in call/2; a test may pass `now: fun`.
    def init(opts), do: config!(opts)

    @impl true
    def call(conn, %{limiter: limiter} = opts) do
      case check(limiter, key(conn, opts.key), clock(opts.now)) do
        :ok -> conn
        {:error, wait} -> limited(conn, wait, opts.on_limit)
      end
    end

    defp key(conn, :client_ip), do: client_key(conn.remote_ip)
    defp key(conn, {m, f}), do: apply(m, f, [conn])

    # An IPv6 host normally holds a whole /64 (RFC 6177), so it could rotate addresses
    # within it for a fresh bucket, and a fresh row, each (#16). An IPv6 client is counted
    # by its /64; an IPv4 one, or an IPv4-mapped IPv6 one as its IPv4, by its address.
    defp client_key(ip) do
      case Ip.normalize(ip) do
        {a, b, c, d, _, _, _, _} -> {a, b, c, d, 0, 0, 0, 0}
        ipv4 -> ipv4
      end
    end

    defp clock(:monotonic), do: System.monotonic_time(:microsecond)
    defp clock(now) when is_function(now, 0), do: now.()

    defp limited(conn, wait, nil) do
      conn
      |> put_resp_header("retry-after", Integer.to_string(wait))
      |> put_resp_content_type("text/plain")
      |> send_resp(429, "Too many requests; retry in #{wait} s.\n")
      |> halt()
    end

    defp limited(conn, wait, {m, f}) do
      conn
      |> put_resp_header("retry-after", Integer.to_string(wait))
      |> then(&apply(m, f, [&1, wait]))
      |> halt()
    end
  end
end
