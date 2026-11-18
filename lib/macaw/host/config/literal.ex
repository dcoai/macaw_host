defmodule Macaw.Host.Config.Literal do
  @moduledoc """
  The literal `config.exs` on a host's data volume: a map that is parsed,
  never evaluated.

  Anything that isn't a literal (a call, a variable, string interpolation, a
  module attribute) is a fault, and **every** fault is reported at once, each
  with its line. Literals are atoms, strings, numbers (negative ones
  included), lists, maps and tuples of any size. Parsing never creates an
  atom: a name that doesn't already exist is a fault, so a typo can't grow
  the atom table and can't silently become a new setting.
  """

  @doc """
  `read/1`'s `!` twin: the map in `path` (`%{}` when the file doesn't
  exist), raising `ArgumentError` with `read/1`'s faults, one per line.
  """
  @spec read!(Path.t()) :: map()
  def read!(path) do
    case read(path) do
      {:ok, map} -> map
      {:error, faults} -> raise ArgumentError, Enum.join(faults, "\n")
    end
  end

  @doc """
  As `read!/1`, without raising: `{:ok, map}` (`%{}` when the file doesn't
  exist) or `{:error, faults}`, every parse fault, or the one reason the
  file can't be read.
  """
  @spec read(Path.t()) :: {:ok, map()} | {:error, [String.t()]}
  def read(path) do
    case File.read(path) do
      {:ok, text} -> parse(text, path)
      {:error, :enoent} -> {:ok, %{}}
      {:error, reason} -> {:error, ["cannot read #{path}: #{:file.format_error(reason)}"]}
    end
  end

  @doc "`parse/2`'s `!` twin: the map, raising `ArgumentError` listing every fault."
  @spec parse!(String.t(), Path.t()) :: map()
  def parse!(text, path \\ "config.exs") do
    case parse(text, path) do
      {:ok, map} -> map
      {:error, faults} -> raise ArgumentError, Enum.join(faults, "\n")
    end
  end

  @doc """
  Parses text to a literal map, or `{:error, faults}`, one message per fault.
  Also parses a single value someone typed (`ctl config set`) with
  `parse_value/2`.
  """
  @spec parse(String.t(), Path.t()) :: {:ok, map()} | {:error, [String.t()]}
  def parse(text, path \\ "config.exs") do
    case quoted(text, path) do
      {:ok, {:%{}, _, _} = ast} -> literal(ast, path)
      {:ok, _} -> {:error, ["#{path} must contain a single literal map"]}
      {:error, _} = error -> error
    end
  end

  @doc "Parses one literal value (a string, number, atom, list, map or tuple)."
  @spec parse_value(String.t(), String.t()) :: {:ok, term()} | {:error, [String.t()]}
  def parse_value(text, label \\ "value") do
    with {:ok, ast} <- quoted(text, label), do: literal(ast, label)
  end

  @doc """
  Writes a map as the file's literal text, atomically (a temporary file,
  mode 0600, then a rename), so a crash leaves the old file or the new one,
  never a partial one. `header` is a comment block for the top. `:ok`, or
  `{:error, faults}`, the one `"cannot write <path>: <reason>"`, when the
  directory or the file can't be written.
  """
  @spec write(Path.t(), map(), String.t()) :: :ok | {:error, [String.t()]}
  def write(path, map, header \\ "") when is_map(map) do
    body =
      map
      |> Enum.sort()
      |> Enum.map_join(",\n", fn {key, value} -> "  #{encode(key)} => #{encode(value)}" end)

    comments = header |> String.split("\n", trim: true) |> Enum.map_join(&"# #{&1}\n")
    text = comments <> "%{\n" <> body <> "\n}\n"

    tmp = path <> ".tmp"

    # Made 0600 while still empty: the file may hold a password, and there
    # is then no moment when it is readable by others.
    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, ""),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.write(tmp, text),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} -> {:error, ["cannot write #{path}: #{:file.format_error(reason)}"]}
    end
  end

  @doc "`write/3`'s `!` twin: `:ok`, raising `ArgumentError` with its fault."
  @spec write!(Path.t(), map(), String.t()) :: :ok
  def write!(path, map, header \\ "") when is_map(map) do
    case write(path, map, header) do
      :ok -> :ok
      {:error, faults} -> raise ArgumentError, Enum.join(faults, "\n")
    end
  end

  # The literal text of a value, which reads back as the same value whatever
  # the tokenizer's grapheme rules. `inspect/2` is not enough: it leaves
  # non-ASCII codepoints raw, and Elixir's tokenizer can't close a string or
  # quoted atom whose last codepoint is Grapheme_Cluster_Break=Prepend
  # (U+0600, U+11A84, ...): the prepend joins the closing quote into one
  # grapheme, and the file no longer parses (#42). So every string, and
  # every atom that isn't plain ASCII, is written with only ASCII inside its
  # quotes, each other codepoint as `\u{...}`. Lists are written element by
  # element (never as a ~c sigil, a call), and nothing is ever truncated.
  defp encode(value) when is_map(value) do
    "%{" <>
      Enum.map_join(Enum.sort(value), ", ", fn {k, v} -> "#{encode(k)} => #{encode(v)}" end) <>
      "}"
  end

  defp encode(value) when is_list(value), do: "[" <> Enum.map_join(value, ", ", &encode/1) <> "]"

  defp encode(value) when is_tuple(value),
    do: "{" <> Enum.map_join(Tuple.to_list(value), ", ", &encode/1) <> "}"

  defp encode(value) when is_binary(value) do
    if String.valid?(value), do: ~s("#{escape(value)}"), else: inspect(value, limit: :infinity)
  end

  defp encode(value) when is_atom(value) do
    text = inspect(value)
    if ascii?(text), do: text, else: ~s(:"#{escape(Atom.to_string(value))}")
  end

  defp encode(value), do: inspect(value, limit: :infinity)

  defp ascii?(text), do: text |> :binary.bin_to_list() |> Enum.all?(&(&1 < 0x80))

  defp escape(string), do: for(<<c::utf8 <- string>>, into: "", do: escape_codepoint(c))

  defp escape_codepoint(?"), do: ~S(\")
  defp escape_codepoint(?\\), do: ~S(\\)
  # `#{` would interpolate; `\#` is always a plain `#`.
  defp escape_codepoint(?#), do: ~S(\#)
  defp escape_codepoint(c) when c in 0x20..0x7E, do: <<c>>
  defp escape_codepoint(c), do: "\\u{" <> Integer.to_string(c, 16) <> "}"

  defp quoted(text, label) do
    case Code.string_to_quoted(text, existing_atoms_only: true, columns: false) do
      {:ok, ast} ->
        {:ok, ast}

      {:error, {meta, message, token}} ->
        {:error, ["#{label}:#{meta[:line]}: #{message(message)}#{token}"]}
    end
  end

  # The parser's message is text, or `{prefix, suffix}` around the token
  # (`end` alone: "unexpected reserved word: "), never to be interpolated as is.
  defp message({prefix, suffix}), do: prefix <> suffix
  defp message(message), do: message

  # Walks the AST, collecting every fault; values are built only when none.
  defp literal(ast, label) do
    case walk(ast, label) do
      {:ok, value} -> {:ok, value}
      {:error, faults} -> {:error, Enum.reverse(faults)}
    end
  end

  defp walk({:%{}, _, pairs}, label) when is_list(pairs) do
    with {:ok, pairs} <- walk_all(pairs, label), do: {:ok, Map.new(pairs)}
  end

  defp walk({:{}, _, items}, label) when is_list(items) do
    with {:ok, items} <- walk_all(items, label), do: {:ok, List.to_tuple(items)}
  end

  defp walk({:-, _, [n]}, _label) when is_number(n), do: {:ok, -n}
  defp walk(list, label) when is_list(list), do: walk_all(list, label)

  defp walk({a, b}, label) do
    case {walk(a, label), walk(b, label)} do
      {{:ok, a}, {:ok, b}} -> {:ok, {a, b}}
      {x, y} -> {:error, faults(y) ++ faults(x)}
    end
  end

  defp walk(term, _label) when is_atom(term) or is_binary(term) or is_number(term),
    do: {:ok, term}

  defp walk(ast, label) do
    line = ast |> elem(1) |> Keyword.get(:line, "?")
    {:error, ["#{label}:#{line}: not a literal: #{Macro.to_string(ast)}"]}
  end

  defp walk_all(items, label) do
    Enum.reduce(items, {:ok, []}, fn item, acc ->
      case {acc, walk(item, label)} do
        {{:ok, values}, {:ok, value}} -> {:ok, [value | values]}
        {{:ok, _}, {:error, f}} -> {:error, f}
        {{:error, f0}, result} -> {:error, faults(result) ++ f0}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end

  defp faults({:error, f}), do: f
  defp faults({:ok, _}), do: []
end
