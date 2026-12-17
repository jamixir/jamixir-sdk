defmodule JamixirSDK.Authorizer do
  @moduledoc """
  The Elixir DSL for defining Polkadot JAM Authorizers (GP v0.8.1).

  ## Example

      defmodule AllowListAuthorizer do
        use JamixirSDK.Authorizer

        @impl true
        def is_authorized(_ctx) do
          token = Host.auth_token()
          expected = Host.auth_config()

          if Bytes.equal?(token, expected) do
            token
          else
            Host.reject("unauthorized token")
          end
        end
      end
  """

  alias JamixirSDK.Compiler.IR.{ClauseSpec, ModuleIR}

  @callback is_authorized(JamixirSDK.Types.AuthorizeContext.t()) :: binary()

  defmacro __using__(opts) do
    quote do
      @behaviour JamixirSDK.Authorizer

      @type u8 :: non_neg_integer()
      @type u16 :: non_neg_integer()
      @type u32 :: non_neg_integer()
      @type u64 :: non_neg_integer()
      @type i64 :: integer()
      @type bytes :: binary()
      @type hash32 :: <<_::256>>
      @type sig64 :: <<_::512>>
      @type memo :: <<_::1024>>
      @type service_id :: non_neg_integer()
      @type slot :: non_neg_integer()
      @type balance :: non_neg_integer()
      @type gas :: non_neg_integer()

      alias JamixirSDK.{Bytes, Codec, Crypto, Host, Math}
      alias JamixirSDK.Types.AuthorizeContext

      import JamixirSDK.Schema, only: [schema: 2, enum: 2]
      import Bitwise, only: [&&&: 2, |||: 2, "^^^": 2, <<<: 2, >>>: 2]

      Module.register_attribute(__MODULE__, :jam_schemas, accumulate: true)
      Module.register_attribute(__MODULE__, :jam_enums, accumulate: true)
      Module.register_attribute(__MODULE__, :jam_clauses, accumulate: true)

      import Kernel, except: [def: 2, defp: 2]
      import JamixirSDK.Compiler.Definition, only: [def: 2, defp: 2]
      @jam_opts unquote(opts)
      @on_definition {JamixirSDK.Authorizer, :__on_definition__}
      @before_compile JamixirSDK.Authorizer
    end
  end

  @doc false
  def __on_definition__(env, kind, name, args, guards, body)
      when kind in [:def, :defp] do
    unless name in [
             :__jam_ir__,
             :__jam_kind__,
             :__jam_storage__,
             :__jam_registry__,
             :encode,
             :decode
           ] do
      source =
        case Module.get_attribute(env.module, :jam_source) do
          {ast} -> ast
          nil -> body[:do]
        end

      resolved_body =
        JamixirSDK.Service.inline_module_attrs(source, env.module)
        |> JamixirSDK.Helpers.resolve(env)

      resolved_guards = Enum.map(guards, &JamixirSDK.Service.inline_module_attrs(&1, env.module))

      clause = %ClauseSpec{
        args: args,
        guards: resolved_guards,
        body: resolved_body,
        line: env.line
      }

      Module.put_attribute(
        env.module,
        :jam_clauses,
        {kind, name, length(args), env.file, env.line, clause}
      )
    end
  end

  def __on_definition__(_env, _kind, _name, _args, _guards, _body), do: :ok

  @doc false
  defmacro __before_compile__(env) do
    mod = env.module
    opts = Module.get_attribute(mod, :jam_opts) || []

    schemas_list = Module.get_attribute(mod, :jam_schemas) |> Enum.reverse()
    enums_list = Module.get_attribute(mod, :jam_enums) |> Enum.reverse()
    raw_clauses = Module.get_attribute(mod, :jam_clauses) |> Enum.reverse()
    raw_specs = Module.get_attribute(mod, :spec) || []

    schemas = Map.new(schemas_list, &{&1.name, &1})
    enums = Map.new(enums_list, &{&1.name, &1})

    functions =
      JamixirSDK.Service.group_clauses(raw_clauses, raw_specs) ++ JamixirSDK.Helpers.linked(mod)

    unless Enum.any?(functions, &(&1.name == :is_authorized and &1.arity == 1)) do
      raise JamixirSDK.CompileError,
        file: env.file,
        line: env.line,
        message: "JamixirSDK.Authorizer #{inspect(mod)} must define `def is_authorized(ctx)`.",
        hint: "Add `def is_authorized(_ctx), do: <<>>`."
    end

    mod_name = mod |> Module.split() |> List.last()
    crate_name = Keyword.get(opts, :crate_name, Macro.underscore(mod_name))

    ir = %ModuleIR{
      module: mod,
      name: Keyword.get(opts, :name, mod_name),
      crate_name: crate_name,
      kind: :authorizer,
      min_stack_size: JamixirSDK.Runtime.stack(opts),
      file: env.file,
      version: Keyword.get(opts, :version, "0.1.0"),
      license: Keyword.get(opts, :license, "AGPL-3.0-or-later"),
      authors: Keyword.get(opts, :authors, ["JamixirSDK"]),
      schemas: schemas,
      enums: enums,
      storage: %{},
      functions: functions,
      specs: JamixirSDK.Service.parse_specs(raw_specs),
      uses_crypto: JamixirSDK.Service.uses_crypto?(functions),
      uses_ed25519: JamixirSDK.Service.uses_crypto_fn?(functions, [:ed25519_verify]),
      uses_sha256: JamixirSDK.Service.uses_crypto_fn?(functions, [:sha256, :sha256d])
    }

    JamixirSDK.Compiler.Validator.validate!(ir)
    JamixirSDK.Compiler.RustCodegen.generate(ir)

    registry = %{schemas: schemas, enums: enums}
    escaped_ir = Macro.escape(ir)
    escaped_registry = Macro.escape(registry)

    quote do
      @doc false
      def __jam_kind__, do: :authorizer

      @doc false
      def __jam_ir__, do: unquote(escaped_ir)

      @doc false
      def __jam_storage__, do: %{}

      @doc false
      def __jam_registry__, do: unquote(escaped_registry)

      @doc "Encodes a value of declared schema/enum or built-in type into JAM wire bytes."
      def encode(type_name, value) do
        JamixirSDK.Codec.encode(type_name, value, __jam_registry__())
      end

      @doc "Decodes JAM wire bytes into a declared schema/enum or built-in type."
      def decode(type_name, binary) when is_binary(binary) do
        JamixirSDK.Codec.decode(type_name, binary, __jam_registry__())
      end
    end
  end
end
