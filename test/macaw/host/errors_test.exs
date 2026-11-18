defmodule Macaw.Host.ErrorsTest do
  @moduledoc """
  Errors are values (spec/00 §6, #28): a public function that can fail on its input
  answers `{:ok, value}` or `{:error, faults}`, and raises only as its `!` twin; the
  family's guard, `ci/raises.exs`, holds lib/ to `ci/raises_allowlist.exs`; and the
  readers of untrusted input answer a value over generated malformed input.
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Macaw.Host.{Config, Ctl, Release, Secrets}
  alias Macaw.Host.Config.Literal
  alias Macaw.Host.Ctl.Description

  Application.put_env(:ci, :ci_no_main, true)
  Code.require_file("ci/raises.exs")

  @moduletag :tmp_dir

  @specs [
    {:public_host, :string, "localhost"},
    {:port, :port, 4000},
    {:debug, :boolean, false},
    {:mode, {:enum, [:open, :closed]}, :closed},
    {:hosts, :string_list, []},
    {:smtp_password, :secret, nil}
  ]

  defp scans(root) do
    for file <- Path.wildcard(Path.join(root, "lib/**/*.ex")) |> Enum.sort(),
        do: {Path.relative_to(file, root), Raises.scan(File.read!(file), file)}
  end

  defp allowlist do
    {entries, _} = Code.eval_file("ci/raises_allowlist.exs")
    entries
  end

  @tag verifies: "host-errors-guard"
  test "the guard: lib/ raises only where the allowlist says, and a new raise or a stale entry fails",
       %{tmp_dir: dir} do
    assert Raises.problems(scans(File.cwd!()), allowlist()) == []

    # A raise outside the list, and an entry naming a function that no longer raises.
    File.mkdir_p!(Path.join(dir, "lib"))

    File.write!(Path.join(dir, "lib/planted.ex"), """
    defmodule Planted do
      def read(x), do: if(x, do: x, else: raise(ArgumentError, "no"))
    end
    """)

    stale = %{at: {Planted, :gone!, 1}, class: :bang, reason: "a twin that went"}

    assert [
             "lib/planted.ex:2: Planted.read/1 calls raise: not in ci/raises_allowlist.exs",
             "ci/raises_allowlist.exs: Planted.gone!/1 no longer raises: remove the entry"
           ] = Raises.problems(scans(dir), [stale])
  end

  @tag verifies: "host-errors-twins"
  test "each ! twin raises ArgumentError exactly where its value twin answers an error, with its words",
       %{tmp_dir: dir} do
    good = Path.join(dir, "good.exs")
    broken = Path.join(dir, "broken.exs")
    :ok = Literal.write(good, %{port: 4001})
    File.write!(broken, "%{port: x, debug: y}")

    load = &[path: &1, env_prefix: "APP", env: &2]

    # Config.load/3: the file's faults, else the resolution's; nothing raised.
    assert {:ok, %{port: %{value: 4001, source: :file}}} =
             Config.load(:errors_test_app, @specs, load.(good, %{}))

    assert {:error, [_, _] = faults} = Config.load(:errors_test_app, @specs, load.(broken, %{}))

    assert_raise ArgumentError, "invalid configuration:\n  " <> Enum.join(faults, "\n  "), fn ->
      Config.load!(:errors_test_app, @specs, load.(broken, %{}))
    end

    assert {:error, ["cannot read " <> _]} =
             Config.load(:errors_test_app, @specs, load.(dir, %{}))

    assert {:error, ["APP_PORT: must be a port number (1–65535)"]} =
             Config.load(:errors_test_app, @specs, load.(good, %{"APP_PORT" => "0"}))

    assert Config.load!(:errors_test_app, @specs, load.(good, %{})).port.value == 4001

    # Literal: read/1, parse/2, write/3.
    assert {:ok, %{port: 4001}} = Literal.read(good)
    assert Literal.read!(good) == %{port: 4001}

    for path <- [broken, dir] do
      {:error, faults} = Literal.read(path)
      assert_raise ArgumentError, Enum.join(faults, "\n"), fn -> Literal.read!(path) end
    end

    {:error, faults} = Literal.parse("%{a: x}")
    assert_raise ArgumentError, Enum.join(faults, "\n"), fn -> Literal.parse!("%{a: x}") end

    blocked = Path.join(good, "inside.exs")
    assert {:error, ["cannot write " <> _ = fault]} = Literal.write(blocked, %{a: 1})
    assert_raise ArgumentError, fault, fn -> Literal.write!(blocked, %{a: 1}) end
    assert Literal.write!(Path.join(dir, "w.exs"), %{a: 1}) == :ok

    # Secrets: ensure/3 and put/3.
    data = Path.join(dir, "data")
    assert {:ok, secret} = Secrets.ensure(data, "k")
    assert Secrets.ensure!(data, "k") == secret

    File.chmod!(Path.join(data, "k"), 0o640)
    assert {:error, why} = Secrets.ensure(data, "k")
    assert why =~ "is readable by group or others (mode 640); it must be 0600"
    assert_raise ArgumentError, why, fn -> Secrets.ensure!(data, "k") end

    assert {:error, "cannot read " <> _ = why} = Secrets.ensure(good, "k")
    assert_raise ArgumentError, why, fn -> Secrets.ensure!(good, "k") end

    # No secret yet, and its temporary file's place taken by a directory: the read
    # finds nothing, the write fails (EISDIR), for any user, root included.
    unwritable = Path.join(dir, "unwritable")
    File.mkdir_p!(Path.join(unwritable, "k.tmp"))
    assert {:error, "cannot write " <> _ = why} = Secrets.ensure(unwritable, "k")
    assert_raise ArgumentError, why, fn -> Secrets.ensure!(unwritable, "k") end

    assert {:error, why} = Secrets.put(data, "r", "")
    assert why =~ "must be a non-empty string"
    assert_raise ArgumentError, why, fn -> Secrets.put!(data, "r", "") end
    assert {:error, "cannot write " <> _} = Secrets.put(good, "r", "restored")
    assert Secrets.put!(data, "r", "restored") == :ok

    # Description.new/2, and generate/2, which answers as a value only.
    missing = Keyword.delete(CtlFixture.description(), :port)
    assert {:error, ":ctl is missing :port"} = Description.new(missing)
    assert_raise ArgumentError, ":ctl is missing :port", fn -> Description.new!(missing) end
    assert Ctl.generate(missing, nil) == {:error, ":ctl is missing :port"}

    # The ctl's config commands answer a file that can't be written as their one line:
    # config.exs reads, and a directory where its temporary file goes makes the write
    # fail (EISDIR) for any user, root included.
    config = Path.join([dir, "locked", "config.exs"])
    :ok = Literal.write(config, %{port: 4001})
    File.mkdir_p!(config <> ".tmp")

    assert {:error, "cannot write " <> _} =
             Release.config_command(config, @specs, "APP", ~w(set port 4002), %{})

    assert {:error, "cannot write " <> _} = Config.delete!(config, @specs, "port")
    assert Literal.read(config) == {:ok, %{port: 4001}}
  end

  # Text that is mostly Elixir's own punctuation and words, so it reaches the parser's
  # deeper paths, not only its first token.
  defp source_text do
    fragment =
      one_of([
        string(:printable, max_length: 6),
        member_of(
          ["%{", "}", "[", "]", "{", ",", "=>", ":", "\"", "'", "#", "\\", "(", ")"] ++
            ["@", "&", "^", "|", "<<", ">>", "~c", "~s", ".", "::", "->", "x", "1", "-1"] ++
            ["nil", "true", ":open", "do", "end", "fn", "defmodule", "Ctl.AppCommands"] ++
            ["def", "commands", "run", "quote", "unquote"]
        ),
        member_of(["\n", " ", "#\{x}", "\"\"\"\n"])
      ])

    map(list_of(fragment, max_length: 24), &Enum.join/1)
  end

  defp a_term do
    leaf =
      one_of([
        integer(),
        float(),
        string(:printable, max_length: 8),
        boolean(),
        constant(nil),
        atom(:alphanumeric)
      ])

    tree(leaf, fn child ->
      one_of([
        list_of(child, max_length: 3),
        tuple({child, child}),
        map_of(child, child, max_length: 2)
      ])
    end)
  end

  defp value?(:ok), do: true
  defp value?({:ok, _}), do: true
  defp value?({:error, _}), do: true
  defp value?(_), do: false

  @tag verifies: "host-errors-properties"
  property "the readers of untrusted input answer a value over generated malformed input, never raise",
           %{tmp_dir: dir} do
    keys = [:name, :image, :env_prefix, :release, :uid, :port, :bind, :network, :settings, :seeds]

    check all(
            text <- source_text(),
            argv <-
              list_of(
                one_of([
                  member_of(~w(list get set unset reset port mode debug)),
                  string(:printable, max_length: 6)
                ]),
                max_length: 4
              ),
            file <-
              map_of(
                one_of([atom(:alphanumeric), string(:alphanumeric, max_length: 6), a_term()]),
                a_term(),
                max_length: 3
              ),
            env <-
              map_of(
                member_of(~w(APP_PORT APP_DEBUG APP_MODE APP_HOSTS APP_X)),
                string(:printable, max_length: 6),
                max_length: 3
              ),
            description <- list_of(tuple({member_of(keys), a_term()}), max_length: 6),
            max_runs: 100
          ) do
      path = Path.join(dir, "prop.exs")
      File.write!(path, text)

      assert value?(Literal.parse(text, "prop.exs"))
      assert value?(Literal.parse_value(text))
      assert value?(Literal.read(path))

      assert value?(
               Config.load(:errors_property_app, @specs, path: path, env_prefix: "APP", env: env)
             )

      assert value?(Config.resolve(@specs, env, file, "APP"))
      assert value?(Release.config_command(path, @specs, "APP", argv, env))
      assert value?(Description.new(description, :sample))

      assert value?(
               Description.new(Keyword.merge(CtlFixture.description(), description), :sample)
             )

      assert value?(Ctl.app_commands(text))
    end
  end
end
