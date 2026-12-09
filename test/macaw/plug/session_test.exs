defmodule Macaw.Plug.SessionTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Macaw.Host.Config
  alias Macaw.Plug.Session

  @moduletag :tmp_dir

  @session [store: :cookie, key: "_app_key", signing_salt: "salt"]
  @secret String.duplicate("k", 64)

  # An app of its own per test, its base_path setting loaded from a config.exs in the
  # test's directory: the configuration a host's endpoint reads at each request.
  defp app_at(base_path, %{tmp_dir: dir, test: test}) do
    app = :"macaw_host_session_#{:erlang.phash2(test)}"
    file = Path.join([dir, Atom.to_string(app), "config.exs"])
    File.mkdir_p!(Path.dirname(file))
    specs = [{:base_path, :base_path, nil}]
    if base_path, do: {:ok, _} = Config.put!(file, specs, "base_path", inspect(base_path))
    {:ok, _} = Config.load(app, specs, path: file, env_prefix: "MACAW_HOST_SESSION_TEST")
    app
  end

  # A request through the plug that writes the session, as a sign-in does.
  defp sign_in(app) do
    plug = Session.init(Keyword.put(@session, :base_path, {app, :base_path}))

    conn(:get, "/x")
    |> Map.put(:secret_key_base, @secret)
    |> Session.call(plug)
    |> fetch_session()
    |> put_session(:user, 1)
    |> send_resp(200, "")
  end

  @tag verifies: "session-cookie-path"
  test "the session cookie is set on the base path, and on / at the root", context do
    kids = sign_in(app_at("/kids", context))
    assert %{path: "/kids"} = kids.resp_cookies["_app_key"]
    assert [cookie] = get_resp_header(kids, "set-cookie")
    assert cookie =~ "path=/kids;"

    root = sign_in(app_at(nil, %{context | test: {context.test, :root}}))
    assert %{path: "/"} = root.resp_cookies["_app_key"]
  end

  @tag verifies: "session-config"
  test "config/1 names every option that is wrong, and :path is the base path's" do
    assert Session.config([]) ==
             {:error,
              [
                {[:base_path], :required, "base_path: is required, {app, setting}"},
                {[:store], :required, "store: is required, as Plug.Session's"},
                {[:key], :required, "key: is required, the cookie's name"}
              ]}

    assert Session.config(base_path: "/kids", store: "cookie", key: "", path: "/") ==
             {:error,
              [
                {[:base_path], :invalid, ~s(base_path: "/kids" is not {app, setting})},
                {[:store], :invalid, ~s(store: "cookie" is not a module or :cookie)},
                {[:key], :invalid, ~s(key: "" is not a cookie name)},
                {[:path], :invalid, "path: is the base path's, set from base_path:"}
              ]}

    assert Session.config(:nope) ==
             {:error, [{[], :invalid, "options: :nope is not a keyword list"}]}

    assert {:ok, %{base_path: {:app, :base_path}, session: @session}} =
             Session.config(Keyword.put(@session, :base_path, {:app, :base_path}))

    assert_raise ArgumentError, "base_path: is required, {app, setting}", fn ->
      Session.config!(store: :cookie, key: "k")
    end
  end

  @tag verifies: "session-init-store"
  test "init/1 initializes Plug.Session once, so a store option it refuses fails where the pipeline is built" do
    assert_raise ArgumentError, ~r/signing_salt/, fn ->
      Session.init(store: :cookie, key: "_k", base_path: {:app, :base_path})
    end

    assert %{session: %{cookie_opts: _}, base_path: {:app, :base_path}} =
             Session.init(Keyword.put(@session, :base_path, {:app, :base_path}))
  end
end
