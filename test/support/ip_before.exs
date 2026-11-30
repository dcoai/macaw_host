# Macaw.Plug.Ip's membership and Macaw.Plug.ClientIp.resolve/3 as they were before CIDRs
# were compiled to integers at init/1 (v0.2.0, #24), docs removed: the reference the
# properties in client_ip_test.exs hold the compiled checks to, decision for decision.
# Required by that test; never compiled into lib/.
defmodule Macaw.Plug.IpBefore do
  import Bitwise

  alias Macaw.Plug.Ip

  def in_any?(ip, cidrs) do
    ip = Ip.normalize(ip)
    Enum.any?(cidrs, &in_cidr?(ip, &1))
  end

  def in_cidr?(ip, {network, prefix}) when tuple_size(ip) == tuple_size(network) do
    total = bits(ip)
    mask = (1 <<< total) - (1 <<< (total - prefix))
    (to_int(ip) &&& mask) == (to_int(network) &&& mask)
  end

  def in_cidr?(_ip, _cidr), do: false

  def resolve(peer, forwarded, trusted) do
    peer = Ip.normalize(peer)

    if in_any?(peer, trusted) do
      forwarded
      |> Enum.reverse()
      |> Enum.map(&Ip.parse/1)
      |> Enum.reduce_while(peer, fn
        nil, _acc -> {:halt, peer}
        ip, _acc -> if in_any?(ip, trusted), do: {:cont, ip}, else: {:halt, ip}
      end)
    else
      peer
    end
  end

  defp bits(ip) when tuple_size(ip) == 4, do: 32
  defp bits(ip) when tuple_size(ip) == 8, do: 128

  defp to_int(ip) when tuple_size(ip) == 4,
    do: ip |> Tuple.to_list() |> Enum.reduce(0, fn part, acc -> (acc <<< 8) + part end)

  defp to_int(ip) when tuple_size(ip) == 8,
    do: ip |> Tuple.to_list() |> Enum.reduce(0, fn part, acc -> (acc <<< 16) + part end)
end
