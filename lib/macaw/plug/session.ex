# A plug, compiled where plug is present (macaw_host's plug is optional; spec/09).
if Code.ensure_loaded?(Plug) do
  defmodule Macaw.Plug.Session do
    @moduledoc """
    `Plug.Session` with its cookie on the app's base path (spec/13 §3).

    Apps served below path prefixes on one host share an origin. A session cookie
    on `/`, `Plug.Session`'s default, goes to every app on the host, so each app
    would receive every other's. On the base path (`Macaw.Host.BasePath`) it goes
    to its own app only.

    The base path is a runtime setting, but an endpoint builds its plugs when it
    compiles, so this plug reads it on each request, from the app's configuration,
    and runs `Plug.Session` with it as the cookie's `:path`:

        plug Macaw.Plug.Session, Keyword.put(@session_options, :base_path, {:my_app, :base_path})

    `:base_path` is `{app, setting}`, read with `Macaw.Host.Config.get/2`; `nil`,
    the root, is the path `/`. Every other option is `Plug.Session`'s, which needs
    `:store` and `:key`; `:path` is refused, since the base path sets it. A path is
    not a security boundary: apps on one host share an origin (spec/13 §3).
    """

    @behaviour Plug

    alias Macaw.Host.Config
    alias Macaw.Plug.Fault

    @typedoc "What `config/1` answers: `Plug.Session`'s options and where the base path is."
    @type config :: %{session: keyword(), base_path: {atom(), atom()}}

    @doc """
    The plug's config from its options: `{:ok, config}`, or `{:error, faults}`
    naming every option that is wrong (`Macaw.Plug.Fault`): a missing or malformed
    `:base_path`, `:store` or `:key`, and a `:path`.
    """
    @spec config(keyword()) :: {:ok, config()} | {:error, [Fault.t()]}
    def config(opts) when is_list(opts) do
      if Keyword.keyword?(opts) do
        faults = base_path(opts) ++ store(opts) ++ key(opts) ++ path(opts)

        case faults do
          [] ->
            {:ok, %{session: Keyword.delete(opts, :base_path), base_path: opts[:base_path]}}

          faults ->
            {:error, faults}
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

    @doc """
    `config!/1`, with `Plug.Session` initialized from its options once, where the
    pipeline is built: a store option it refuses (the cookie store's missing
    `:signing_salt`) fails there, by `Plug.Session`'s own words, not on every request.
    """
    @impl true
    def init(opts) do
      config = config!(opts)
      %{config | session: Plug.Session.init(config.session)}
    end

    # Plug.Session keeps its cookie options in its config's :cookie_opts, so the path
    # is put there per request, the store initialized once. The tests' round trip
    # holds that shape (spec/13 §3): a Plug.Session without it fails them, by name.
    @impl true
    def call(conn, %{session: %{cookie_opts: cookie_opts} = session, base_path: {app, name}}) do
      path = Config.get(app, name) || "/"
      Plug.Session.call(conn, %{session | cookie_opts: Keyword.put(cookie_opts, :path, path)})
    end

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

    defp store(opts) do
      case Keyword.fetch(opts, :store) do
        {:ok, store} when is_atom(store) ->
          []

        {:ok, other} ->
          [{[:store], :invalid, "store: #{inspect(other)} is not a module or :cookie"}]

        :error ->
          [{[:store], :required, "store: is required, as Plug.Session's"}]
      end
    end

    defp key(opts) do
      case Keyword.fetch(opts, :key) do
        {:ok, key} when is_binary(key) and key != "" ->
          []

        {:ok, other} ->
          [{[:key], :invalid, "key: #{inspect(other)} is not a cookie name"}]

        :error ->
          [{[:key], :required, "key: is required, the cookie's name"}]
      end
    end

    defp path(opts) do
      if Keyword.has_key?(opts, :path),
        do: [{[:path], :invalid, "path: is the base path's, set from base_path:"}],
        else: []
    end

    defp not_keyword(opts),
      do: {[], :invalid, "options: #{inspect(opts)} is not a keyword list"}
  end
end
