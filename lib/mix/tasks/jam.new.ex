defmodule Mix.Tasks.Jam.New do
  @shortdoc "Scaffolds a new Elixir JAM service or authorizer project"

  @moduledoc """
  Generates a complete, ready-to-build Elixir JAM service project — Rails/Phoenix style!

  ## Usage

      mix jam.new my_service
      mix jam.new my_auth --authorizer
      mix jam.new my_service --path /tmp/my_service
  """

  use Mix.Task

  @impl Mix.Task
  def run(argv) do
    {opts, positional, _invalid} =
      OptionParser.parse(argv, strict: [path: :string, authorizer: :boolean])

    raw_name =
      case positional do
        [name] -> name
        _ -> Mix.raise("Usage: mix jam.new <service_name_or_path> [--path DIR] [--authorizer]")
      end

    target_dir = Keyword.get(opts, :path, raw_name) |> Path.expand()
    app_name = raw_name |> Path.basename() |> Macro.underscore()
    mod_name = Macro.camelize(app_name)
    sdk_path = Path.expand("../../..", __DIR__)
    authorizer? = Keyword.get(opts, :authorizer, false)

    if File.exists?(target_dir) do
      Mix.raise("Target directory already exists: #{target_dir}")
    end

    File.mkdir_p!(Path.join(target_dir, "lib"))
    File.mkdir_p!(Path.join(target_dir, "test"))

    File.write!(Path.join(target_dir, "mix.exs"), render_mix_exs(app_name, mod_name, sdk_path))

    File.write!(
      Path.join(target_dir, ".formatter.exs"),
      ~s|[inputs: ["{mix,.formatter}.exs", "{lib,test}/**/*.{ex,exs}"]]\n|
    )

    File.write!(Path.join(target_dir, ".gitignore"), "/_build/\n/deps/\n/priv/jam/\n")
    File.write!(Path.join(target_dir, "test/test_helper.exs"), "ExUnit.start()\n")

    if authorizer? do
      File.write!(Path.join(target_dir, "lib/#{app_name}.ex"), render_authorizer(mod_name))

      File.write!(
        Path.join(target_dir, "test/#{app_name}_test.exs"),
        render_authorizer_test(mod_name)
      )
    else
      File.write!(Path.join(target_dir, "lib/#{app_name}.ex"), render_service(mod_name))

      File.write!(
        Path.join(target_dir, "test/#{app_name}_test.exs"),
        render_service_test(mod_name)
      )
    end

    File.write!(Path.join(target_dir, "README.md"), render_readme(app_name, mod_name))

    Mix.shell().info("""

    Created new JAM #{if authorizer?, do: "authorizer", else: "service"} project at #{target_dir}!

    Get started:

        cd #{target_dir}
        mix deps.get
        mix test          # Fast pure-Elixir ExUnit tests
        mix jam.build     # Compile to GP v0.8.1 PVM .jam blob
    """)
  end

  defp render_mix_exs(app_name, mod_name, sdk_path) do
    """
    defmodule #{mod_name}.MixProject do
      use Mix.Project

      def project do
        if String.to_integer(System.otp_release()) < 27 do
          Mix.raise("JamixirSDK requires Erlang/OTP 27 or later for :json. Please upgrade Erlang.")
        end

        [
          app: :#{app_name},
          version: "0.1.0",
          elixir: "~> 1.17",
          start_permanent: Mix.env() == :prod,
          deps: deps()
        ]
      end

      def application do
        [extra_applications: [:logger]]
      end

      defp deps do
        [
          {:jamixir_sdk, path: #{inspect(sdk_path)}}
        ]
      end
    end
    """
  end

  defp render_service(mod_name) do
    """
    defmodule #{mod_name} do
      use JamixirSDK.Service

      enum :command do
        variant :increment, :u64
        variant :reset
      end

      storage do
        singleton :counter, :u64, default: 0
      end

      @impl true
      def refine(_ctx, payload) do
        # Validate command in-core before forwarding to accumulate
        case decode(:command, payload) do
          {:ok, _cmd} -> payload
          {:error, _} -> <<>>
        end
      end

      @impl true
      def handle_work_item(_ctx, item) do
        case item.result do
          {:ok, data} ->
            case decode(:command, data) do
              {:ok, {:increment, amount}} ->
                current = Storage.get(:counter)
                Storage.put(:counter, current + amount)
                :ok

              {:ok, :reset} ->
                Storage.put(:counter, 0)
                :ok

              {:error, _} ->
                :ok
            end

          {:error, _} ->
            :ok
        end
      end
    end
    """
  end

  defp render_service_test(mod_name) do
    """
    defmodule #{mod_name}Test do
      use ExUnit.Case
      use JamixirSDK.Test

      test "increments and resets counter" do
        sim = start_service(#{mod_name})
        assert storage_get(sim, :counter) == 0

        inc_payload = #{mod_name}.encode(:command, {:increment, 42})
        {:ok, _res, sim} = submit(sim, inc_payload)
        assert storage_get(sim, :counter) == 42

        reset_payload = #{mod_name}.encode(:command, :reset)
        {:ok, _res, sim} = submit(sim, reset_payload)
        assert storage_get(sim, :counter) == 0
      end
    end
    """
  end

  defp render_authorizer(mod_name) do
    """
    defmodule #{mod_name} do
      use JamixirSDK.Authorizer

      @impl true
      def is_authorized(_ctx) do
        token = Host.auth_token()
        expected = Host.auth_config()

        if Bytes.equal?(token, expected) do
          token
        else
          Host.reject("invalid authorization token")
        end
      end
    end
    """
  end

  defp render_authorizer_test(mod_name) do
    """
    defmodule #{mod_name}Test do
      use ExUnit.Case
      use JamixirSDK.Test

      test "authorizes matching token and rejects mismatches" do
        sim = start_authorizer(#{mod_name})

        assert {:ok, "secret", _} = authorize(sim, auth_token: "secret", auth_config: "secret")
        assert {:error, {:rejected, _}, _} = authorize(sim, auth_token: "wrong", auth_config: "secret")
      end
    end
    """
  end

  defp render_readme(app_name, mod_name) do
    """
    # #{mod_name}

    A Polkadot JAM service written in pure Elixir with [JamixirSDK](https://github.com/jamixir/jamixir-sdk) (GP v0.8.1).

    Requires Elixir 1.17 or later and Erlang/OTP 27 or later.

    ## Commands

    ```bash
    mix deps.get
    mix test
    mix jam.build
    mix jam.inspect priv/jam/#{app_name}.jam
    ```
    """
  end
end
