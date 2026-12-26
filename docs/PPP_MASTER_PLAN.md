# PPP (Player Pump Player) — Super Mega Engineering & Product Master Plan (v4 — Final Locked Spec)

> ## Hardened v2 — current rules (supersede any older numbers below)
>
> | Rule | Hardened v2 value |
> | :--- | :--- |
> | **PPP Exit** | Every holder can sell **1/30 of their bag per 24h** (`PACE_DAYS = 30`). Every bag, any size, is fully out in **30 days**. **No token cap** (the old `min(10%, 200,000)` cap and `HARD_CAP` / `CAP_BPS` / `PACE_CAP` are removed). The 24h window starts at the first sell and resets 24h later |
> | **Dust exit** | **Removed.** There is no 100-token dust exemption and `DUST_THRESHOLD` no longer exists. Every balance sells at its PPP Exit pace. A wallet with balance > 0 and pace 0 starts a fresh 30-day exit on receive, buy or first sell, with a 1-wei minimum pace so tiny balances can still sell |
> | **Sell speed travels with coins** | Wallet-to-wallet transfers are never blocked. A transfer moves a proportional share of the sender's PPP Exit and current-window sells to the receiver. The receiver merges by balance-weighted days left, so total speed never grows and splitting wallets does not speed up the exit. Received coins sell right away at the inherited pace. **The 48h transfer-in lock is removed** (`TRANSFER_LOCK_DURATION`, `eligibleBalance`, `lockedTransferInBalance` no longer exist) |
> | **Creator tax** | Optional, immutable, `0%–3%` (`MAX_CREATOR_TAX_BPS = 300`). Max total swap fee `4%` (`3%` creator + `1%` PPP) |
> | **1% PPP fee split** | `50%` Protocol Treasury / `30%` `$PPP` Buy & Burn pot / `20%` 24h Community Pump pot (`PPPFeeVault`) |
> | **$PPP Buy & Burn** | `executePppBuyAndBurn(minTokensOut)` is **treasury-only** (manual, at the treasury's chosen time). The pot accumulates as ETH and is never withdrawable as ETH |
> | **24h Community Pump** | `executeDailyPump(winningToken, minTokensOut)` is **treasury-only**; the team hand-picks the winning community coin once per 24h; bought tokens are burned |
> | **Atomic Dev Buy** | Optional: `launchToken(params, devBuyEth, minDevTokensOut)` buys in the launch tx with the creator's own ETH; zero free dev tokens |
> | **Launch** | `$3` launch fee (live Chainlink ETH/USD), `$4,500` starting FDV, `1,000,000,000` fixed supply, ownerless, 100% permanently locked Uniswap v4 LP |
> | **Frontend** | The `Qhawe-ma/ppp` UI (Vite + React + TypeScript, exact `#CCFF00` / `rgb(204, 255, 0)` accent) wired with `wagmi` + `viem` + TanStack Query to Robinhood Chain Mainnet (`4663`). The Vite frontend lives at the repository root. Configure `VITE_PPP_FACTORY_ADDRESS`, `VITE_PPP_HOOK_ADDRESS`, `VITE_PPP_FEE_VAULT_ADDRESS`, `VITE_PPP_TOKEN_ADDRESS`, `VITE_ROBINHOOD_RPC_URL` in the root `.env` after running `DeployMainnet.s.sol` (mainnet `4663` only). Until configured, the site shows empty live data and disables transactions. |
> | **Tests** | `64/64` Foundry tests pass on a Robinhood Chain Mainnet fork (PPP Exit, no cap). Nothing deployed yet. |

> **Instructions for the Executing AI / Engineering Agent**
> Read this entire specification before writing any code. Every parameter, security rule, and constraint in this document has been finalized through multi-pass architecture review.
> - **Start with the Phase 1 Fork Spike (Section 11)** before building the full suite—verify Uniswap v4 `settle`/`take` ordering, EIP-1153 support, and Robinhood Chain contract addresses by live test, not assumption.
> - **Do NOT simplify away, weaken, or omit any anti-dump guardrail.**
> - **Do NOT add unrequested features** that violate the rules (no bonding curves, no decaying sell taxes, no surprise surge fees, no blocking wallet-to-wallet transfers, no admin backdoors).
> - **Pass the full Foundry security, router, and fuzz test matrix** (Section 9) before deploying to **Robinhood Chain Mainnet (`4663`)** (Mainnet only, skipping testnet).

---

## 1. Executive Summary & Core Vision

**PPP (Player Pump Player)** is a 100% on-chain memecoin launchpad on **Robinhood Chain** (Arbitrum Nitro Ethereum L2) designed to deter rapid dumps, panic cascades, and LP rugs while staying compatible with normal traders and trading terminals like **GMGN** and **Uniswap UniversalRouter**.

Every token launches **directly into a Uniswap v4 pool** at a **$4,500 starting market cap** with **permanently locked single-sided liquidity**, fixed predictable fees (`1%` PPP fee + optional immutable `0%–3%` creator tax), and a clean on-chain per-wallet daily sell cap of **`min(10% of eligible balance, 200,000 tokens)`** per rolling 24 hours.

### Non-Negotiable Design Pillars
1. **100% On-Chain Enforcement:** No off-chain sequencers, no centralized blocklists, no upgradeable admin keys on launched tokens.
2. **Open Wallet-to-Wallet Transfers:** Standard ERC-20 transfers between wallets are **never** blocked.
3. **Predictable, Fixed Fees:** Zero decaying taxes, zero surprise surge fees, zero pool-level sell freezes.
4. **Permanently Locked LP:** Liquidity is created exclusively by `PPPFactory` at launch and permanently locked via Uniswap v4 Hook rules (`beforeAddLiquidity` + `beforeRemoveLiquidity`).
5. **Clean Separation of Concerns:** `PPPToken` enforces PPP Exit directly on `PoolManager` transfers; `PPPHook` handles fees and permanent LP locks.

---

## 2. Target Network & On-Chain Addresses (Verify Live in Phase 1)

### Robinhood Chain (Arbitrum Nitro L2)
- **Mainnet Chain ID:** `4663`
- **Mainnet RPC:** `https://rpc.mainnet.chain.robinhood.com`
- **Deployment Target:** **Robinhood Chain Mainnet (`4663`) only (no testnet deployment).** All Foundry fork tests run directly against a live Mainnet (`4663`) fork.
- **Native Gas Token:** `ETH`
- **Transaction Ordering:** First-Come, First-Served (FCFS)
- **Max Contract Size:** `96 KB`
- **Block Explorer:** `https://robinhoodchain.blockscout.com`
- **Official Docs:** `https://docs.robinhood.com/chain/`

### Arbitrum Nitro Requirements
- Use `block.timestamp` for all 24-hour rolling windows (`86,400` seconds).
- Use `ArbSys(0x0000000000000000000000000000000000000064).arbBlockNumber()` whenever exact L2 block granularity is needed (`block.number` returns an L1 estimate on Arbitrum Nitro).
- Verify live Mainnet (`4663`) Uniswap v4 `PoolManager` code (since v4 `PoolManager` itself uses EIP-1153 `tstore`/`tload`, a live working `PoolManager` confirms EIP-1153 support on Mainnet `4663`).

### Mainnet Reference Addresses (Chain `4663` — Verify on Blockscout Before Deploy)
| Contract | Address |
| :--- | :--- |
| Uniswap v4 `PoolManager` | `0x8366a39CC670B4001A1121B8F6A443A643e40951` |
| Uniswap v4 `PositionManager` | `0x58daec3116aae6d93017baaea7749052e8a04fa7` |
| Uniswap v4 `Quoter` | `0x8dc178efb8111bb0973dd9d722ebeff267c98f94` |
| Uniswap v4 `StateView` | `0xf3334192d15450cdd385c8b70e03f9a6bd9e673b` |
| Uniswap `UniversalRouter` | `0x8876789976decbfcbbbe364623c63652db8c0904` |
| `WETH` | `0x0bd7d308f8e1639fab988df18a8011f41eacad73` |
| `USDG` | `0x5fc5360d0400a0fd4f2af552add042d716f1d168` |

---

## 3. Finalized Tokenomics, Launch Parameters & Uniswap v4 Tick Math

| Parameter | Exact Value | Notes |
| :--- | :--- | :--- |
| **Token Standard** | ERC-20 (`PPPToken`) | 18 decimals |
| **Total Supply** | `1,000,000,000 * 1e18` (1B) | Fixed for every launch; 100% minted at launch into initial Uniswap v4 LP |
| **Ownership** | Renounced / Ownerless | No `owner`, no `mint`, no `pause`, no `blacklist`, no mutable fee setters |
| **Launch Mechanism** | Direct Launch into Uniswap v4 | No bonding curve; immediately tradeable on Uniswap v4 |
| **Launch Fee** | `$3` worth of ETH | Paid by creator to `PPPFactory` treasury on `launchToken()` |
| **Starting Market Cap** | `$4,500` FDV | Single-sided initial LP starting at `$4,500` MC against native `ETH` |
| **PPP Launchpad Fee** | `1%` (`100` bps) | Fixed on every buy and every sell; routed to PPP treasury |
| **Optional Creator Tax** | `0%` to `3%` (`0`–`300` bps) | Chosen at launch, **immutable forever** |
| **Creator Tax Destination** | `Creator` OR `Holders` | Chosen at launch, **immutable forever** |
| **PPP Exit** (was Daily Sell Limit) | `1/30 of the bag per 24h`, no cap | Every bag exits in 30 days; speed travels with transferred coins |
| **Minimum Sell** | None | Multiple partial sells allowed up to `windowCap` |
| **Dust Exit** | Removed | No balance-based exemption; every balance sells at its PPP Exit pace |
| **Surprise / Surge / Decaying Fees** | **NONE** | Strictly forbidden |
| **Pool-Level Sell Block** | **NONE** | Strictly forbidden |

### Critical Uniswap v4 Currency Ordering & Tick Direction Math
In Uniswap v4, native ETH is `Currency.wrap(address(0))`, so **`currency0 = ETH`** and **`currency1 = PPPToken`** (`currency0 < currency1` on every launch).
- Pool price is **`price = token1 / token0`** (`PPPToken` per `1 ETH`), and `sqrtPriceX96 = sqrt(price) * 2^96`.
- Buying `PPPToken` (ETH in -> `PPPToken` out) makes `PPPToken` more expensive in ETH, which drives `token1 / token0` **down** -> **tick moves DOWN**.
- Therefore, a **single-sided `token1` (`PPPToken`) initial LP position MUST sit at or below `startTick`**:
  - **Initial LP Range:** `[tickLower, tickUpper] = [MIN_TICK_ALIGNED, startTick]`
  - Verify in Foundry that minting across `[MIN_TICK_ALIGNED, startTick]` requires **`0` ETH (`amount0 == 0`)** and **`1,000,000,000 * 1e18` `PPPToken` (`amount1 == TOTAL_SUPPLY`)**, and that buying with ETH fills cleanly downward from `startTick` as USD market cap rises from `$4,500`.
- *(If GMGN on Robinhood Chain requires `WETH` pairs instead of native `ETH`, handle both `currency0 == token` (`[startTick, MAX_TICK_ALIGNED]`) and `currency1 == token` (`[MIN_TICK_ALIGNED, startTick]`) explicitly in `PPPMath`.)*

### ETH/USD Pricing for `$3` Launch Fee & `$4,500` Starting Market Cap
- Check in Phase 1 whether a native Chainlink or Pyth ETH/USD feed is deployed on Robinhood Chain.
- If no on-chain oracle exists, put the owner-updatable `ethPriceUsd` role in `PPPFactory` behind a **multisig or hardware wallet** with strict bounds (`$500`–`$50,000`) and document it as the sole trusted factory parameter (affecting only future launches, never existing tokens).

---

## 4. Fee Architecture (Fixed, Clean & Predictable)

1. **Base Pool LP Fee:** `0%` LP fee; all fees are collected cleanly in `PPPHook` via Uniswap v4 **return deltas** (`beforeSwapReturnDelta` / `afterSwapReturnDelta`).
2. **PPP Launchpad Fee (`1%` = `100` bps):** Collected on every buy and sell in ETH (`currency0`), credited to `PPPFeeVault`, which splits it `50%` Protocol Treasury / `30%` `$PPP` Buy & Burn pot (treasury-only manual `executePppBuyAndBurn`) / `20%` 24h Community Pump pot (treasury-only hand-picked `executeDailyPump`).
3. **Optional Creator Tax (`0%`–`3%`, immutable at launch):**
   - **Mode `NONE` (`0` bps):** Total swap fee is strictly `1%`.
   - **Mode `CREATOR` (`1`–`300` bps):** Extra ETH fee share is credited to the creator's pull-claimable balance in `PPPFeeVault` (pull-over-push so a reverting creator contract can never block swaps).
   - **Mode `HOLDERS_BURN` (`1`–`300` bps):**
     - Automatically burns the tax portion of `PPPToken` (`currency1`) on every buy and sell (sending to `0x000000000000000000000000000000000000dEaD` or calling `_burn`), reducing circulating supply on every trade in O(1) gas.
     - **Exempt `PPPHook` from `PPPToken`'s PPP Exit accounting** because the holders-burn path moves tokens from `PoolManager` to `PPPHook` before burning.
     - **4-Way Return-Delta Fuzzing Required:** Explicitly handle and fuzz all 4 Uniswap v4 swap combinations (`exactIn`/`exactOut` x `buy`/`sell`) so specified vs. unspecified currency deltas balance to zero on every swap.

---

## 5. Anti-Dump Engine & Anti-Bypass Guardrails (Clean v3 `PoolManager` Model)

> **Superseded by PPP Exit (see the current-rules table at the top).** Section 5 below describes the old `min(10%, 200k)` daily cap and 48h transfer-in lock. PPP Exit today: buying `X` from `PoolManager` adds `X / 30` pace; selling keeps pace constant; wallet-to-wallet transfers move pace and window sells proportionally and the receiver merges by balance-weighted days left; routers pass pace through in the same transaction and end at 0; `DEAD` and the zero address get no pace from fee burns; no dust exemption (the old `<= 100` token dust exit is removed). Views: `pumpPace`, `pumpPaceRemaining`, `pumpPaceDaysLeft`, `windowResetAt`, and `getDailySellStatus` (6-tuple: totalBalance, userPumpPace, soldInWindow, remainingToday, windowResetAt, dustExitAvailable).

### 5.1 Why Classification Uses `PoolManager` Directly (Not a Hook Flag)
In Uniswap v4 flash accounting, `beforeSwap` and `afterSwap` run inside `PoolManager.swap()` using virtual deltas, while ERC-20 `settle`/`take` transfers typically execute after `swap()` returns inside the router's `unlockCallback()` (confirm exact ordering in the Phase 1 fork spike).

**Clean v3 Classification inside `PPPToken._update(from, to, amount)`:**
- **Exempt System Addresses:** Transfers where `from` or `to` is `PPPFactory` (initial LP mint) or `PPPHook` (holders-burn fee settlement) bypass cap/lock accounting.
- **Pool Buy (`from == PoolManager`):** Tokens are **pool-originated** -> immediately eligible for the 10% cap (exempt from Section 5.3's 48h transfer-in lock).
- **Pool Sell (`to == PoolManager`):** Enforce Section 5.2's rolling 24h daily sell cap against the seller (which also automatically caps sells into any shadow Uniswap v4 pool on `PoolManager`).
- **Wallet-to-Wallet Transfer (all other `from`/`to`):** Always open (never reverts); received tokens are subject to Section 5.3's 48h transfer-in exclusion.

### 5.2 Rolling 24-Hour Daily Sell Cap (Snapshot Model)
For each wallet `w`, store a packed struct:
- `windowStart` (`uint48`): timestamp when the active 24h window started.
- `windowCap` (`uint104`): snapshotted max sellable tokens for this 24h window.
- `soldInWindow` (`uint104`): tokens already sold by `w` in this 24h window.

On any **Pool Sell (`to == PoolManager`)** of `sellAmount` by seller `w`:
1. **Dust Exit Check:**
   - Let `bal = balanceOf(w)` and `eligibleBal = bal - lockedTransferInBalance(w)` (pre-sell).
   - If `bal <= 100 * 1e18`, require `sellAmount <= eligibleBal`, bypass `windowCap` / `soldInWindow` checks, and do NOT modify `windowStart`, `windowCap`, or `soldInWindow` (and return early)—this lets small legitimate holders exit 100% of their eligible balance cleanly while blocking a 100-token multi-wallet spray bypass.
2. **Window Expiry & Cap Snapshot:**
   - If `block.timestamp >= windowStart + 86_400` (or `windowStart == 0`):
     - Compute `eligibleBal = bal - lockedTransferInBalance(w)` (Section 5.3).
     - `windowStart = uint48(block.timestamp)`
     - `windowCap = uint104(min((eligibleBal * 5) / 100, 200_000 * 1e18))`
     - `soldInWindow = 0`
   - *(Snapshotting `windowCap` once at window start makes multiple partial sells clean, saves gas, prevents mid-window cap inflation from new buys, and guarantees zero rollover/stacking.)*
3. **Cap Enforcement:**
   - Require `soldInWindow + sellAmount <= windowCap`.
   - Update `soldInWindow += uint104(sellAmount)`.

### 5.3 48-Hour Transfer-In Exclusion (Anti-Wallet-Hopping & Anti-Borrow-to-Inflate)
- Any tokens received via a **wallet-to-wallet transfer** (not a `PoolManager` buy) are excluded from `eligibleBalance` for **48 hours** (`172,800` seconds).
- Implement with a bounded O(1)-gas structure (e.g., 4–8 fixed rolling time buckets or a weighted-expiry accumulator) so `lockedTransferInBalance(w)` never loops unboundedly.
- When `w` transfers tokens OUT to another wallet, deduct from locked balance proportionally (or locked-first) so ineligible tokens cannot be washed.
- **Why Cooldown Carryover Is Deleted:** With `windowCap` snapshotted at window start + 48h transfer-in exclusion, a fresh wallet receiving transferred tokens already has `eligibleBalance = 0` (`windowCap = 0`) for 24h, and an existing wallet's `windowCap` cannot be inflated by transferred tokens for 24h. Removing cooldown carryover simplifies the code AND eliminates dust-griefing attacks completely!

### 5.4 Router Compatibility & Smart-Contract Wallet Coverage (Verify in Phase 1 Spike)
- **No global smart-contract exemptions:** Smart-contract wallets (Gnosis Safe, ERC-4337, custom vaults/wrappers) holding tokens across transactions hit the exact same `min(10%, 200k)` cap.
- **Gate 0 (Phase 1 Routing Check + Phase 5 Canary):** Because intermediate routers `R` fail closed (`User -> R -> PoolManager` sees `R` with `eligibleBalance = 0` and reverts; `PoolManager -> R -> User` locks the buy for 24h), **Phase 1** MUST trace existing live Mainnet (`4663`) Uniswap v4 swaps on Blockscout (Token Transfers + Internal Txs tabs) to confirm whether GMGN/aggregators use an intermediate router, and **Phase 5** MUST run a live Mainnet canary launch on the final production contracts (expecting public bots to see it) to verify GMGN's honeypot scanner.
- **If Phase 1 confirms GMGN or target aggregators route through an intermediate contract `R`:**
  - Add minimal bidirectional transient-storage pass-through (`sellOriginator[R]` / `buyTransitAmount[R]`) that decrements and clears as tokens leave `R`.
  - **Tradeoff Decision on Mixed Originators:** Note that reverting on mixed-originator hops blocks solver/bundler multi-user batching in one tx; only add intermediate-router transit logic if GMGN actually requires it, and test real GMGN swap tx traces on Robinhood Chain first.

### 5.5 Uniswap v4 Hook Liquidity Locks (`PPPHook`)
- `beforeAddLiquidity`: **Reverts** unless `sender == PPPFactory` AND `!poolInitialized[poolId]`. **Critical Implementation Rule:** `PPPFactory` MUST call `PoolManager.unlock()` directly and invoke `PoolManager.modifyLiquidity()` inside its own `unlockCallback()` (do **NOT** route initial LP creation through `PositionManager`, or `sender` would be `PositionManager` and the hook check would revert).
- `beforeRemoveLiquidity`: **Always reverts.** Permanent LP lock—zero withdrawal path.

---

## 6. Known Theoretical Limits, Liquidity Dynamics & External Tool Risks

> **Note:** written for the old `min(10%, 200k)` cap and 48h lock. Under PPP Exit every bag sells 1/30 a day and is out in 30 days, with no cap.

Be 100% transparent about these real bounds in architecture, testing, and user-facing copy:
1. **Multi-Wallet Sybil Splitting (Including Block-0 Buys):**
   - An insider who buys across 250 wallets directly from the pool at launch gets **immediate eligibility** on all 250 wallets (no 48h delay), allowing `250 * min(10%, 200k)` per day across those wallets (and buying `<= 100` tokens per wallet across many wallets grants immediate 100% dust exit on each wallet).
   - Likewise, a whale can split tokens across wallets and wait 48h.
   - **What PPP genuinely guarantees:** No single wallet can nuke the chart, casual/impulsive dumps and instant wallet-hopping are blocked, and coordinating hundreds of wallets adds real operational friction.
2. **Thin Initial Liquidity at `$4,500` FDV:**
   - A full-range single-sided position starting at `$4,500` FDV behaves like constant-product with ~$4.5k virtual ETH reserves: a `$100` buy takes ~`2%` of supply, and roughly **`$60k` of net buying** pushes the coin to `$1M` MC. Expect block-0 snipers to compete on early launches.
3. **Shadow / OTC Venues:**
   - Because wallet-to-wallet transfers are open, someone can OTC-trade or create a non-v4 pool with their own ETH. However, any sell back into the Uniswap v4 `PoolManager` is capped.
4. **GMGN / Honeypot Scanner Risk (MUST TEST ON MAINNET CANARY):**
   - Automated token scanners (including GMGN, GoPlus, Honeypot.is) often simulate buying tokens and immediately selling **100%** of the test balance. A sell that reverts above `10%` or `200k` **may trigger a false-positive "honeypot" warning** unless the simulated buy is `<= 100` tokens (dust exit) or the scanner understands PPP's cap!
   - **Action Required:** Run a quiet `$3` Mainnet (`4663`) canary token launch first (before public promotion) to verify GMGN's routing and honeypot scanner live (and if needed, coordinate with GMGN / verify how small-amount simulations behave with the `1,000`-token dust exit).
5. **Accurate Marketing Language:** Claim only what code guarantees: **"Permanently locked Uniswap v4 LP (zero LP rug), ownerless renounced token, fixed predictable fees, and on-chain PPP Exit: everyone sells 1/30 of their bag per day and is out in 30 days."**

---

## 7. Smart Contract Architecture

```text
contracts/
├── src/
│   ├── PPPFactory.sol          # Launches PPPToken + initializes Uniswap v4 pool at $4,500 MC ($3 fee)
│   ├── PPPToken.sol            # Ownerless ERC-20: PoolManager buy/sell classification, PPP Exit (1/30 per day, speed travels with transfers)
│   ├── PPPHook.sol             # Singleton Uniswap v4 Hook: permanent LP lock + fixed 1% / optional 0–3% fees
│   ├── PPPFeeVault.sol         # Protocol treasury & pull-based creator fee claims
│   ├── interfaces/
│   │   ├── IPPPFactory.sol
│   │   ├── IPPPToken.sol
│   │   ├── IPPPHook.sol
│   │   └── IPPPFeeVault.sol
│   └── libraries/
│       ├── PPPMath.sol         # Exact tick/sqrtPriceX96 math ([MIN_TICK_ALIGNED, startTick] for currency0=ETH)
│       └── HookMiner.sol       # CREATE2 salt miner for Uniswap v4 hook permission bits
├── test/
│   ├── spike/                  # Phase 1 Robinhood Chain fork spike (settle/take order, EIP-1153, UniversalRouter)
│   ├── unit/                   # Factory, Token, Hook, FeeVault, TickMath unit tests
│   ├── security/               # Full exploit & bypass test matrix (Section 9)
│   └── invariant/              # Stateful Foundry fuzz & invariant tests
├── script/
│   └── DeployMainnet.s.sol     # Robinhood Chain Mainnet (4663) only
└── README.md                   # REQUIRED: Plain-English architecture, deploy, verify & operations guide
```

---

## 8. Reference Math Sanity Checks

> **Note:** written for the old `min(10%, 200k)` cap and 48h lock. Under PPP Exit every bag sells 1/30 a day and is out in 30 days, with no cap.

- **Early Buyer ($100 at ~$5k MC):** Buys ~`20,000,000` tokens (`2%` supply). `10%` = `2M`, capped at **`200,000` tokens/day**.
- **Mid/Late Buyer ($100 at $1M MC):** Buys `100,000` tokens. `10%` = **`10,000` tokens/day** (`< 200k`).
- **Dust Bag (`<= 100` tokens):** Dust exit allows selling **`100%` in 1 swap**.
- **Skips 7 Days:** Day 8 cap is still `min(10% of eligible balance, 200,000)`. Zero stacking.

---

## 9. Mandatory Foundry Security & Fuzz Test Matrix

> **Note:** written for the old `min(10%, 200k)` cap and 48h lock. Under PPP Exit every bag sells 1/30 a day and is out in 30 days, with no cap.

1. `test_Spike_V4SettleTakeOrderingAndDeltaNetting`: Live fork test confirming exact `PoolManager` transfer timing (`settle`/`take` after `afterSwap`), UniversalRouter/Permit2 direct-hop behavior, and EIP-1153 support.
2. `test_InitialSingleSidedLP_TickDirectionAndAmounts`: Verifies `PPPFactory.launchToken()` mints `1B` tokens into `[MIN_TICK_ALIGNED, startTick]` with `0` ETH required at `$4,500` FDV, and ETH buys move tick downward cleanly.
3. `test_NormalBuyAndPartialSellsWithin24h`: Multiple partial sells totaling `windowCap` succeed; `+1 wei` reverts.
4. `test_HardCap200kEnforcement`: Whale holding `50M` tokens can sell at most `200,000` tokens in 24h; `200,001` reverts.
5. `test_MidWindowBuyDoesNotInflateWindowCap`: Wallet starts window with `100k` (`windowCap = 5k`), buys `1M` mid-window -> stays capped at `5k` until window resets.
6. `test_WindowResetAndNoRollover`: After `24h + 1s`, cap resets; skipping 10 days does NOT stack allowance.
7. `test_DustExit`: Wallet with `100` eligible tokens sells `100%` in one swap; wallet with `101` tokens is capped at `10%`; fresh wallet receiving transferred tokens via wallet-to-wallet transfer cannot instant-sell until the 48h transfer-in lock expires.
8. `test_WalletToWalletTransferAlwaysOpen`: Transfers succeed before and after hitting daily sell cap.
9. `test_Bypass_WalletHoppingBlocked`: Wallet A sells 200k, transfers 10M to fresh Wallet B, Wallet B immediately tries to sell -> reverts (`eligibleBalance = 0` for 24h).
10. `test_NoDustGriefingSurface`: Attacker A sends `1` token (or `500` tokens) to innocent Whale B -> Whale B's existing eligible balance and `200k` daily sell cap are completely unaffected.
11. `test_Bypass_BorrowToInflateBlocked`: Small Wallet C (`50k` tokens) receives `4M` tokens via wallet-to-wallet transfer, tries to sell `200k` -> reverts; after 24h, tokens become eligible.
12. `test_DirectPoolBuyImmediatelyEligible`: User buys `100k` tokens via `UniversalRouter` (`PoolManager -> User`) and immediately sells `10,000` tokens (`10%`) in the next block -> succeeds.
13. `test_Bypass_SmartContractWalletDumpBlocked`: Gnosis Safe / custom contract holding `10M` tokens tries to sell `500k` -> reverts (capped at `200k`).
14. `test_Bypass_ShadowV4PoolSellCapped`: Selling into an unauthorized shadow Uniswap v4 pool on `PoolManager` still hits `to == PoolManager` and is capped.
15. `test_Bypass_SingleSidedLPDumpBlocked`: Non-factory call to `beforeAddLiquidity` -> reverts.
16. `test_Bypass_LiquidityRugBlocked`: Any call to `beforeRemoveLiquidity` -> always reverts.
17. `test_CreatorTaxModesAndHoldersBurnFuzzBothDirections`: Tests `0%`, `3%` Creator (claimable in `PPPFeeVault`), `3%` Holders burn (verifying `PPPHook` exemption) across all 4 Uniswap v4 swap combinations (`exactIn`/`exactOut` x `buy`/`sell`), and verifies `301` bps reverts.
18. `test_FlashTakeAndSettleEdgeCases`: Fuzz test calling Uniswap v4 flash `PoolManager.take()` + `settle()` round-trips mid-unlock to confirm they cannot bypass caps, corrupt `eligibleBalance`, or grief pools.
19. `invariant_SingleWalletNeverExceedsDailyCap` + `test_SybilSplitEmpiricalBound`: Stateful fuzz/invariant suite (`>= 10,000` runs) proving no single wallet can exceed `min(10% eligible, 200k)` per 24h, plus an explicit test documenting the multi-wallet launch-buy Sybil bound.

---

## 10. Frontend & Indexing Blueprint

- **Stack (v2):** the `Qhawe-ma/ppp` UI — Vite + React 19 + TypeScript + Tailwind CSS 4 (exact `#CCFF00` / `rgb(204, 255, 0)` accent) + `wagmi` + `viem` + TanStack Query, configured for **Robinhood Chain Mainnet (`4663`) only**. The Vite app lives at the repository root. Hash routes: `#explore`, `#launch`, `#token/<address>`, `#profile`, `#fees`. The site reads `PPPFactory` `TokenLaunched` logs directly from the RPC (no separate indexer required).
- **Indexer:** Ponder / Envio / Subgraph listening to `PPPFactory.TokenLaunched` and `PoolManager.Swap`.
- **Pages:**
  1. **Launch Feed:** Live PPP coins, market cap, 24h volume, immutable creator tax badge (`0%–3%` Creator/Holders), `Locked LP` badge.
  2. **1-Click Launch Page:** Metadata, IPFS image, optional Creator Tax (`0%–3%`) + destination toggle (`Creator` / `Holders`), transparent summary (`$3` fee, `$4,500` MC, `1B` supply, `1%` PPP fee, permanent LP lock, `1/30 per day PPP Exit, 30-day exit).
  3. **Token Trade Page:** Live chart, Uniswap v4 swap panel, **Live "Your Daily Sell Gauge"** (PPP Exit: "You can sell X today, resets in HH:MM, out in N days", sold today vs pace, reset countdown, dust-exit indicator), and direct `gmgn.ai/?chain=robinhood` link.
  4. **Creator Dashboard:** Launched coins + 1-click **Claim Creator Fees** from `PPPFeeVault`.

---

## 11. Phased Execution Plan

1. **Phase 1 — Live Mainnet (`4663`) Fork Spike & Verification (DO FIRST):**
   - Fork **Robinhood Chain Mainnet (`4663`)** in Foundry and run `Spike.t.sol`.
   - Verify all live Mainnet contract addresses on `robinhoodchain.blockscout.com`, ETH/USD oracle availability, actual Uniswap v4 `settle`/`take` transfer ordering, and a live Robinhood Chain v4 swap trace on Blockscout (Token Transfers + Internal Txs tabs).
2. **Phase 2 — Core Smart Contracts (Mainnet `4663`):** Implement `PPPMath`, `PPPToken`, `PPPHook`, `PPPFactory`, `PPPFeeVault`, and `HookMiner`.
3. **Phase 3 — Full Security & Fuzz Test Suite (Mainnet Fork):** Implement and pass all 19 tests in Section 9 against a live **Mainnet (`4663`) fork**, including 10k-run fuzz & invariant tests. Show full green `forge test` output before moving on.
4. **Phase 4 — Frontend, Indexer & Complete `README.md`:** Build the frontend + Live Daily Sell Gauge configured for Mainnet (`4663`), plus a clear, complete **`README.md`** explaining the architecture, contract addresses, setup, deployment commands, Blockscout verification, and operational steps.
5. **Phase 5 — Pre-Launch Review, Mainnet (`4663`) Deploy & Quiet Canary Check:** Complete an independent security review of `PPPToken` and `PPPHook`, deploy to **Robinhood Chain Mainnet (`4663`)**, verify on Blockscout, and run a `$3` canary launch on the final production contracts with the real treasury address (note: on-chain bots watch launch events, so expect real trades) to confirm GMGN indexing and scanner behavior before public promotion.
