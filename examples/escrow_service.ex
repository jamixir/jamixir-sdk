defmodule JamixirSDK.Examples.EscrowService do
  @moduledoc """
  Signed-Arbiter Milestone Escrow Service on JAM.

  Demonstrates:
  - Ed25519 signature verification in `refine/2` for arbiter release/refund verdicts
  - Automatic timeout refunds using `ctx.slot`
  - Clean separation between stateless cryptographic proof verification (`refine`)
    and stateful balance payout (`accumulate`).
  """

  use JamixirSDK.Service, name: "EscrowService"

  schema :escrow do
    field(:id, :u64, default: 0)
    field(:buyer_service, :service_id, default: 0)
    field(:seller_service, :service_id, default: 0)
    field(:arbiter_pubkey, :hash32)
    field(:amount, :balance, default: 0)
    field(:deadline_slot, :slot, default: 0)
    # 0 = funded, 1 = released to seller, 2 = refunded to buyer
    field(:status, :u8, default: 0)
  end

  enum :command do
    variant(:create,
      buyer_service: :service_id,
      seller_service: :service_id,
      arbiter_pubkey: :hash32,
      amount: :balance,
      deadline_slot: :slot
    )

    variant(:resolve,
      escrow_id: :u64,
      release_to_seller: :bool,
      arbiter_pubkey: :hash32,
      sig: :sig64
    )

    variant(:claim_timeout, escrow_id: :u64)
  end

  enum :verified_cmd do
    variant(:v_create,
      buyer_service: :service_id,
      seller_service: :service_id,
      arbiter_pubkey: :hash32,
      amount: :balance,
      deadline_slot: :slot
    )

    variant(:v_resolve, escrow_id: :u64, release_to_seller: :bool, arbiter_pubkey: :hash32)
    variant(:v_timeout, escrow_id: :u64)
    variant(:v_invalid)
  end

  storage do
    singleton(:next_escrow_id, :u64, default: 1)
    table(:escrows, key: :u64, value: :escrow)
  end

  @spec resolve_message(u32, u64, bool) :: bytes
  def resolve_message(service_id, escrow_id, release_to_seller) do
    flag = if release_to_seller, do: <<1>>, else: <<0>>
    "ESCROW:RESOLVE:v1" <> Bytes.from_u32_le(service_id) <> Bytes.from_u64_le(escrow_id) <> flag
  end

  @impl true
  def refine(ctx, payload) do
    case decode(:command, payload) do
      {:ok,
       {:create,
        %{
          buyer_service: b,
          seller_service: s,
          arbiter_pubkey: a,
          amount: amt,
          deadline_slot: dl
        }}}
      when amt > 0 ->
        encode(
          :verified_cmd,
          {:v_create,
           %{
             buyer_service: b,
             seller_service: s,
             arbiter_pubkey: a,
             amount: amt,
             deadline_slot: dl
           }}
        )

      {:ok,
       {:resolve,
        %{
          escrow_id: eid,
          release_to_seller: rel,
          arbiter_pubkey: pk,
          sig: sig
        }}} ->
        msg = resolve_message(ctx.service_id, eid, rel)

        if Crypto.ed25519_verify(pk, msg, sig) do
          encode(
            :verified_cmd,
            {:v_resolve, %{escrow_id: eid, release_to_seller: rel, arbiter_pubkey: pk}}
          )
        else
          encode(:verified_cmd, :v_invalid)
        end

      {:ok, {:claim_timeout, %{escrow_id: eid}}} ->
        encode(:verified_cmd, {:v_timeout, %{escrow_id: eid}})

      _ ->
        encode(:verified_cmd, :v_invalid)
    end
  end

  @impl true
  def handle_work_item(ctx, item) do
    case item.result do
      {:ok, data} ->
        case decode(:verified_cmd, data) do
          {:ok,
           {:v_create,
            %{
              buyer_service: b,
              seller_service: s,
              arbiter_pubkey: a,
              amount: amt,
              deadline_slot: dl
            }}} ->
            eid = Storage.get(:next_escrow_id)

            esc = %Escrow{
              id: eid,
              buyer_service: b,
              seller_service: s,
              arbiter_pubkey: a,
              amount: amt,
              deadline_slot: dl,
              status: 0
            }

            Storage.put(:escrows, eid, esc)
            Storage.put(:next_escrow_id, eid + 1)
            {:yield, Crypto.blake2b_256(encode(:escrow, esc))}

          {:ok, {:v_resolve, %{escrow_id: eid, release_to_seller: rel, arbiter_pubkey: pk}}} ->
            do_resolve(eid, rel, pk)

          {:ok, {:v_timeout, %{escrow_id: eid}}} ->
            do_timeout(ctx.slot, eid)

          _ ->
            :ok
        end

      {:error, _} ->
        :ok
    end
  end

  defp do_resolve(eid, release_to_seller, pk) do
    case Storage.get(:escrows, eid) do
      nil ->
        :ok

      esc ->
        if esc.status == 0 and esc.arbiter_pubkey == pk do
          target = if release_to_seller, do: esc.seller_service, else: esc.buyer_service
          new_status = if release_to_seller, do: 1, else: 2

          case Host.transfer(target, esc.amount, 50_000, Bytes.to_memo("escrow-payout")) do
            :ok ->
              updated = %{esc | status: new_status}
              Storage.put(:escrows, eid, updated)
              {:yield, Crypto.blake2b_256(encode(:escrow, updated))}

            {:error, _} ->
              :ok
          end
        else
          :ok
        end
    end
  end

  defp do_timeout(slot, eid) do
    case Storage.get(:escrows, eid) do
      nil ->
        :ok

      esc ->
        if esc.status == 0 and slot >= esc.deadline_slot do
          case Host.transfer(
                 esc.buyer_service,
                 esc.amount,
                 50_000,
                 Bytes.to_memo("escrow-refund")
               ) do
            :ok ->
              updated = %{esc | status: 2}
              Storage.put(:escrows, eid, updated)
              {:yield, Crypto.blake2b_256(encode(:escrow, updated))}

            {:error, _} ->
              :ok
          end
        else
          :ok
        end
    end
  end
end
