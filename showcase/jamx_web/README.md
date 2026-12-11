# JamX Web — Full-Stack Non-Custodial Exchange (Elixir + Phoenix LiveView)

A consumer-friendly full-stack web application backed by **`JamX.Service`** (compiled 100% from Elixir to a GP v0.8.1 PolkaVM `.jam` blob via [`JamixirSDK`](https://github.com/jamixir/jamixir-sdk)).

End users interact with a clean, jargon-free exchange UI — **Trade**, **Wallet & Assets**, **Pix Escrow**, and **Security Vault** — while JAM runs transparently in the background. Clicking the **Setup** badge in the top-right opens the Backend & Setup modal to connect any live JAM JIP-2 JSON-RPC endpoint or inspect protocol activity.

## Backend Requirements

In production or testnet mode, all this web app requires is **a single reachable JAM JIP-2 JSON-RPC endpoint** (for example, exposed by a local `jamboree` + Jamixir testnet or a hosted JAM node) and your deployed `JamXService` ID. When no external RPC node is running, it boots automatically in **Sandbox Mode** with a pre-seeded BRL/BTC market.

## Quick Start

```bash
mix deps.get
mix test
mix phx.server
```

Open **http://localhost:4000**.

To connect directly to a live JAM node:

```bash
# 1. Start a local 6-node Jamixir cluster with jamboree
jamboree --nodes 6 --cmd 'cd ~/jamixir && ./node.sh {i}'

# 2. Deploy JamXService in pure Elixir
mix jam.deploy priv/jam/jam_x_service.jam --rpc http://127.0.0.1:19800/rpc --amount 1000000000

# 3. Point JamX Web at the RPC endpoint & printed Service ID
JAM_RPC_URL="http://127.0.0.1:19800/rpc" JAMX_SERVICE_ID=<id> mix phx.server
```
