defmodule Macaw.Plug.ErrorsTest do
  # Errors are values (spec/00 §5, #7): the value forms, their `!` twins, and no raise on
  # malformed options or on what a request or a source controls.
  #
  # Not async: ClientIp's calls here emit its telemetry events, which are global, and
  # Macaw.Plug.ClientIpTest's default-logger tests count the lines those events log.
  # ExUnit runs sync modules after every async one, so the two never overlap.
  use ExUnit.Case, async: false
  use ExUnitProperties

  import Plug.Test

  alias Macaw.Plug.{BasePath, ClientIp, Fault, Ip, RateLimit, SecurityHeaders, Session}

  doctest Fault

  @plugs [ClientIp, RateLimit, SecurityHeaders, Session, BasePath]
  @keys [
    :id,
    :rate,
    :burst,
    :key,
    :on_limit,
    :now,
    :trusted_proxies,
    :preset,
    :csp,
    :csp_mode,
    :permissions,
    :headers,
    :hsts
  ]

  # Any term, kept small: a large one costs time, not coverage.
  defp small_term, do: scale(term(), &min(&1, 8))

  # A value an option might be given: any term, or one shaped like what an option takes.
  defp option_value do
    one_of([
      small_term(),
      tuple({integer(), member_of([:second, :minute, :hour, :day])}),
      member_of([:client_ip, :monotonic, :strict, :compatible, :enforce, :off, nil, []]),
      tuple({atom(:alphanumeric), atom(:alphanumeric)}),
      list_of(tuple({atom(:alphanumeric), one_of([binary(), small_term()])}), max_length: 3),
      list_of(one_of([binary(), tuple({small_term(), integer()})]), max_length: 3),
      map_of(one_of([binary(), small_term()]), one_of([binary(), constant(nil), small_term()]),
        max_length: 3
      ),
      binary()
    ])
  end

  defp options do
    one_of([
      small_term(),
      list_of(
        one_of([
          tuple({member_of(@keys), option_value()}),
          tuple({atom(:alphanumeric), small_term()}),
          small_term()
        ]),
        max_length: 5
      )
    ])
  end

  defp fault?({path, reason, words}),
    do: is_list(path) and reason in [:unknown_option, :required, :invalid] and is_binary(words)

  defp fault?(_other), do: false

  @tag verifies: "errors-config-values"
  property "each plug's config/1 answers a value over malformed options, and config!/1 raises exactly where it answers an error" do
    check all(opts <- options(), plug <- member_of(@plugs), max_runs: 300) do
      case plug.config(opts) do
        {:ok, config} ->
          assert plug.config!(opts) == config
          assert plug.init(opts) == config
          respond(plug, config)

        {:error, [_ | _] = faults} ->
          assert Enum.all?(faults, &fault?/1)

          assert_raise ArgumentError, Fault.message(faults), fn -> plug.config!(opts) end
          assert_raise ArgumentError, Fault.message(faults), fn -> plug.init(opts) end
      end
    end
  end

  # A response through a config config/1 accepted never raises on what the plug itself
  # writes (a host's callback may: it is the host's code).
  defp respond(SecurityHeaders, config) do
    conn(:get, "/")
    |> SecurityHeaders.call(config)
    |> SecurityHeaders.put_script_hash("a()")
    |> Plug.Conn.send_resp(200, "")
  end

  defp respond(ClientIp, {:static, _} = config),
    do: ClientIp.call(%{conn(:get, "/") | remote_ip: {10, 0, 0, 1}}, config)

  defp respond(_plug, _config), do: :ok

  def answer(term), do: term

  @tag verifies: "errors-request-input"
  property "ClientIp never raises on X-Forwarded-For bytes or a dynamic list's answer" do
    check all(
            forwarded <- list_of(binary(), max_length: 3),
            answer <-
              one_of([
                small_term(),
                list_of(one_of([binary(), tuple({small_term(), integer()}), small_term()]),
                  max_length: 4
                )
              ]),
            max_runs: 300
          ) do
      conn = %{
        conn(:get, "/")
        | remote_ip: {10, 0, 0, 1},
          req_headers: for(value <- forwarded, do: {"x-forwarded-for", value})
      }

      static = ClientIp.call(conn, ClientIp.init(trusted_proxies: ["10.0.0.0/8"]))
      assert :inet.is_ip_address(static.remote_ip)

      dynamic =
        ClientIp.call(conn, ClientIp.init(trusted_proxies: {__MODULE__, :answer, [answer]}))

      assert :inet.is_ip_address(dynamic.remote_ip)

      for value <- forwarded do
        assert Ip.parse(value) == nil or :inet.is_ip_address(Ip.parse(value))
        assert match?({:ok, _}, Ip.parse_cidr(value)) or match?({:error, _}, Ip.parse_cidr(value))
      end
    end
  end

  @tag verifies: "errors-request-input"
  test "an X-Forwarded-For entry that isn't UTF-8 is no address, and a dynamic answer that isn't a list trusts nothing" do
    assert Ip.parse(<<0xFF, ?1>>) == nil
    assert {:error, _} = Ip.parse_cidr(<<0xFF>>)

    conn = %{
      conn(:get, "/")
      | remote_ip: {10, 0, 0, 1},
        req_headers: [{"x-forwarded-for", <<0xFF>>}]
    }

    assert ClientIp.call(conn, ClientIp.init(trusted_proxies: ["10.0.0.0/8"])).remote_ip ==
             {10, 0, 0, 1}

    ref = make_ref()

    :telemetry.attach(
      "errors-test-#{inspect(ref)}",
      [:macaw_plug, :client_ip, :bad_proxy_entry],
      &__MODULE__.forward/4,
      {self(), ref}
    )

    for answer <- [:nope, [{{"a", 1, 2, 3}, 8}], [{{10, 0, 0, 0}, 33}]] do
      config = ClientIp.init(trusted_proxies: {__MODULE__, :answer, [answer]})

      conn = %{
        conn(:get, "/")
        | remote_ip: {10, 0, 0, 1},
          req_headers: [{"x-forwarded-for", "203.0.113.9"}]
      }

      assert ClientIp.call(conn, config).remote_ip == {10, 0, 0, 1}
      assert_received {^ref, %{entry: _, reason: reason}} when is_binary(reason)
    end

    :telemetry.detach("errors-test-#{inspect(ref)}")
  end

  def forward(_event, _measurements, metadata, {pid, ref}), do: send(pid, {ref, metadata})

  @tag verifies: "errors-value-twins"
  test "the value forms answer faults by path where their ! twins raise, and the value where they answer it" do
    rate = "rate: {0, :second} is not {count, :second | :minute | :hour}"
    burst = "burst: 0 is not a positive integer"

    assert RateLimit.new(:x, rate: {0, :second}, burst: 0) ==
             {:error, [{[:rate], :invalid, rate}, {[:burst], :invalid, burst}]}

    assert_raise ArgumentError, rate <> "\n" <> burst, fn ->
      RateLimit.new!(:x, rate: {0, :second}, burst: 0)
    end

    assert {:error, [{[], :invalid, _}]} = RateLimit.new(:x, :nope)
    assert {:ok, limiter} = RateLimit.new(:x, rate: {1, :second})
    assert RateLimit.new!(:x, rate: {1, :second}) == limiter

    assert {:error, [{[:directives, 0], :invalid, d}, {[:hashes, 0], :invalid, h}]} =
             SecurityHeaders.policy([{"img-src", "x"}], [1])

    assert_raise ArgumentError, d <> "\n" <> h, fn ->
      SecurityHeaders.policy!([{"img-src", "x"}], [1])
    end

    assert {:ok, policy} = SecurityHeaders.policy()
    assert SecurityHeaders.policy!() == policy

    assert SecurityHeaders.permissions_policy(camera: nil) ==
             {:error,
              [
                {[:permissions, 0], :invalid,
                 "permissions: {:camera, nil} is not {feature, allowlist}"}
              ]}

    assert_raise ArgumentError, "permissions: {:camera, nil} is not {feature, allowlist}", fn ->
      SecurityHeaders.permissions_policy!(camera: nil)
    end

    assert {:ok, "camera=()"} = SecurityHeaders.permissions_policy(camera: :none)
  end

  @tag verifies: "errors-config-values"
  test "config/1 answers every fault, each at its path" do
    assert {:error, faults} =
             SecurityHeaders.config(
               csp: [img_src: "a\nb"],
               headers: %{"X-A" => "1", "x-b" => 2},
               preset: :loose,
               bogus: 1
             )

    assert Enum.map(faults, fn {path, reason, _} -> {path, reason} end) == [
             {[3], :unknown_option},
             {[:preset], :invalid},
             {[:csp, 0], :invalid},
             {[:headers, "X-A"], :invalid},
             {[:headers, "x-b"], :invalid}
           ]

    assert {:error, [{[:trusted_proxies], :invalid, _}]} = ClientIp.config(trusted_proxies: :x)

    assert {:error, faults} = RateLimit.config(rate: {1, :second}, key: "x", now: 5)

    assert Enum.map(faults, fn {path, reason, _} -> {path, reason} end) == [
             {[:id], :required},
             {[:key], :invalid},
             {[:now], :invalid}
           ]

    assert {:error, [{[], :invalid, _}]} = SecurityHeaders.config(%{})
  end
end
