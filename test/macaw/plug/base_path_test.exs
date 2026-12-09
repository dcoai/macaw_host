defmodule Macaw.Plug.BasePathTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Plug.Test

  alias Macaw.Host.Config
  alias Macaw.Plug.BasePath

  @moduletag :tmp_dir

  @proxy {10, 0, 0, 2}

  # An app of its own per test, its base_path loaded from its own config.exs.
  defp app_at(base_path, %{tmp_dir: dir, test: test}) do
    app = :"macaw_host_prefix_#{:erlang.phash2(test)}"
    file = Path.join([dir, Atom.to_string(app), "config.exs"])
    File.mkdir_p!(Path.dirname(file))
    specs = [{:base_path, :base_path, nil}]
    if base_path, do: {:ok, _} = Config.put!(file, specs, "base_path", inspect(base_path))
    {:ok, _} = Config.load(app, specs, path: file, env_prefix: "MACAW_HOST_PREFIX_TEST")
    {app, :base_path}
  end

  defp request(where, peer, prefix) do
    conn = %{conn(:get, "/x") | remote_ip: peer}
    conn = if prefix, do: Plug.Conn.put_req_header(conn, "x-forwarded-prefix", prefix), else: conn
    plug = BasePath.init(base_path: where, trusted_proxies: ["10.0.0.0/8"])
    BasePath.call(conn, plug)
  end

  @tag verifies: "prefix-health"
  test "a trusted proxy's prefix that differs from the base path is a warning naming both; a match is ok",
       context do
    kids = app_at("/kids", context)
    assert BasePath.health(kids) == :ok

    request(kids, @proxy, "/kids")
    assert BasePath.health(kids) == :ok

    log = capture_log(fn -> request(kids, @proxy, "/kid") end)

    assert log =~
             ~s(X-Forwarded-Prefix "/kid" from a trusted proxy differs from the base path "/kids")

    assert BasePath.health(kids) ==
             {:warn, ~s(a trusted proxy sent X-Forwarded-Prefix "/kid", but base_path is "/kids")}

    # At the root, a proxy at the root sends "" or "/"; one at a path is the mismatch.
    root = app_at(nil, %{context | test: {context.test, :root}})
    request(root, @proxy, "/")
    request(root, @proxy, "")
    assert BasePath.health(root) == :ok
    request(root, @proxy, "/snow")

    assert BasePath.health(root) ==
             {:warn,
              ~s(a trusted proxy sent X-Forwarded-Prefix "/snow", but base_path is the root)}
  end

  @tag verifies: "prefix-trust"
  test "the header is read only from a trusted proxy, and the conn passes on unchanged",
       context do
    kids = app_at("/kids", context)

    conn = request(kids, {203, 0, 113, 9}, "/other")
    assert BasePath.health(kids) == :ok
    refute conn.halted
    assert conn.path_info == ["x"]
    assert conn.script_name == []

    request(kids, @proxy, nil)
    assert BasePath.health(kids) == :ok

    # A dynamic trust list is asked as Macaw.Plug.ClientIp asks it.
    plug = BasePath.init(base_path: kids, trusted_proxies: {__MODULE__, :proxies, []})

    BasePath.call(
      Plug.Conn.put_req_header(
        %{conn(:get, "/") | remote_ip: @proxy},
        "x-forwarded-prefix",
        "/k"
      ),
      plug
    )

    assert {:warn, _} = BasePath.health(kids)
  end

  def proxies, do: ["10.0.0.0/8"]

  @tag verifies: "prefix-writes-once"
  test "a matching request writes nothing, and a mismatch is written once however often it is sent",
       context do
    kids = app_at("/kids", context)
    key = {BasePath, kids}

    for _ <- 1..50, do: request(kids, @proxy, "/kids")
    assert :persistent_term.get(key, :none) == :none

    log = capture_log(fn -> for _ <- 1..50, do: request(kids, @proxy, "/kid") end)
    assert length(String.split(log, "differs from the base path")) == 2
    assert :persistent_term.get(key) == {"/kid", "/kids"}
  end

  @tag verifies: "prefix-config"
  test "config/1 names every option that is wrong" do
    assert BasePath.config(trusted_proxies: [:nope], color: :red) ==
             {:error,
              [
                {[:base_path], :required, "base_path: is required, {app, setting}"},
                {[:color], :unknown_option, ":color is not an option of Macaw.Plug.BasePath"},
                {[:trusted_proxies, 0], :invalid,
                 "trusted_proxies: :nope is not an address or a CIDR"}
              ]}

    assert {:error, [{[:base_path], :invalid, ~s(base_path: "/kids" is not {app, setting})}]} =
             BasePath.config(base_path: "/kids")

    assert {:ok, %{base_path: {:app, :base_path}, trusted: {:static, []}}} =
             BasePath.config(base_path: {:app, :base_path})

    assert_raise ArgumentError, "base_path: is required, {app, setting}", fn ->
      BasePath.config!([])
    end
  end
end
