defmodule JamixirSDK.ProbeSupportTest do
  use ExUnit.Case
  alias JamixirSDK.{CompileError, Probes}

  test "every probe has inputs and every refusal has a source location and guidance" do
    probes = Probes.all()
    assert length(Enum.uniq_by(probes, &elem(&1, 0))) == length(probes)

    for {name, _, _, _, inputs} <- probes do
      assert inputs != [], name
    end

    for name <- Map.keys(Probes.refusals()) do
      probe = List.keyfind(probes, name, 0)
      assert probe
      error = assert_raise CompileError, fn -> Probes.compile!(probe) end
      assert error.file == name <> ".ex"
      assert is_integer(error.line) and error.line > 0
      assert is_binary(error.hint) and byte_size(error.hint) > 0
      assert error.message != ""
    end
  end

  # The page lists the functions of the Elixir that generated it; other versions have others.
  test "the published language page matches the compiler and the probes" do
    page = File.read!("docs/LANGUAGE.md")

    if String.contains?(page, "with Elixir #{System.version()}:"),
      do: assert(page == JamixirSDK.Language.page())
  end

  test "a probe uses every standard function that the compiler accepts" do
    assert JamixirSDK.Language.untested() == []
  end
end
