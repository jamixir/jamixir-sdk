# Decentralized System Architecture: JamixirSDK + JamX + Jamixir + Phoenix LiveView

This document details the full-stack decentralized architecture, component interactions, end-to-end execution lifecycle, and cryptographic trust boundaries of **JamX on Polkadot JAM (GP v0.8.1)** — built 100% in Elixir.

---

## 1. Component Architecture Diagram

```mermaid
flowchart TD
    subgraph DEV["1. Development & Build Pipeline (JamixirSDK)"]
        ELX["Elixir Service Source\n(JamX.Service: schema, enum, storage,\nrefine/2, accumulate/2)"]
        TEST["ExUnit + JamixirSDK.Test\n(Wire-exact BEAM Simulator)"]
        COMP["JamixirSDK Compiler\n(AST -> IR -> TypeSystem -> Rust #![no_std])"]
        CARGO["jam-builder\n(cargo-jam-build 0.2.0 + polkavm-linker 0.38.0)"]
        BLOB["GP v0.8.1 PolkaVM Blob\n(jam_x_service.jam - 94.7 KiB, 64 KiB stack)"]

        ELX --> TEST
        ELX --> COMP
        COMP --> CARGO
        CARGO --> BLOB
    end

    subgraph APP["2. Full-Stack Application Layer (Phoenix LiveView - jamx_web)"]
        UI["Web Browser\n(Phoenix LiveView + WebSocket /live)"]
        LV["JamXWeb.ExchangeLive\n(Order Book, Tokens, Pix Escrow, Vault, Inspector)"]
        PUB["Phoenix.PubSub\n(Real-Time Broadcast)"]
        ENG["JamX.JamEngine (GenServer)\n(Ed25519 Signing + Order Mempool + Bundler)"]
        WPB["Work Package Builder\n(JamixirSDK.WorkPackage C.27/C.34/C.35\n+ Jamixir Builder CLI CE 129/CE 133)"]
        RPC_CLI["JamixirSDK.RPC\n(JIP-2 JSON-RPC 2.0 Client)"]

        UI <--> LV
        LV <--> PUB
        LV <--> ENG
        ENG --> WPB
        ENG <--> RPC_CLI
    end

    subgraph JAM["3. Decentralized JAM Network (Jamixir GP v0.8.1 Cluster)"]
        RPC_SRV["Jamixir JIP-2 RPC/WS\n(bestBlock, serviceValue, submitWorkPackage)"]
        GUAR["Core Guarantors (QUIC JAMNP-S CE 133)\nIn-Core PVM: is_authorized + refine/2\n(Ed25519 Verify + Uniform Clearing Price)"]
        DA["Data Availability (DA) Layer\nErasure Coding + Assurances"]
        AUD["Auditors (Tranche Auditing)\nRandom Work Report Re-Execution"]
        VAL["Block Authors (Safrole) & Validators\nOn-Chain PVM: accumulate/2\n(Atomic Settlement + DeferredTransfers)"]
        TRIE["JAM State Trie (Merkle KV)\n(tokens, balances, policies, auctions, deals, receipts)"]

        RPC_SRV --> GUAR
        GUAR -->|"Work Report + Segments"| DA
        DA -->|"Assurances"| VAL
        DA -.->|"Auditing"| AUD
        AUD -.->|"Judgments"| VAL
        VAL <--> TRIE
        TRIE --> RPC_SRV
    end

    subgraph ACTORS["4. External Actors & Cryptographic Keys"]
        USER["Users (Alice / Bob)\nOwner Key + Delegated Trader Key"]
        GUARD["Guardian (Vault)\nEmergency Freeze & Recovery"]
        BANK["Token Issuer (Bank) & Attestor\nCapped Issuance & Audits"]
        ORACLE["Pix / BTC Oracle\nOff-Chain Ed25519 Verdicts"]
    end

    BLOB -->|"mix jam.deploy (Bootstrap + submitPreimage)"| TRIE
    USER -->|"Sign Orders & Ops"| UI
    GUARD -->|"Emergency Freeze"| UI
    BANK -->|"Create / Mint / Set Cap"| UI
    ORACLE -->|"Pix Arrived / Failed Verdict"| UI
    WPB -->|"JAMNP-S CE 133 or JIP-2"| GUAR
    WPB -->|"submitWorkPackage"| RPC_SRV
    RPC_CLI <-->|"JIP-2 HTTP/WS (:19800)"| RPC_SRV
```

---

## 2. End-to-End Execution Lifecycle (Batch Auction & Pix Escrow)

```mermaid
sequenceDiagram
    autonumber
    actor Alice as Alice (Buyer Ed25519)
    actor Bob as Bob (Seller Ed25519)
    participant Phoenix as Phoenix LiveView + JamEngine
    participant Builder as WorkPackage Builder (JamixirSDK / Jamixir)
    participant Guarantor as Jamixir Guarantor (Core PVM)
    participant DA as DA Layer + Auditors
    participant Validator as Jamixir Validators (On-Chain PVM)
    participant Trie as JAM State Trie

    Alice->>Phoenix: Signs Ed25519 Bid (BUY 15 BTC @ 530 BRL)
    Bob->>Phoenix: Signs Ed25519 Ask (SELL 12 BTC @ 490 BRL)
    Phoenix->>Builder: Bundles orders into BatchAuction Payload
    Builder->>Validator: Fetches bestBlock / stateRoot (JIP-2 or CE 129)
    Builder->>Guarantor: Submits GP v0.8.1 WorkPackage (CE 133 / submitWorkPackage)

    rect rgb(20, 45, 40)
        Note over Guarantor: In-Core Stateless Phase (8.83M PVM gas measured)
        Guarantor->>Guarantor: PVM is_authorized/1 (Authorizer)
        Guarantor->>Guarantor: PVM refine/2 -> Verifies all Ed25519 sigs + computes Uniform Clearing Price (510 BRL/BTC)
    end

    Guarantor->>DA: Distributes Erasure-Coded Segments + Work Report
    DA-->>Validator: 2/3+ Availability Assurances (plus Tranche Auditing)

    rect rgb(25, 35, 60)
        Note over Validator,Trie: On-Chain Atomic Stateful Phase (541k PVM gas measured)
        Validator->>Trie: PVM accumulate/2 -> Checks balances, nonces, policies & daily limits
        Validator->>Trie: Commits balances, nonces, auctions[#2] & receipts (Yield Hash)
    end

    Phoenix->>Trie: JamixirSDK.RPC.read_storage (JIP-2 serviceValue)
    Phoenix-->>Alice: LiveView PubSub updates balances, Auction #2 & WorkPackage Inspector
    Phoenix-->>Bob: LiveView PubSub updates balances & history in real time
```

---

## 3. Non-Custodial Security Model & Trust Boundaries (JamX)

JamX's core design principle (*"Bitcoin Wasn't Hacked. Binance Was."*) is enforced directly inside the PolkaVM service: **no single key in the system controls more than one person's money**.

```mermaid
flowchart LR
    subgraph OWN["User Account (Alice)"]
        OK["Owner Key\n(Full control of own funds)"]
        TK["Trader Key\n(Can trade on DEX;\nCANNOT withdraw or transfer)"]
        GK["Guardian Key\n(Can freeze or recover;\nCANNOT spend funds)"]
    end

    subgraph ISS["Token Issuance Layer (BRL / BTC)"]
        IK["Issuer (Bank)\n(Creates token & mints;\nCANNOT move holder balances)"]
        AK["Attestor (Auditor)\n(Sets mint_cap ceiling;\nCANNOT mint tokens)"]
    end

    subgraph ESC["Off-Chain Settlement Layer"]
        ORK["Pix / BTC Oracle\n(Signs Arrived / Failed verdict;\nONLY settles named escrow deal)"]
    end

    subgraph NET["JAM Decentralized Consensus"]
        PVM["Immutable PolkaVM Rules\n(jam_x_service.jam + Timelocked Upgrades)"]
    end

    OK --> PVM
    TK --> PVM
    GK --> PVM
    IK --> PVM
    AK --> PVM
    ORK --> PVM
```

---

## 4. Main System Actors & Capabilities

| Actor | Identity / Key | Allowed Actions | Forbidden Actions (Enforced in PVM) |
|---|---|---|---|
| **User (Owner)** | Personal Ed25519 keypair | Opt-in to assets, transfers, withdrawals, open escrows, configure Trader/Guardian/daily limit | Exceed daily spend limit or move funds while account is frozen by Guardian |
| **Trader Key** | Delegated Ed25519 keypair | Sign limit orders for Batch Auction DEX on behalf of the account | Withdraw funds, invoke `transfer`, burn tokens, or change vault policy |
| **Guardian (Vault)** | Independent Ed25519 keypair | Emergency `freeze_account`, `unfreeze_account`, or trigger `recover_account` | Spend, transfer, or trade the protected account's funds |
| **Token Issuer (Bank)** | Issuer Ed25519 keypair | `create_token`, `mint` up to the Attestor's cap, transparent `freeze_asset` | Mint above `mint_cap`, force assets onto users without opt-in, or move holder balances |
| **Attestor (Auditor)** | Auditor Ed25519 keypair | Raise or lower `mint_cap` via `set_cap` according to audited reserves | Mint tokens or touch user balances |
| **Pix / BTC Oracle** | Oracle Ed25519 keypair | Sign `oracle_verdict` (`arrived: true/false`) for a specific `deal_id` naming this oracle | Redirect funds to a third party, alter escrow terms, or override expired deadlines |
| **Bundler / Work Package Builder** | Non-custodial (`JamEngine` / `jamixir builder`) | Aggregate signed off-chain orders, encode GP v0.8.1 `WorkPackage`, submit to Guarantors | Forge signatures, tamper with limit prices, or extract MEV (uniform clearing price is computed in `refine/2`) |
| **Guarantors (Jamixir)** | Validators assigned to a Core | Execute `is_authorized/1` and `refine/2` in PVM, verify Ed25519 signatures, produce Work Reports & DA chunks | Mutate global state unilaterally or falsify outputs without Auditor detection |
| **Auditors (Jamixir)** | Randomly selected Validators | Re-execute sampled Work Reports (Tranche Auditing) and issue cryptographic judgments | Censor valid packages without consensus |
| **Validators / Block Authors (Jamixir)** | Safrole validator set | Deterministically execute `accumulate/2` in PVM, commit State Trie, serve JIP-2 RPC/WS | Bypass deterministic `.jam` code rules or skip the upgrade timelock |
| **Phoenix LiveView Frontend** | `jamx_web` (Elixir/OTP) | Construct payloads, display order book/escrows/raw KV storage, broadcast updates via PubSub | Holds zero on-chain custody; every state transition requires PVM-verified cryptographic authorization |
