defmodule JamixirSDK.Storage do
  @moduledoc """
  Typed and raw persistent on-chain KV storage API for JAM services (accumulate phase).

  In BEAM tests, executes against the active `JamixirSDK.Simulator` state using the exact
  same JAM wire encoding and prefixes as the compiled Rust PVM binary.
  When compiled with `mix jam.build`, lowers directly to `jam_pvm_common::accumulate::*`
  host-calls (`read` / `write`).
  """

  alias JamixirSDK.Codec
  alias JamixirSDK.Compiler.IR.StorageSpec
  alias JamixirSDK.Simulator

  # --- Typed Singleton API ---

  @doc """
  Reads a declared `singleton` storage entry.
  Returns the decoded value (or configured `default` if absent; `nil` if no default).
  """
  @spec get(atom()) :: term()
  def get(name) when is_atom(name) do
    {spec, registry} = fetch_spec!(name, :singleton)

    case Simulator.storage_read_raw(spec.prefix) do
      nil ->
        if spec.has_default, do: spec.default, else: nil

      raw ->
        case Codec.decode(spec.value_type, raw, registry) do
          {:ok, val} -> val
          {:error, _} -> if spec.has_default, do: spec.default, else: nil
        end
    end
  end

  @doc """
  Writes a declared `singleton` storage entry.
  Returns `:ok` or `{:error, :storage_full}`.
  """
  @spec put(atom(), term()) :: :ok | {:error, atom()}
  def put(name, value) when is_atom(name) do
    {spec, registry} = fetch_spec!(name, :singleton)
    encoded_val = Codec.encode(spec.value_type, value, registry)
    Simulator.storage_write_raw(spec.prefix, encoded_val)
  end

  @doc "Deletes a declared `singleton` storage entry."
  @spec delete(atom()) :: :ok
  def delete(name) when is_atom(name) do
    {spec, _registry} = fetch_spec!(name, :singleton)
    Simulator.storage_delete_raw(spec.prefix)
  end

  @doc "Checks whether a declared `singleton` storage entry currently exists."
  @spec exists?(atom()) :: boolean()
  def exists?(name) when is_atom(name) do
    {spec, _registry} = fetch_spec!(name, :singleton)
    Simulator.storage_read_raw(spec.prefix) != nil
  end

  @doc "Reads a `singleton`, applies `fun`, and writes the result back."
  @spec update(atom(), (term() -> term())) :: term()
  def update(name, fun) when is_atom(name) and is_function(fun, 1) do
    new_val = fun.(get(name))
    :ok = put(name, new_val)
    new_val
  end

  # --- Typed Table API ---

  @doc """
  Reads a value by `key` from a declared `table` storage entry.
  Returns the decoded value, the configured `default` if absent, or `nil` if no default.
  """
  @spec get(atom(), term()) :: term()
  def get(table_name, key) when is_atom(table_name) do
    {spec, registry} = fetch_spec!(table_name, :table)
    raw_key = table_key(spec, key, registry)

    case Simulator.storage_read_raw(raw_key) do
      nil ->
        if spec.has_default, do: spec.default, else: nil

      raw ->
        case Codec.decode(spec.value_type, raw, registry) do
          {:ok, val} -> val
          {:error, _} -> if spec.has_default, do: spec.default, else: nil
        end
    end
  end

  @doc """
  Writes `value` under `key` in a declared `table` storage entry.
  Returns `:ok` or `{:error, :storage_full}`.
  """
  @spec put(atom(), term(), term()) :: :ok | {:error, atom()}
  def put(table_name, key, value) when is_atom(table_name) do
    {spec, registry} = fetch_spec!(table_name, :table)
    raw_key = table_key(spec, key, registry)
    encoded_val = Codec.encode(spec.value_type, value, registry)
    Simulator.storage_write_raw(raw_key, encoded_val)
  end

  @doc "Deletes `key` from a declared `table` storage entry."
  @spec delete(atom(), term()) :: :ok
  def delete(table_name, key) when is_atom(table_name) do
    {spec, registry} = fetch_spec!(table_name, :table)
    raw_key = table_key(spec, key, registry)
    Simulator.storage_delete_raw(raw_key)
  end

  @doc "Checks whether `key` exists in a declared `table` storage entry."
  @spec exists?(atom(), term()) :: boolean()
  def exists?(table_name, key) when is_atom(table_name) do
    {spec, registry} = fetch_spec!(table_name, :table)
    raw_key = table_key(spec, key, registry)
    Simulator.storage_read_raw(raw_key) != nil
  end

  @doc "Reads `key` from `table_name`, applies `fun`, and writes the new value back."
  @spec update(atom(), term(), (term() -> term())) :: term()
  def update(table_name, key, fun) when is_atom(table_name) and is_function(fun, 1) do
    new_val = fun.(get(table_name, key))
    :ok = put(table_name, key, new_val)
    new_val
  end

  # --- Raw Storage Escape Hatches ---

  @doc "Reads raw bytes from the service's KV store (`get_storage`)."
  @spec get_raw(binary()) :: binary() | nil
  def get_raw(key) when is_binary(key), do: Simulator.storage_read_raw(key)

  @doc "Reads raw bytes from another service's KV store (`get_foreign_storage`)."
  @spec get_foreign_raw(non_neg_integer(), binary()) :: binary() | nil
  def get_foreign_raw(service_id, key) when is_integer(service_id) and is_binary(key) do
    Simulator.storage_read_foreign_raw(service_id, key)
  end

  @doc "Writes raw bytes to the service's KV store (`set_storage`)."
  @spec put_raw(binary(), binary()) :: :ok | {:error, atom()}
  def put_raw(key, value) when is_binary(key) and is_binary(value) do
    Simulator.storage_write_raw(key, value)
  end

  @doc "Deletes a raw key from the service's KV store (`remove_storage`)."
  @spec delete_raw(binary()) :: :ok
  def delete_raw(key) when is_binary(key) do
    Simulator.storage_delete_raw(key)
  end

  # --- Helpers ---

  @doc false
  def table_key(%StorageSpec{prefix: prefix, key_type: key_type}, key, registry) do
    encoded_key = Codec.encode(key_type, key, registry)
    <<prefix::binary, encoded_key::binary>>
  end

  defp fetch_spec!(name, expected_kind) do
    mod = Simulator.current_module!()
    storage = mod.__jam_storage__()
    registry = mod.__jam_registry__()

    case Map.fetch(storage, name) do
      {:ok, %StorageSpec{kind: ^expected_kind} = spec} ->
        {spec, registry}

      {:ok, %StorageSpec{kind: actual}} ->
        raise ArgumentError,
              "Storage entry #{inspect(name)} is a #{actual}, not a #{expected_kind}"

      :error ->
        raise ArgumentError,
              "Unknown storage entry #{inspect(name)} on #{inspect(mod)}. Declared: #{inspect(Map.keys(storage))}"
    end
  end
end
