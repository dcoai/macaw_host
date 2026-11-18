defmodule Macaw.Host.Secrets do
  @moduledoc """
  Secrets the system generates itself (`secret_key_base`, signing and
  sealing keys), kept in the data directory, readable by their owner only.

  A host never holds a secret it must not lose: the app generates it on
  first boot, and it travels with the data. An explicit env var still wins,
  in the app's own configuration.

  - **Generated once**, 64 random bytes by default, base64.
  - **Written atomically:** a temporary file, mode 0600, then a rename, so
    a crash leaves no partial secret and no window where the file is
    readable by others.
  - **Checked on every read:** a file readable by group or others is an
    error naming the file and its mode, rather than a secret that may have
    leaked.
  - **Restorable:** `put/3` writes a given secret, for a restore from
    backup.

  Each answers a value: `ensure/3` is `{:ok, secret}` or `{:error, why}`,
  and `put/3` `:ok` or `{:error, why}`. `ensure!/3` and `put!/3` are their
  `!` twins, raising `ArgumentError` with `why`, for a host's boot.
  """

  import Bitwise

  @doc """
  The secret stored at `data_dir/name`, generating `bytes` random bytes
  (base64) on first use: `{:ok, secret}`, or `{:error, why}` when the file
  is readable by group or others, can't be read, or can't be written.
  """
  @spec ensure(Path.t(), String.t(), pos_integer()) :: {:ok, String.t()} | {:error, String.t()}
  def ensure(data_dir, name, bytes \\ 64) do
    path = Path.join(data_dir, name)

    case File.read(path) do
      {:ok, secret} ->
        with :ok <- check_mode(path), do: {:ok, String.trim(secret)}

      {:error, :enoent} ->
        secret = bytes |> :crypto.strong_rand_bytes() |> Base.encode64()
        with :ok <- write(path, secret), do: {:ok, secret}

      {:error, reason} ->
        {:error, "cannot read #{path}: #{:file.format_error(reason)}"}
    end
  end

  @doc "`ensure/3`'s `!` twin: the secret, raising `ArgumentError` with the error's words."
  @spec ensure!(Path.t(), String.t(), pos_integer()) :: String.t()
  def ensure!(data_dir, name, bytes \\ 64) do
    case ensure(data_dir, name, bytes) do
      {:ok, secret} -> secret
      {:error, why} -> raise ArgumentError, why
    end
  end

  @doc """
  Writes a known secret (a restore from backup), the same way a generated
  one is written: `:ok`, or `{:error, why}` when it isn't a non-empty
  string or can't be written.
  """
  @spec put(Path.t(), String.t(), String.t()) :: :ok | {:error, String.t()}
  def put(data_dir, name, secret) when is_binary(secret) and byte_size(secret) > 0 do
    write(Path.join(data_dir, name), secret)
  end

  def put(data_dir, name, _secret),
    do: {:error, "the secret for #{Path.join(data_dir, name)} must be a non-empty string"}

  @doc "`put/3`'s `!` twin: `:ok`, raising `ArgumentError` with the error's words."
  @spec put!(Path.t(), String.t(), String.t()) :: :ok
  def put!(data_dir, name, secret) do
    case put(data_dir, name, secret) do
      :ok -> :ok
      {:error, why} -> raise ArgumentError, why
    end
  end

  defp write(path, secret) do
    tmp = path <> ".tmp"

    # Created 0600 before any secret is in it, so there is no readable window.
    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, ""),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.write(tmp, secret),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} -> {:error, "cannot write #{path}: #{:file.format_error(reason)}"}
    end
  end

  defp check_mode(path) do
    case File.stat(path) do
      {:ok, %File.Stat{mode: mode}} when (mode &&& 0o077) != 0 ->
        {:error,
         "#{path} is readable by group or others (mode #{Integer.to_string(mode &&& 0o777, 8)}); it must be 0600"}

      {:ok, %File.Stat{}} ->
        :ok

      {:error, reason} ->
        {:error, "cannot read #{path}: #{:file.format_error(reason)}"}
    end
  end
end
