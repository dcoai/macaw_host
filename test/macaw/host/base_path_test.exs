defmodule Macaw.Host.BasePathTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Macaw.Host.{BasePath, Config}
  alias Macaw.Host.Config.Types

  @tag verifies: "base-path-check"
  test "a base path is nil or /segments: each wrong shape is refused, named" do
    for ok <- [nil, "/kids", "/apps/kids", "/a-b.c_d~e/F9"],
        do: assert(BasePath.check(ok) == {:ok, ok})

    assert BasePath.check("kids") == {:error, "must start with /"}
    assert BasePath.check("/kids/") == {:error, "must not end with /"}
    assert BasePath.check("/a//b") == {:error, "has an empty segment (//)"}
    assert BasePath.check("/a/../b") == {:error, "has a . or .. segment"}
    assert BasePath.check("/a?b") == {:error, ~s(has "?", outside letters, digits, -, ., _ and ~)}
    assert BasePath.check("/a b") == {:error, ~s(has " ", outside letters, digits, -, ., _ and ~)}
    assert BasePath.check("/%61") == {:error, ~s(has "%", outside letters, digits, -, ., _ and ~)}

    assert BasePath.check("/") ==
             {:error, "is the root: leave it unset (nil) to serve at the root"}

    assert BasePath.check(:kids) == {:error, "must be nil or a path such as /app"}
  end

  @tag verifies: "base-path-type"
  test "the :base_path setting type: from the file, from an env var, in words, and at load" do
    assert Types.check(:base_path, "/kids") == {:ok, "/kids"}
    assert Types.check(:base_path, nil) == {:ok, nil}
    assert Types.check(:base_path, "/kids/") == {:error, "must not end with /"}
    assert Types.cast(:base_path, " /kids ") == {:ok, "/kids"}
    assert Types.cast(:base_path, "") == {:ok, nil}
    assert Types.cast(:base_path, "kids") == {:error, "must start with /"}
    assert Types.describe(:base_path) == "nil or a path such as /app"

    specs = [{:base_path, :base_path, nil}]

    assert {:ok, %{base_path: %{value: nil, source: :default}}} =
             Config.resolve(specs, %{}, %{}, "APP")

    assert {:ok, %{base_path: %{value: "/kids", source: :env}}} =
             Config.resolve(specs, %{"APP_BASE_PATH" => "/kids"}, %{base_path: "/other"}, "APP")

    assert {:ok, %{base_path: %{value: "/other", source: :file}}} =
             Config.resolve(specs, %{}, %{base_path: "/other"}, "APP")

    assert {:error, [fault]} = Config.resolve(specs, %{}, %{base_path: "/kids/"}, "APP")
    assert fault =~ "base_path"
    assert fault =~ "must not end with /"
  end

  @tag verifies: "base-path-endpoint"
  test "endpoint_config puts the path in url, keeps url's other keys, and touches static_url only where it is set" do
    config = [url: [host: "cn2", port: 80], secret_key_base: "k"]

    assert BasePath.endpoint_config(config, nil) == {:ok, config}

    assert BasePath.endpoint_config(config, "/kids") ==
             {:ok, [url: [host: "cn2", port: 80, path: "/kids"], secret_key_base: "k"]}

    assert BasePath.endpoint_config([], "/kids") == {:ok, [url: [path: "/kids"]]}

    cdn = [url: [host: "cn2"], static_url: [host: "cdn.example", scheme: "https"]]

    assert BasePath.endpoint_config(cdn, "/kids") ==
             {:ok,
              [
                url: [host: "cn2", path: "/kids"],
                static_url: [host: "cdn.example", scheme: "https", path: "/kids"]
              ]}

    assert BasePath.endpoint_config(config, "/kids/") ==
             {:error, ~s(base path "/kids/" must not end with /)}
  end

  @tag verifies: "base-path-values"
  property "check/1, cast/1 and endpoint_config/2 answer a value for any term, never raising" do
    check all(
            term <-
              one_of([
                string(:printable),
                string([?/, ?a, ?., ?~, ?%, ?\s], max_length: 12),
                term()
              ])
          ) do
      assert match?({:ok, _}, BasePath.check(term)) or match?({:error, _}, BasePath.check(term))

      if is_binary(term) do
        assert match?({tag, _} when tag in [:ok, :error], BasePath.cast(term))
      end

      assert match?({tag, _} when tag in [:ok, :error], BasePath.endpoint_config([], term))
    end
  end
end
