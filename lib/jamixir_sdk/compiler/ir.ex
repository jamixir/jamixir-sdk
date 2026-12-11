defmodule JamixirSDK.Compiler.IR do
  @moduledoc """
  Intermediate Representation captured at compile time from any module using
  `JamixirSDK.Service` or `JamixirSDK.Authorizer`.
  """

  defmodule FieldSpec do
    defstruct [:name, :type, :default]
  end

  defmodule SchemaSpec do
    defstruct [:name, :rust_name, :elixir_module, fields: []]
  end

  defmodule VariantSpec do
    @moduledoc """
    Enum variant representation:
    - `kind: :unit` (no payload)
    - `kind: :tuple` (`payload_type: type_spec`)
    - `kind: :struct` (`fields: [%FieldSpec{}]`)
    """
    defstruct [:name, :rust_name, :kind, :payload_type, fields: []]
  end

  defmodule EnumSpec do
    defstruct [:name, :rust_name, variants: []]
  end

  defmodule StorageSpec do
    @moduledoc """
    Declarative storage entry:
    - `kind: :singleton` (`value_type`, `prefix` = raw key bytes, `default`, `has_default`)
    - `kind: :table` (`key_type`, `value_type`, `prefix` = binary prefix or `<<>>` for `:none`, `default`, `has_default`)
    """
    defstruct [
      :name,
      :kind,
      :key_type,
      :value_type,
      :prefix,
      :default,
      has_default: false
    ]
  end

  defmodule ClauseSpec do
    defstruct [:args, :guards, :body, :line]
  end

  defmodule FunctionSpec do
    defstruct [:name, :arity, :visibility, :spec, clauses: [], file: nil, line: nil]
  end

  defmodule ModuleIR do
    @moduledoc "Compile-time IR captured from a `JamixirSDK.Service` or `JamixirSDK.Authorizer` module."
    @type t :: %__MODULE__{}
    defstruct [
      :module,
      :name,
      :crate_name,
      :kind,
      :file,
      :version,
      :license,
      :authors,
      schemas: %{},
      enums: %{},
      storage: %{},
      functions: [],
      specs: %{},
      uses_crypto: false,
      uses_ed25519: false,
      uses_sha256: false,
      min_stack_size: nil
    ]
  end
end
