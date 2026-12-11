# Elixir Services Live Showcase (`jam_showcase`)

Interactive full-stack **Phoenix LiveView** web application showcasing all 7 `JamixirSDK` Elixir services running live on-chain, alongside real-time telemetry from Parity's 10-core Public JAM Toaster testnet (`https://jamtoaster.network/chainspec/public.json`).

## Included Live Services

1. **Counter** (`CounterService`) — Increment, decrement, set, and reset persistent on-chain state.
2. **Verifiable Hash** (`HashChainService`) — Submit any message for 1,000x BLAKE2b-256 computation and verify the stored on-chain digest.
3. **Token Ledger** (`TokenService`) — Mint, transfer, burn, and freeze fungible token accounts.
4. **Swap Pool** (`AmmPoolService`) — Constant-product `x * y = k` AMM with liquidity deposits and swaps.
5. **DAO Treasury** (`DaoGovernanceService`) — Weighted voting power, proposal creation, voting, and execution.
6. **Signed Escrow** (`EscrowService`) — Ed25519 arbiter-signed milestone escrow creation and release/refund.
7. **JamX Exchange** (`JamXService`) — Ed25519-authenticated asset registry, opt-ins, and capped minting.
8. **Public Testnet Telemetry** — Real-time block height, 10-core status, 30-validator availability matrix, and deployed service list from Parity's public JAM Toaster.

## Quick Start

1. Compile the example services for your target Gray Paper version:

```bash
cd ../..
mix jam.build --gp 0.8.0   # For PolkaJam 0.1.29 / Parity Public Toaster
# or
mix jam.build              # For Jamixir / PolkaJam 0.2.0 (GP v0.8.1)
```

2. Run any compatible JAM RPC node (for example, a local cluster on port `19800`, and optionally a PolkaJam node synced to `toaster:public` on port `19856`):

```bash
polkajam --chain toaster:public run --temp --pvm-backend interpreter --rpc-port 19856
```

3. Start the Phoenix LiveView dashboard:

```bash
mix deps.get
mix phx.server
```

Open [http://localhost:4001](http://localhost:4001). Click **Setup** in the top bar to switch RPC endpoints or deploy all 7 services in one click with pure-Elixir `JamixirSDK.Deployer` (zero external `jamt` dependency).

## License

AGPL-3.0-or-later
