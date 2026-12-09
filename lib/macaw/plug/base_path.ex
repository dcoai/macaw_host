# A plug, compiled where plug is present (macaw_host's plug is optional; spec/09).
if Code.ensure_loaded?(Plug) do
  defmodule Macaw.Plug.BasePath do
    @moduledoc """
    Checks the proxy's prefix against the app's base path, and says so in health
    (spec/13 §5).

    A proxy that mounts the app at a path strips it and sends it as
    `X-Forwarded-Prefix`. When that differs from the app's configured base path
    (`Macaw.Host.BasePath`), every URL the app writes leaves the app: a mismatch in
    the proxy's mount or in the app's config. This plug compares them on each
    request from a trusted proxy and records a mismatch, and `health/1` reports it
    as a warning, so the mismatch shows instead of pages quietly broken:

        plug Macaw.Plug.BasePath, base_path: {:my_app, :base_path}, trusted_proxies: ["10.0.0.0/8"]

        Macaw.Host.Health.report(prefix: fn -> Macaw.Plug.BasePath.health({:my_app, :base_path}) end)

    `:trusted_proxies` is `Macaw.Plug.ClientIp`'s: the header is read only when the
    socket peer is one, since anyone else could send it. **It never changes
    routing:** the conn passes on as it came.

    A matching request writes nothing. A mismatch is recorded, in
    `:persistent_term`, only when it differs from the one recorded, and logged
    once then; it stays until the app restarts, which a corrected base path needs
    anyway.
    """

    @behaviour Plug

    require Logger

    alias Macaw.Host.Config
    alias Macaw.Plug.{ClientIp, Fault, Ip}

    @typedoc "What `init/1` answers and `call/2` takes."
    @type config :: %{base_path: {atom(), atom()}, trusted: ClientIp.config()}

    @doc """
    The plug's config from its options: `{:ok, config}`, or `{:error, faults}`
    naming every option that is wrong (`Macaw.Plug.Fault`): a missing or malformed
    `:base_path`, a `:trusted_proxies` `Macaw.Plug.ClientIp` refuses, and an
    unknown option.
    """
    @spec config(keyword()) :: {:ok, config()} | {:error, [Fault.t()]}
    def config(opts) when is_list(opts) do
      if Keyword.keyword?(opts) do
        trusted = ClientIp.config(Keyword.take(opts, [:trusted_proxies]))
        faults = base_path(opts) ++ unknown(opts) ++ trust_faults(trusted)

        case {faults, trusted} do
          {[], {:ok, trusted}} -> {:ok, %{base_path: opts[:base_path], trusted: trusted}}
          {faults, _trusted} -> {:error, faults}
        end
      else
        {:error, [not_keyword(opts)]}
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

    @impl true
    def init(opts), do: config!(opts)

    @impl true
    def call(conn, %{base_path: {app, name} = where, trusted: trusted}) do
      with [sent] <- Plug.Conn.get_req_header(conn, "x-forwarded-prefix"),
           true <- Ip.in_any?(ClientIp.peer(conn), ClientIp.trusted(trusted)) do
        seen(where, root(sent), Config.get(app, name))
      end

      conn
    end

    @doc """
    The health check for the base path at `{app, setting}`: `:ok`, or
    `{:warn, detail}` naming the prefix a trusted proxy sent and the configured base
    path, when they differed since the app started.
    """
    @spec health({atom(), atom()}) :: :ok | {:warn, String.t()}
    def health({app, name} = where) when is_atom(app) and is_atom(name) do
      case :persistent_term.get(key(where), nil) do
        nil ->
          :ok

        {sent, configured} ->
          {:warn,
           "a trusted proxy sent X-Forwarded-Prefix #{shown(sent)}, " <>
             "but #{name} is #{shown(configured)}"}
      end
    end

    # A mismatch not yet recorded is recorded and logged; a match, or the mismatch
    # already recorded, writes nothing.
    defp seen(_where, same, same), do: :ok

    defp seen(where, sent, configured) do
      mismatch = {sent, configured}

      if :persistent_term.get(key(where), nil) != mismatch do
        :persistent_term.put(key(where), mismatch)

        Logger.warning(
          "X-Forwarded-Prefix #{shown(sent)} from a trusted proxy differs from the base path #{shown(configured)}"
        )
      end

      :ok
    end

    defp key(where), do: {__MODULE__, where}

    # The root is nil, as in the setting: a proxy at the root sends "" or "/".
    defp root(prefix) when prefix in ["", "/"], do: nil
    defp root(prefix), do: prefix

    defp shown(nil), do: "the root"
    defp shown(path), do: inspect(path)

    defp base_path(opts) do
      case Keyword.fetch(opts, :base_path) do
        {:ok, {app, name}} when is_atom(app) and is_atom(name) ->
          []

        {:ok, other} ->
          [{[:base_path], :invalid, "base_path: #{inspect(other)} is not {app, setting}"}]

        :error ->
          [{[:base_path], :required, "base_path: is required, {app, setting}"}]
      end
    end

    defp unknown(opts) do
      for {key, _} <- opts, key not in [:base_path, :trusted_proxies] do
        {[key], :unknown_option, "#{inspect(key)} is not an option of Macaw.Plug.BasePath"}
      end
    end

    defp trust_faults({:ok, _trusted}), do: []
    defp trust_faults({:error, faults}), do: faults

    defp not_keyword(opts),
      do: {[], :invalid, "options: #{inspect(opts)} is not a keyword list"}
  end
end
