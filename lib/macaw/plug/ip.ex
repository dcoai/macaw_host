defmodule Macaw.Plug.Ip do
  @moduledoc """
  IP addresses and CIDR blocks: parsing, membership and normalization.

  An IPv4 address that arrives in IPv4-mapped IPv6 form (`::ffff:203.0.113.5`,
  as a dual-stack listener can report its peer) is normalized to its IPv4
  form, so a trusted IPv4 proxy matches however the socket reported it.
  """

  import Bitwise

  @type ip :: :inet.ip_address()
  @type cidr :: {ip(), 0..128}

  @typedoc """
  A CIDR compiled for membership (#24): its family, the network as an integer with the
  bits past the prefix cleared, and the prefix's mask, so a check is one `band` and one
  compare. `compile/1` builds it.
  """
  @type block :: {:inet | :inet6, non_neg_integer(), non_neg_integer()}

  @all4 0xFFFFFFFF
  @all6 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF

  @doc """
  Whether a term is a well-formed `t:block/0`: a family, a mask of a prefix of its width
  (its set bits leading, so its complement plus one is a power of two) and a network with
  no bit set outside the mask.
  """
  @spec block?(term()) :: boolean()
  def block?({:inet, network, mask}), do: block?(network, mask, @all4)
  def block?({:inet6, network, mask}), do: block?(network, mask, @all6)
  def block?(_other), do: false

  defp block?(network, mask, all)
       when is_integer(mask) and mask >= 0 and mask <= all and is_integer(network),
       do: band(bxor(mask, all), bxor(mask, all) + 1) == 0 and band(network, mask) == network

  defp block?(_network, _mask, _all), do: false

  @doc "Parses an address string to a normalized tuple, or returns nil."
  @spec parse(String.t()) :: ip() | nil
  def parse(text) when is_binary(text) do
    # Bytes, not UTF-8: a header can carry any byte, and no address has one outside ASCII.
    case :inet.parse_strict_address(:erlang.binary_to_list(String.trim(text))) do
      {:ok, ip} -> normalize(ip)
      {:error, _} -> nil
    end
  end

  @doc """
  Parses a CIDR (`"10.0.0.0/8"`, `"2001:db8::/32"`) or a single address
  (`"192.0.2.1"`, a /32 or /128) to `{network, prefix}`, or returns an error
  naming what is wrong.
  """
  @spec parse_cidr(String.t()) :: {:ok, cidr()} | {:error, String.t()}
  def parse_cidr(text) when is_binary(text) do
    case String.split(String.trim(text), "/") do
      [addr] -> with_prefix(parse(addr), nil, text)
      [addr, prefix] -> with_prefix(parse(addr), Integer.parse(prefix), text)
      _ -> {:error, "#{inspect(text)} is not an address or a CIDR"}
    end
  end

  defp with_prefix(nil, _, text), do: {:error, "#{inspect(text)} is not an address or a CIDR"}
  defp with_prefix(ip, nil, _), do: {:ok, {ip, bits(ip)}}

  defp with_prefix(ip, {prefix, ""}, text) do
    if prefix in 0..bits(ip),
      do: {:ok, {ip, prefix}},
      else: {:error, "#{inspect(text)} has a prefix outside 0..#{bits(ip)}"}
  end

  defp with_prefix(_, _, text), do: {:error, "#{inspect(text)} has a prefix that is not a number"}

  @doc "Formats an address."
  @spec to_string(ip()) :: String.t()
  def to_string(ip), do: ip |> :inet.ntoa() |> List.to_string()

  @doc "An IPv4-mapped IPv6 address as its IPv4 form; any other address unchanged."
  @spec normalize(ip()) :: ip()
  def normalize({0, 0, 0, 0, 0, 0xFFFF, hi, lo}),
    do: {hi >>> 8, hi &&& 0xFF, lo >>> 8, lo &&& 0xFF}

  def normalize(ip), do: ip

  @doc """
  A CIDR `{network, prefix}` compiled for membership, `t:block/0`: its family, the network
  masked to the prefix as an integer, and the mask. Compile a list once, where it is
  configured, and check addresses against the blocks.

      iex> Macaw.Plug.Ip.compile({{10, 1, 2, 3}, 8})
      {:inet, 0x0A000000, 0xFF000000}
  """
  @spec compile(cidr()) :: block()
  def compile({network, prefix}) do
    {family, int} = to_int(network)
    mask = mask(family, prefix)
    {family, int &&& mask, mask}
  end

  defp mask(:inet, prefix), do: @all4 - ((1 <<< (32 - prefix)) - 1)
  defp mask(:inet6, prefix), do: @all6 - ((1 <<< (128 - prefix)) - 1)

  @doc """
  Whether `ip` is in any of the CIDRs, each a `{network, prefix}` or a compiled
  `t:block/0`. The address is normalized and turned into an integer once; a block is
  then one `band` and one compare, and a `{network, prefix}` is compiled for its check.
  """
  @spec in_any?(ip(), [cidr() | block()]) :: boolean()
  def in_any?(ip, cidrs) do
    {family, int} = ip |> normalize() |> to_int()
    member?(family, int, cidrs)
  end

  defp member?(family, int, [{family, network, mask} | rest]),
    do: (int &&& mask) == network or member?(family, int, rest)

  defp member?(family, int, [{network, _prefix} = cidr | rest]) when is_tuple(network),
    do: member?(family, int, [compile(cidr) | rest])

  defp member?(family, int, [_other_family | rest]), do: member?(family, int, rest)
  defp member?(_family, _int, []), do: false

  @doc "Whether `ip` is in the CIDR `{network, prefix}`. Families never match each other."
  @spec in_cidr?(ip(), cidr()) :: boolean()
  def in_cidr?(ip, {network, _prefix} = cidr) when tuple_size(ip) == tuple_size(network) do
    {family, int} = to_int(ip)
    member?(family, int, [compile(cidr)])
  end

  def in_cidr?(_ip, _cidr), do: false

  defp bits(ip) when tuple_size(ip) == 4, do: 32
  defp bits(ip) when tuple_size(ip) == 8, do: 128

  # An address as its family and integer, its parts read straight from the tuple.
  defp to_int({a, b, c, d}), do: {:inet, a <<< 24 ||| b <<< 16 ||| c <<< 8 ||| d}

  defp to_int({a, b, c, d, e, f, g, h}),
    do:
      {:inet6,
       a <<< 112 ||| b <<< 96 ||| c <<< 80 ||| d <<< 64 ||| e <<< 48 ||| f <<< 32 ||| g <<< 16 |||
         h}
end
