defmodule Macaw.Plug.Fault do
  @moduledoc """
  What is wrong with a plug's options, as a value.

  A plug's `config/1` answers `{:ok, config}` or `{:error, faults}`, every
  fault at once. A fault is `{path, reason, words}`:

    * `path`, where in the options it is: `[:rate]`, `[:csp, 2]` (the third
      `csp:` entry), `[:headers, "x-frame-options"]`, `[0]` (the first option,
      when the option itself is wrong);
    * `reason`, an atom a caller can match: `:unknown_option`, `:required`,
      `:invalid`;
    * `words`, the sentence a person reads: `"burst: 0 is not a positive integer"`.

  A host that wants the raise asks for it by name: each value form has a `!`
  twin (`config!/1`, which `init/1` calls) raising `ArgumentError` with every
  fault's words, one per line.
  """

  @type path :: [atom() | non_neg_integer() | String.t()]
  @type reason :: :unknown_option | :required | :invalid
  @type t :: {path(), reason(), String.t()}

  @doc """
  The words of every fault, one per line: what a `!` twin raises.

      iex> Macaw.Plug.Fault.message([{[:burst], :invalid, "burst: 0 is not a positive integer"}])
      "burst: 0 is not a positive integer"
  """
  @spec message([t()]) :: String.t()
  def message(faults), do: Enum.map_join(faults, "\n", fn {_path, _reason, words} -> words end)
end
