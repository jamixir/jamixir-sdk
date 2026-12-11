defmodule JamixirSDK.CompileError do
  @moduledoc """
  Compile-time error raised when a JamixirSDK service or authorizer uses constructs
  that are invalid or unsupported in deterministic JAM PVM execution.
  """
  defexception [:message, :file, :line, :hint]

  @impl true
  def message(%__MODULE__{message: msg, file: file, line: line, hint: hint}) do
    loc =
      case {file, line} do
        {f, l} when is_binary(f) and is_integer(l) -> "#{f}:#{l}: "
        {f, _} when is_binary(f) -> "#{f}: "
        _ -> ""
      end

    hint_str = if is_binary(hint) and hint != "", do: "\n  Hint: #{hint}", else: ""
    "#{loc}#{msg}#{hint_str}"
  end
end

defmodule JamixirSDK.Types do
  @moduledoc """
  Elixir structs mirroring GP v0.8.1 / `jam-types 0.2.0` protocol types.
  """

  defmodule RefineContext do
    @moduledoc "Context passed to `refine/2`."
    @type t :: %__MODULE__{
            core_index: non_neg_integer(),
            item_index: non_neg_integer(),
            service_id: non_neg_integer(),
            package_hash: <<_::256>>
          }
    defstruct core_index: 0,
              item_index: 0,
              service_id: 0,
              package_hash: <<0::256>>
  end

  defmodule AccumulateContext do
    @moduledoc "Context passed to `accumulate/2`, `handle_work_item/2`, and `handle_transfer/2`."
    @type t :: %__MODULE__{
            slot: non_neg_integer(),
            service_id: non_neg_integer(),
            item_count: non_neg_integer()
          }
    defstruct slot: 0,
              service_id: 0,
              item_count: 0
  end

  defmodule AuthorizeContext do
    @moduledoc "Context passed to `is_authorized/1`."
    @type t :: %__MODULE__{
            core_index: non_neg_integer()
          }
    defstruct core_index: 0
  end

  defmodule WorkItem do
    @moduledoc "A refined work item record delivered to `accumulate/2` (`jam_types::WorkItemRecord`)."
    @type t :: %__MODULE__{
            package: <<_::256>>,
            exports_root: <<_::256>>,
            authorizer_hash: <<_::256>>,
            payload_hash: <<_::256>>,
            gas_limit: non_neg_integer(),
            result: {:ok, binary()} | {:error, atom()},
            auth_output: binary()
          }
    defstruct package: <<0::256>>,
              exports_root: <<0::256>>,
              authorizer_hash: <<0::256>>,
              payload_hash: <<0::256>>,
              gas_limit: 0,
              result: {:ok, <<>>},
              auth_output: <<>>
  end

  defmodule Transfer do
    @moduledoc "An incoming deferred transfer delivered to `accumulate/2` (`jam_types::TransferRecord`)."
    @type t :: %__MODULE__{
            source: non_neg_integer(),
            destination: non_neg_integer(),
            to_supervisor: boolean(),
            amount: non_neg_integer(),
            memo: <<_::1024>>,
            gas_limit: non_neg_integer()
          }
    defstruct source: 0,
              destination: 0,
              to_supervisor: false,
              amount: 0,
              memo: <<0::1024>>,
              gas_limit: 0
  end

  defmodule ServiceInfo do
    @moduledoc "On-chain account metadata returned by `Host.my_info/0` and `Host.service_info/1`."
    @type t :: %__MODULE__{
            code_hash: <<_::256>>,
            supervisor: non_neg_integer(),
            supervisor_creation_slot: non_neg_integer(),
            balance: non_neg_integer(),
            supervisor_balance: non_neg_integer(),
            threshold: non_neg_integer(),
            min_item_gas: non_neg_integer(),
            min_memo_gas: non_neg_integer(),
            bytes: non_neg_integer(),
            items: non_neg_integer(),
            deposit_offset: non_neg_integer(),
            creation_slot: non_neg_integer(),
            last_accumulation_slot: non_neg_integer(),
            parent_service: non_neg_integer()
          }
    defstruct code_hash: <<0::256>>,
              supervisor: 0,
              supervisor_creation_slot: 0,
              balance: 0,
              supervisor_balance: 0,
              threshold: 0,
              min_item_gas: 0,
              min_memo_gas: 0,
              bytes: 0,
              items: 0,
              deposit_offset: 0,
              creation_slot: 0,
              last_accumulation_slot: 0,
              parent_service: 0
  end
end
