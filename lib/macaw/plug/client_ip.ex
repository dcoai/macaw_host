# A plug, compiled where plug is present (macaw_host's plug is optional; spec/09).
if Code.ensure_loaded?(Plug) do
  defmodule Macaw.Plug.ClientIp do
    @moduledoc """
    The client's address behind trusted proxies.

    When the connection's peer is a trusted proxy, the client is the right-most
    `X-Forwarded-For` entry that is not itself a trusted proxy; entries to its
    left could have been written by the client. Otherwise the client is the
    peer, and the header is ignored. The plug sets `conn.remote_ip` to the
    client, so logging, rate limits and everything downstream key on the right
    address, and keeps the socket peer in `conn.private.macaw_plug_peer`.

        plug Macaw.Plug.ClientIp, trusted_proxies: ["10.0.0.0/8", "fd00::/8"]

    **Trusted proxies default to none.** With none trusted, every client is its
    peer: behind a reverse proxy that means every visitor looks like the
    proxy, which is wrong but never spoofable. The `:trusted_proxies` option
    takes CIDRs or single addresses, or `{module, function, args}` returning
    them, called on every request, for a list that changes at runtime. A
    malformed entry raises at `init/1`, naming it. `init/1` compiles a static
    list once (`compile/1`), so a request checks each proxy with one integer
    compare; a dynamic function's raw answer is compiled on each call, and one
    that answers what `compile/1` built is used as it is.

    **A forwarded request from an untrusted peer** (it sent `X-Forwarded-For`,
    but its address isn't trusted) is served as usual, with the header
    ignored, and emits the telemetry event
    `[:macaw_plug, :client_ip, :untrusted_forward]` with the peer in its
    metadata. It usually means a proxy in front of the app is missing from
    the trusted list. `attach_default_logger/1` logs it at most once per
    interval.
    """

    @behaviour Plug

    require Logger

    alias Macaw.Plug.{Fault, Ip}

    @event [:macaw_plug, :client_ip, :untrusted_forward]
    @bad_entry [:macaw_plug, :client_ip, :bad_proxy_entry]

    @typedoc "What `init/1` answers and `call/2` takes."
    @type config :: {:static, [Ip.block()]} | {:dynamic, {module(), atom(), list()}}

    @typedoc "A trusted-proxy entry: a CIDR string or address, `{address, prefix}`, or a block."
    @type entry :: String.t() | Ip.cidr() | Ip.block()

    @doc """
    The plug's config from its options: `{:ok, config}`, or `{:error, faults}`
    naming every `:trusted_proxies` entry it can't parse (`Macaw.Plug.Fault`).
    """
    @spec config(keyword()) :: {:ok, config()} | {:error, [Fault.t()]}
    def config(opts) when is_list(opts) do
      case Keyword.get(opts, :trusted_proxies, []) do
        {m, f, a} when is_atom(m) and is_atom(f) and is_list(a) ->
          {:ok, {:dynamic, {m, f, a}}}

        list when is_list(list) ->
          with {:ok, blocks} <- compile(list), do: {:ok, {:static, blocks}}

        other ->
          {:error,
           [
             {[:trusted_proxies], :invalid,
              "trusted_proxies: #{inspect(other)} is not a list or {module, function, args}"}
           ]}
      end
    end

    def config(opts),
      do: {:error, [{[], :invalid, "options: #{inspect(opts)} is not a keyword list"}]}

    @doc """
    `config/1`, or an `ArgumentError` with every fault's words: what `init/1`
    answers, so a pipeline with a malformed proxy list fails where it is built.
    """
    @spec config!(keyword()) :: config()
    def config!(opts) do
      case config(opts) do
        {:ok, config} -> config
        {:error, faults} -> raise ArgumentError, Fault.message(faults)
      end
    end

    @doc """
    A trusted-proxy list compiled for membership: `{:ok, blocks}`, each entry an
    `t:Macaw.Plug.Ip.block/0`, or `{:error, faults}` naming every entry it can't parse, as
    `config/1` names them. `config/1` compiles a static list with it. A dynamic
    `:trusted_proxies` function can answer the blocks, compiled once where the host keeps its
    list, so no request parses them; a block is taken as it is, and any other entry is
    parsed and compiled on the call that answers it.

        iex> Macaw.Plug.ClientIp.compile(["10.0.0.0/8", "192.0.2.1"])
        {:ok, [{:inet, 0x0A000000, 0xFF000000}, {:inet, 0xC0000201, 0xFFFFFFFF}]}
    """
    @spec compile([entry()]) :: {:ok, [Ip.block()]} | {:error, [Fault.t(), ...]}
    def compile(list) when is_list(list) do
      parsed = Enum.with_index(list, fn entry, i -> {i, block(entry)} end)

      case for(
             {i, {:error, reason}} <- parsed,
             do: {[:trusted_proxies, i], :invalid, "trusted_proxies: #{reason}"}
           ) do
        [] -> {:ok, for({_i, {:ok, block}} <- parsed, do: block)}
        faults -> {:error, faults}
      end
    end

    @impl true
    def init(opts), do: config!(opts)

    @impl true
    def call(conn, config), do: put_client(conn, trusted(config))

    @doc """
    The trusted proxies of a config `config/1` answered, as blocks: a static list as
    compiled, a dynamic one asked now, an entry that doesn't parse dropped (and
    reported, as `attach_default_logger/1` says), an answer that isn't a list trusting
    nothing. Another plug that trusts the same proxies (`Macaw.Plug.BasePath`) asks
    here, so the two can't disagree.
    """
    @spec trusted(config()) :: [Ip.block()]
    def trusted({:static, blocks}), do: blocks
    def trusted({:dynamic, {m, f, a}}), do: dynamic_cidrs(apply(m, f, a))

    @doc """
    The client address for a peer, its `X-Forwarded-For` entries (left to
    right, as sent) and the trusted CIDRs.
    """
    @spec resolve(Ip.ip(), [String.t()], [Ip.cidr() | Ip.block()]) :: Ip.ip()
    def resolve(peer, forwarded, trusted) do
      peer = Ip.normalize(peer)

      if Ip.in_any?(peer, trusted) do
        forwarded
        |> Enum.reverse()
        |> Enum.map(&Ip.parse/1)
        |> Enum.reduce_while(peer, fn
          nil, _acc -> {:halt, peer}
          ip, _acc -> if Ip.in_any?(ip, trusted), do: {:cont, ip}, else: {:halt, ip}
        end)
      else
        peer
      end
    end

    @doc "The `X-Forwarded-For` entries of a request, left to right."
    @spec forwarded_for(Plug.Conn.t()) :: [String.t()]
    def forwarded_for(conn) do
      conn
      |> Plug.Conn.get_req_header("x-forwarded-for")
      |> Enum.flat_map(&String.split(&1, ","))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
    end

    @doc "The socket peer of a request this plug has run on, else its `remote_ip`."
    @spec peer(Plug.Conn.t()) :: Ip.ip()
    def peer(conn), do: Map.get(conn.private, :macaw_plug_peer, conn.remote_ip)

    @doc """
    Logs an untrusted forward, and a bad entry in a dynamic trusted-proxy
    list, each at most once per `interval_ms` (default one minute) on this
    node. Returns the telemetry handler's attach result.
    """
    @spec attach_default_logger(pos_integer()) :: :ok | {:error, :already_exists}
    def attach_default_logger(interval_ms \\ 60_000) do
      # The monotonic clock can be negative, so "never logged" is an interval
      # before now, not a fixed sentinel. One slot per event.
      last = :atomics.new(2, signed: true)
      never = System.monotonic_time(:millisecond) - interval_ms
      :atomics.put(last, 1, never)
      :atomics.put(last, 2, never)

      :telemetry.attach_many(
        "macaw-plug-client-ip-logger",
        [@event, @bad_entry],
        &__MODULE__.log/4,
        %{last: last, interval: interval_ms}
      )
    end

    @doc false
    def log(@event, _measurements, %{peer: peer}, config) do
      once(config, 1, fn ->
        "X-Forwarded-For from untrusted peer #{Ip.to_string(peer)}; " <>
          "if it is your proxy, add it to trusted_proxies"
      end)
    end

    def log(@bad_entry, _measurements, %{entry: entry, reason: reason}, config) do
      once(config, 2, fn ->
        "trusted_proxies: ignored #{inspect(entry)} (#{reason}); fix the list it came from"
      end)
    end

    defp once(%{last: last, interval: interval}, slot, message) do
      now = System.monotonic_time(:millisecond)
      before = :atomics.get(last, slot)

      if now - before >= interval and :atomics.compare_exchange(last, slot, before, now) == :ok,
        do: Logger.warning(message.())

      :ok
    end

    defp put_client(conn, trusted) do
      peer = Ip.normalize(conn.remote_ip)
      forwarded = forwarded_for(conn)

      if forwarded != [] and not Ip.in_any?(peer, trusted),
        do: :telemetry.execute(@event, %{count: 1}, %{peer: peer})

      %{conn | remote_ip: resolve(peer, forwarded, trusted)}
      |> Plug.Conn.put_private(:macaw_plug_peer, peer)
    end

    # A dynamic list is read per request, so a bad entry can't fail at init/1. A block,
    # what compile/1 built, is taken as it is; any other entry is compiled here.
    # It is dropped and reported, and the request is served without it: a
    # proxy list that can't be read must never take the site down, and an
    # entry that can't be parsed can't be trusted (#69).
    # An answer that isn't a list is one bad entry: nothing in it is trusted.
    defp dynamic_cidrs(list) when is_list(list) do
      Enum.flat_map(list, fn entry ->
        case block(entry) do
          {:ok, block} ->
            [block]

          {:error, reason} ->
            :telemetry.execute(@bad_entry, %{count: 1}, %{entry: entry, reason: reason})
            []
        end
      end)
    end

    defp dynamic_cidrs(other) do
      reason = "#{inspect(other)} is not a list"
      :telemetry.execute(@bad_entry, %{count: 1}, %{entry: other, reason: reason})
      []
    end

    defp block(entry) do
      if Ip.block?(entry),
        do: {:ok, entry},
        else: with({:ok, cidr} <- parse_entry(entry), do: {:ok, Ip.compile(cidr)})
    end

    # A `{address, prefix}` tuple is taken as it is only when it is one: an address tuple
    # and a prefix its family has, so a malformed one never reaches the membership test.
    defp parse_entry({ip, prefix} = cidr) when is_tuple(ip) and is_integer(prefix) do
      if :inet.is_ip_address(ip) and prefix in 0..if(tuple_size(ip) == 4, do: 32, else: 128),
        do: {:ok, cidr},
        else: {:error, "#{inspect(cidr)} is not an address or a CIDR"}
    end

    defp parse_entry(text) when is_binary(text), do: Ip.parse_cidr(text)
    defp parse_entry(other), do: {:error, "#{inspect(other)} is not an address or a CIDR"}
  end
end
