defmodule Macaw.Host.BasePath do
  @moduledoc """
  The path prefix an app is served below, behind a proxy that strips it (spec/13).

  A proxy that mounts an app at `/kids` and strips the prefix sends it `/x` for
  `/kids/x`, so the app routes as it always did, but every URL it writes must carry
  `/kids`. Phoenix takes that prefix from the endpoint's `url: [path: …]` at boot, so it
  is configuration: one setting of the type `:base_path` (`Macaw.Host.Config.Types`),
  `nil` to be served at the root.

      @settings [{:base_path, :base_path, nil}, ...]

      # the endpoint's init/2, or runtime.exs
      config = Macaw.Host.BasePath.endpoint_config(config, Macaw.Host.Config.get(:my_app, :base_path))

  A base path is `nil`, or `/` followed by segments of letters, digits, `-`, `.`, `_` and
  `~`, joined by single slashes, with no trailing slash and no `.` or `..` segment:
  `/kids`, `/apps/kids`.
  """

  @typedoc "Where an app is served: `nil` at the root, else a prefix such as `\"/kids\"`."
  @type t :: nil | String.t()

  @doc """
  Checks a base path: `{:ok, path}` (`nil` the root), or `{:error, why}` naming the
  first thing wrong with it.
  """
  @spec check(term()) :: {:ok, t()} | {:error, String.t()}
  def check(nil), do: {:ok, nil}
  def check("/"), do: {:error, "is the root: leave it unset (nil) to serve at the root"}

  def check("/" <> rest = path) do
    segments = String.split(rest, "/")

    cond do
      String.ends_with?(path, "/") ->
        {:error, "must not end with /"}

      "" in segments ->
        {:error, "has an empty segment (//)"}

      Enum.any?(segments, &(&1 in [".", ".."])) ->
        {:error, "has a . or .. segment"}

      bad = Enum.find(String.graphemes(Enum.join(segments)), &(not segment_char?(&1))) ->
        {:error, outside(bad)}

      true ->
        {:ok, path}
    end
  end

  def check(path) when is_binary(path), do: {:error, "must start with /"}
  def check(_other), do: {:error, "must be #{describe()}"}

  @doc """
  Reads a base path from an env var's text: empty (after trimming) is `nil`, the root;
  anything else is checked as `check/1` does.
  """
  @spec cast(String.t()) :: {:ok, t()} | {:error, String.t()}
  def cast(text) when is_binary(text) do
    case String.trim(text) do
      "" -> {:ok, nil}
      path -> check(path)
    end
  end

  @doc "The type in words, for faults."
  @spec describe() :: String.t()
  def describe, do: "nil or a path such as /app"

  @doc """
  The endpoint's config with the base path in it, `{:ok, config}`: `url[:path]` set,
  keeping the rest of `url`, and `static_url[:path]` only where the config has a
  `static_url` (a CDN, say). Without one, Phoenix builds static paths from `url`, so they
  follow; setting a `static_url` here would replace `url` for them, host and all. `nil`
  leaves the config as it is. A path `check/1` refuses is `{:error, why}`.

  It answers what an endpoint's `init/2` answers, so it can be that callback's body:

      def init(_key, config),
        do: Macaw.Host.BasePath.endpoint_config(config, Macaw.Host.Config.get(:my_app, :base_path))
  """
  @spec endpoint_config(keyword(), t()) :: {:ok, keyword()} | {:error, String.t()}
  def endpoint_config(config, path) when is_list(config) do
    case check(path) do
      {:ok, nil} ->
        {:ok, config}

      {:ok, path} ->
        {:ok,
         config
         |> Keyword.update(:url, [path: path], &Keyword.merge(&1, path: path))
         |> put_static(path)}

      {:error, why} ->
        {:error, "base path #{inspect(path)} #{why}"}
    end
  end

  # Only a static_url the app set: Keyword.update/4 would add one where there is none.
  defp put_static(config, path) do
    if Keyword.get(config, :static_url),
      do: Keyword.update!(config, :static_url, &Keyword.merge(&1, path: path)),
      else: config
  end

  # RFC 3986's unreserved characters: a segment needs no escaping.
  defp segment_char?(<<c>>) when c in ?a..?z or c in ?A..?Z or c in ?0..?9, do: true
  defp segment_char?(c), do: c in ["-", ".", "_", "~"]

  defp outside(char),
    do: "has #{inspect(char)}, outside letters, digits, -, ., _ and ~"
end
