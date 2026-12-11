defmodule JamixirSDK.Examples.DaoGovernanceService do
  @moduledoc """
  On-chain DAO Governance & Treasury JAM Service written in pure Elixir.

  Demonstrates:
  - Weighted governance memberships (`set_weight`)
  - Proposal creation with voting window (`ctx.slot`), quorum, and majority checks
  - Double-vote prevention via composite storage table `{proposal_id, voter}`
  - Real cross-service JAM treasury disbursement via `Host.transfer/4` upon proposal execution!
  """

  use JamixirSDK.Service, name: "DaoGovernanceService"

  @voting_period_slots 100
  @quorum_votes 100

  schema :proposal do
    field(:id, :u64, default: 0)
    field(:proposer, :hash32)
    field(:recipient_service, :service_id, default: 0)
    field(:amount, :balance, default: 0)
    field(:memo, :bytes)
    field(:yes_votes, :u64, default: 0)
    field(:no_votes, :u64, default: 0)
    field(:deadline_slot, :slot, default: 0)
    field(:executed, :bool, default: false)
  end

  enum :action do
    variant(:grant_voting_power, member: :hash32, weight: :u64)

    variant(:propose,
      proposer: :hash32,
      recipient_service: :service_id,
      amount: :balance,
      memo: :bytes
    )

    variant(:vote, proposal_id: :u64, voter: :hash32, support: :bool)
    variant(:execute, proposal_id: :u64)
  end

  storage do
    singleton(:next_proposal_id, :u64, default: 1)
    singleton(:treasury_received, :balance, default: 0)
    table(:weights, key: :hash32, value: :u64, default: 0)
    table(:proposals, key: :u64, value: :proposal)
    table(:voted, key: {:tuple, [:u64, :hash32]}, value: :bool, default: false)
  end

  @impl true
  def refine(_ctx, payload) do
    case decode(:action, payload) do
      {:ok, _} -> payload
      {:error, _} -> <<>>
    end
  end

  @impl true
  def handle_work_item(ctx, item) do
    case item.result do
      {:ok, data} ->
        case decode(:action, data) do
          {:ok, {:grant_voting_power, %{member: member, weight: weight}}} ->
            Storage.put(:weights, member, weight)
            :ok

          {:ok,
           {:propose,
            %{proposer: proposer, recipient_service: recipient, amount: amount, memo: memo}}} ->
            do_propose(ctx.slot, proposer, recipient, amount, memo)

          {:ok, {:vote, %{proposal_id: pid, voter: voter, support: support}}} ->
            do_vote(ctx.slot, pid, voter, support)

          {:ok, {:execute, %{proposal_id: pid}}} ->
            do_execute(ctx.slot, pid)

          {:error, _} ->
            :ok
        end

      {:error, _} ->
        :ok
    end
  end

  @impl true
  def handle_transfer(_ctx, tx) do
    Storage.update(:treasury_received, fn total -> Math.saturating_add(total, tx.amount) end)
    :ok
  end

  defp do_propose(slot, proposer, recipient, amount, memo) do
    if Storage.get(:weights, proposer) > 0 do
      pid = Storage.get(:next_proposal_id)

      prop = %Proposal{
        id: pid,
        proposer: proposer,
        recipient_service: recipient,
        amount: amount,
        memo: memo,
        yes_votes: 0,
        no_votes: 0,
        deadline_slot: slot + @voting_period_slots,
        executed: false
      }

      Storage.put(:proposals, pid, prop)
      Storage.put(:next_proposal_id, pid + 1)
      {:yield, Crypto.blake2b_256(encode(:proposal, prop))}
    else
      :ok
    end
  end

  defp do_vote(slot, pid, voter, support) do
    weight = Storage.get(:weights, voter)
    already_voted? = Storage.get(:voted, {pid, voter})

    case Storage.get(:proposals, pid) do
      nil ->
        :ok

      prop ->
        if weight > 0 and not already_voted? and not prop.executed and slot < prop.deadline_slot do
          updated =
            if support do
              %{prop | yes_votes: prop.yes_votes + weight}
            else
              %{prop | no_votes: prop.no_votes + weight}
            end

          Storage.put(:voted, {pid, voter}, true)
          Storage.put(:proposals, pid, updated)
          {:yield, Crypto.blake2b_256(encode(:proposal, updated))}
        else
          :ok
        end
    end
  end

  defp do_execute(slot, pid) do
    case Storage.get(:proposals, pid) do
      nil ->
        :ok

      prop ->
        total_votes = prop.yes_votes + prop.no_votes

        passed? =
          not prop.executed and
            slot >= prop.deadline_slot and
            total_votes >= @quorum_votes and
            prop.yes_votes > prop.no_votes

        if passed? do
          case Host.transfer(
                 prop.recipient_service,
                 prop.amount,
                 50_000,
                 Bytes.to_memo(prop.memo)
               ) do
            :ok ->
              executed_prop = %{prop | executed: true}
              Storage.put(:proposals, pid, executed_prop)
              {:yield, Crypto.blake2b_256(encode(:proposal, executed_prop))}

            {:error, _} ->
              :ok
          end
        else
          :ok
        end
    end
  end
end
