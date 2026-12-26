# PPP — Player Pump Player

A memecoin launchpad for **Robinhood Chain Mainnet (chain ID 4663)**. Creators launch a coin in one transaction. The coin goes straight into a Uniswap v4 pool whose liquidity is locked forever. Every holder sells on PPP Exit: 1/30 of their bag per day, so every bag is out in 30 days.

> **Network:** Robinhood Chain **Mainnet (4663)** only. There is no testnet setup. The tests run against a copy ("fork") of live mainnet, so they use the real Uniswap v4 and Chainlink contracts.
>
> **Status (hardened v2):** the contracts, 52/52 tests, deploy script and the new wired website (the Qhawe-ma/ppp UI) are built and tested. **Nothing has been deployed yet.** Before any real-money deployment, an independent reviewer should check `PPPToken` and `PPPHook`. Passing tests is not an audit.

---

## 1. What PPP is, in plain English

A creator fills in a name and symbol and clicks **Launch**. PPP then:

1. Creates a new token with a **fixed supply of 1,000,000,000 (1B)**. Nobody can mint more later, and the token has no owner or admin.
2. Puts **all 1B tokens** into a new Uniswap v4 pool, paired with ETH, at a **starting market cap of $4,500**.
3. **Locks that liquidity forever.** The pool's hook (`PPPHook`) rejects every attempt to remove liquidity, so the creator cannot pull the pool ("rug").

Anyone can then buy and sell the coin on Uniswap, on GMGN, or on the PPP website.

### The rules

| Rule | How it works |
| :--- | :--- |
| **Fixed 1B supply** | Every coin mints exactly 1,000,000,000 tokens at launch. There is no mint function and no owner. |
| **$3 launch fee** | The creator pays a fee worth **$3 in ETH**. The contract converts $3 to ETH with the live **Chainlink ETH/USD** price. If you send more than the fee, the extra ETH is refunded automatically. |
| **$4,500 starting market cap** | The pool opens at a price that values all 1B tokens at $4,500. |
| **100% locked liquidity** | All tokens go into the pool, and liquidity can never be removed. |
| **PPP Exit** | Every holder can sell **1/30 of their bag per 24 hours**. Every bag, big or small, is fully out in **30 days**. There is no token cap. The 24h window starts at your first sell and resets 24 hours later. |
| **Sell speed travels with the coins** | When coins move wallet to wallet, a proportional share of the sender's PPP Exit (and of any sells already made in the current window) moves with them. The receiver's finish date becomes a balance-weighted blend of both bags, so the total sell speed across wallets never goes up. Splitting a bag across wallets does not get it out faster. Received coins can be sold right away at the inherited pace. There is **no 48h transfer-in lock**. |
| **No dust exemption** | The old 100-token dust exit is removed. Every balance, big or small, sells at its PPP Exit pace (at most 1/30 per 24 hours). Final leftovers still clear by day 30 or 31 because they are no bigger than the daily pace. |
| **1% swap fee (50/30/20 split)** | Every buy and sell pays a fixed **1% PPP fee in ETH**. PPPFeeVault splits it: **50%** Protocol Treasury, **30%** $PPP Buy & Burn pot, **20%** 24h Community Pump pot. Both pots can only ever buy tokens on Uniswap v4 and burn them to the burn address; neither can be withdrawn as ETH. |
| **Manual $PPP Buy & Burn** | The 30% pot builds up as ETH. Only the **treasury** can trigger it (executePppBuyAndBurn), whenever it chooses. |
| **24h Community Pump** | Once every 24 hours, the **treasury** hand-picks one community coin and triggers executeDailyPump. The 20% pot buys that coin and burns it. |
| **Atomic Dev Buy (optional)** | The creator can buy their coin with their own ETH inside the launch transaction. Creators get **zero free tokens**. |
| **Optional creator tax (0–3%)** | At launch, the creator can add an extra tax of up to **3%** (300 bps), so the highest total swap fee on any coin is **4%** (3% creator + 1% PPP). It is fixed forever once the coin launches. There are three choices: **None**; **Creator ETH**, where the extra fee is collected in ETH and the creator claims it on the Creator Fees page; or **Auto-Burn for Holders**, where the extra share is taken in tokens and sent to the burn address `0x…dEaD` on every trade, which slowly reduces supply for holders. |
| **GMGN compatible** | Coins live in ordinary Uniswap v4 pools. GMGN and other trading terminals can route trades to them. Sells made through routers and aggregators are counted against the real seller's daily limit. |

### Honest limits

- PPP Exit follows the coins, so moving a bag to other wallets after buying does not speed up the exit. One person who **buys from the pool in many fresh wallets up front** still gets 1/30 per day in each of those wallets. No on-chain rule can stop that, but it has to be planned before buying and costs more.
- Smart contracts cannot stop a price from falling. They only slow down how fast one wallet can sell.

---

## 2. Folder layout

`@
ppp/                             ← Qhawe-ma/ppp repository root
├── README.md                  ← this guide
├── docs/
│   └── PPP_MASTER_PLAN.md     ← the full technical specification (v4)
├── contracts/                 ← Solidity smart contracts (Foundry)
│   ├── src/
│   │   ├── PPPFactory.sol     ← launches coins, charges the $3 fee, creates the pool, optional Atomic Dev Buy
│   │   ├── PPPToken.sol       ← the coin: PPP Exit (1/30 of the bag per 24h, 30-day exit, speed travels with transfers), no dust exemption
│   │   ├── PPPHook.sol        ← Uniswap v4 hook: locked LP, 1% fee, creator tax 0-3% / burn
│   │   ├── PPPFeeVault.sol    ← 50/30/20 fee split; creator claims; treasury-only buy & burn and daily pump
│   │   ├── interfaces/        ← interfaces used by the contracts
│   │   └── libraries/         ← PPPMath (price/tick math) and HookMiner (hook address mining)
│   ├── script/
│   │   └── DeployMainnet.s.sol← deploys everything to mainnet 4663 and wires it together
│   ├── test/                  ← 52 tests that run on a live mainnet fork
│   │   ├── spike/             ← Phase 1 checks of the live Uniswap v4 contracts
│   │   ├── unit/              ← rules: launch, fees, PPP Exit, burn
│   │   ├── security/          ← bypass attempts, locked LP, access control
│   │   ├── invariant/         ← random sequences of actions that must never break the rules
│   │   ├── frontend/          ← checks that the website's swap encoding works on the live router
│   │   └── helpers/
│   ├── deployments/           ← deployment output (created by the deploy script)
│   ├── .env.example           ← deployment settings template (no keys inside)
│   └── foundry.toml           ← compiler and test settings
├── index.html                 ← Vite frontend lives at the repository root (Vercel / Netlify / Cloudflare Pages auto-detect)
├── package.json
├── vite.config.ts
├── tsconfig.json
├── .env.example               ← website settings template (VITE_PPP_* addresses)
├── public/                    ← ppp-logo.png, favicons (#CCFF00), avatars.jpg
└── src/                       ← website v2 (Vite + React 19 + TypeScript + Tailwind 4 + wagmi/viem)
    ├── App.tsx                ← routes (#explore, #launch, #token/<address>, #profile, #fees): token page, launch, profile
    ├── Market.tsx             ← Explore grid/list, 24h Community Pump hero, PPP logo, avatars, real price charts
    ├── index.css              ← design system; --accent: #CCFF00 / rgb(204, 255, 0)
    ├── Providers.tsx          ← wagmi + TanStack Query providers (Robinhood Chain 4663)
    ├── lib/abis/              ← ABIs exported from the compiled hardened v2 contracts
    └── lib/                   ← chain config (4663), addresses, data hooks, swap encoding, formatting
`@

---

## 3. Robinhood Chain Mainnet (4663) addresses used

These addresses were checked live on mainnet during development.

| What | Address |
| :--- | :--- |
| Uniswap v4 **PoolManager** | `0x8366a39CC670B4001A1121B8F6A443A643e40951` |
| Uniswap v4 **PositionManager** | `0x58daec3116aae6d93017baaea7749052e8a04fa7` |
| Uniswap v4 **Quoter** (price previews) | `0x8dc178efb8111bb0973dd9d722ebeff267c98f94` |
| Uniswap v4 **StateView** (pool price) | `0xf3334192d15450cdd385c8b70e03f9a6bd9e673b` |
| Uniswap **UniversalRouter** (swaps) | `0x8876789976dEcBfCbBbe364623C63652db8C0904` |
| **Permit2** (sell approvals) | `0x000000000022D473030F116dDEE9F6B43aC78BA3` |
| **Chainlink ETH/USD** price feed | `0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9` |
| Canonical **CREATE2 deployer** (used for the hook) | `0x4e59b44847b379578588920cA78FbF26c0B4956C` |

Network details: RPC `https://rpc.mainnet.chain.robinhood.com`, explorer `https://robinhoodchain.blockscout.com`, gas token **ETH**.

PPP's own contracts (`PPPFeeVault`, `PPPHook`, `PPPFactory`) do not exist until you deploy them. Their addresses are written to `contracts/deployments/mainnet-4663.json` after a real deployment.

---

## 4. Step by step

### What you need

- **Foundry** (forge/cast): https://book.getfoundry.sh/getting-started/installation
- **Node.js 20 or newer** and npm: https://nodejs.org
- An internet connection. The tests read live mainnet data.

### Step 1: Install the contract dependencies and run the tests

The zip does not include the dependency folder `contracts/lib` because it is large. Install it once, pinned to the exact versions the project was built and tested with:

`@bash
cd contracts
forge install foundry-rs/forge-std --no-git
forge install Uniswap/v4-core@a7cf038cd568801a79a9b4cf92cd5b52c95c8585 --no-git
`@

The second command also brings in the OpenZeppelin contracts (5.0.2) and solmate that v4-core uses. Do **not** upgrade OpenZeppelin: newer versions need a newer Solidity compiler than this project uses (0.8.26).

Then run the tests. They run on a fork of live mainnet:

`@bash
forge test --fork-url https://rpc.mainnet.chain.robinhood.com -vv
`@

You should see **52 tests passed, 0 failed**.

### Step 2: Deploy to Robinhood Chain Mainnet (4663)

> **Your private key is yours alone.** Never share it with anyone, never paste it into a chat, email or AI tool, and never commit a `.env` file. The safest options are a hardware wallet (`--ledger` / `--trezor`) or typing the key into a hidden prompt (`--interactive`).

1. Get an **independent review** of the contracts first.
2. Make sure the deployer wallet holds a little ETH on Robinhood Chain for gas. The whole deployment costs well under 0.001 ETH at current gas prices.
3. Choose your **treasury address**. It receives the $3 launch fees and the 1% PPP fees. A multisig is recommended.
4. **Dry run first.** This simulates the deployment on a copy of mainnet and sends nothing:

   `@bash
   cd contracts
   TREASURY_ADDRESS=0xYourTreasuryAddress \
     forge script script/DeployMainnet.s.sol --fork-url https://rpc.mainnet.chain.robinhood.com --sender 0xYourDeployerAddress
   `@

   It should end with `SIMULATION COMPLETE`. The addresses it prints are simulated and will differ from the real ones.
5. **Real deployment.** Pick ONE way to provide the signing wallet:

   `@bash
   # A) Hidden prompt: the key is typed locally and never saved (recommended for a hot wallet)
   TREASURY_ADDRESS=0xYourTreasuryAddress \
     forge script script/DeployMainnet.s.sol --rpc-url https://rpc.mainnet.chain.robinhood.com \
     --interactive --broadcast

   # B) Hardware wallet
   TREASURY_ADDRESS=0xYourTreasuryAddress \
     forge script script/DeployMainnet.s.sol --rpc-url https://rpc.mainnet.chain.robinhood.com \
     --ledger --broadcast

   # C) Local .env file on your own computer (cp .env.example .env, then fill it in; keep it private)
   source .env
   forge script script/DeployMainnet.s.sol --rpc-url https://rpc.mainnet.chain.robinhood.com --broadcast
   `@

The script refuses to run on any chain other than 4663. It does the following, in the same order the tests use:

1. Deploys `PPPFeeVault` with your treasury.
2. Finds a CREATE2 salt so the `PPPHook` address ends in the permission bits `8acc` that Uniswap v4 requires.
3. Deploys `PPPHook` with that salt. The hook records your deployer address as the only address allowed to connect the factory.
4. Calls `feeVault.setHook(hook)`.
5. Deploys `PPPFactory`.
6. Calls `hook.setFactory(factory)`.
7. Checks the wiring, prints all addresses and the frontend settings lines, and writes `deployments/mainnet-4663.json`.

A dry run writes `deployments/mainnet-4663.simulated.json` instead, so simulated addresses are never confused with real ones.

### Step 3: Verify the contracts on Blockscout

Verifying publishes the source code so anyone can read what the contracts do.

`@bash
forge verify-contract <PPPFactory address> src/PPPFactory.sol:PPPFactory \
  --chain-id 4663 --verifier blockscout \
  --verifier-url https://robinhoodchain.blockscout.com/api/ \
  --constructor-args $(cast abi-encode "c(address,address,address,address)" \
     0x8366a39CC670B4001A1121B8F6A443A643e40951 <PPPHook address> \
     0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9 <treasury address>)
`@

Repeat for the other two contracts:

- `<PPPFeeVault address>` with `src/PPPFeeVault.sol:PPPFeeVault` and constructor args `(treasury)`.
- `<PPPHook address>` with `src/PPPHook.sol:PPPHook` and constructor args `(PoolManager, PPPFeeVault, deployer)`.

If the command-line verification fails, open each contract on https://robinhoodchain.blockscout.com, click **Verify & Publish**, and upload the standard JSON input from `forge verify-contract --show-standard-json-input`.

### Step 4: Run the website locally or deploy it to Vercel

`@bash
# Vite frontend lives at the repository root
npm install
cp .env.example .env
`@

Edit `.env` and paste the addresses printed by the deploy script:

`@
VITE_PPP_FACTORY_ADDRESS=0x...
VITE_PPP_HOOK_ADDRESS=0x...
VITE_PPP_FEE_VAULT_ADDRESS=0x...
VITE_PPP_TOKEN_ADDRESS=            # optional: $PPP flagship token, after it is launched
VITE_ROBINHOOD_RPC_URL=https://rpc.mainnet.chain.robinhood.com
VITE_PRIVY_APP_ID=                 # optional public Privy App ID; empty keeps the injected-wallet fallback
`@

`PRIVY_APP_SECRET` is server-side only. Never prefix it with `VITE_`, and never commit it or any `.env` file.

Then run it:

`@bash
npm run dev      # development
# or
npm run build    # production build -> dist (single-file index.html + public images)
npx vite preview # serve the production build locally
`@

Vite reads `.env` at build time, so rebuild after changing addresses. If the addresses are empty, the site still loads with empty live data and disabled transaction buttons. It never pretends a transaction succeeded.

**Vercel / Netlify / Cloudflare Pages:** leave **Root Directory** at the repository root so the host auto-detects Vite. Build command `npm run build`, output directory `dist`, add the `VITE_PPP_*` variables and optional `VITE_PRIVY_APP_ID` under **Environment Variables**, and deploy. These values are public addresses or a public Privy App ID, not secrets. Do not add `PRIVY_APP_SECRET` to the frontend.

#### What the website does

The UI is the `Qhawe-ma/ppp` design (dark fintech layout, official PPP logo, exact `#CCFF00` / `rgb(204, 255, 0)` accent), wired to the hardened v2 contracts with wagmi + viem on Robinhood Chain Mainnet (4663). The Vite frontend lives at the repository root.

- **Explore (`#explore`)**: the 24h Community Pump hero shows the live `dailyPumpPot` and a countdown to `nextPumpTime`. Coins are discovered from `PPPFactory` `TokenLaunched` logs. Market cap and price come from the pool price (`StateView.getSlot0`) x live Chainlink ETH/USD; 24h volume and charts come from Uniswap v4 `Swap` logs. Grid/list toggle, search, and a local watchlist.
- **Launch (`#launch`)**: name, ticker, image/metadata URL, optional creator tax (**0-3%**) with destination (None / Creator ETH / Auto-Burn for Holders), and an optional **Atomic Dev Buy** (toggle + ETH amount + presets + slippage). It shows the live $3 launch fee from `getLaunchFeeWei()` and calls `launchToken(params)` or `launchToken(params, devBuyEth, minDevTokensOut)`.
- **Token (`#token/<address>`)**: coin stats, creator tax, Blockscout and GMGN links, a real price / market-cap chart, and a **Buy / Sell** panel. Quotes come from the Uniswap v4 Quoter; swaps go through the UniversalRouter (`V4_SWAP`). Sells need two approvals first: the token to Permit2, then Permit2 to the UniversalRouter. The panel blocks sells above your remaining daily allowance. The **PPP Exit** panel reads `PPPToken.getDailySellStatus()` live (a 6-tuple: total balance, PPP Exit, sold in window, remaining today, window reset time, dust-exit flag which is always false now) plus `pumpPaceDaysLeft()`, and shows "You can sell X today, resets in HH:MM, out in N days".
- **Profile / Creator fees (`#profile`, `#fees`)**: real ETH balance, holdings with live balances and remaining daily allowance, coins you launched, and claimable creator fees (`PPPFeeVault.creatorBalances(you)`) with a `claimCreatorFees()` button.
- Every transaction shows its real status and a Blockscout `/tx/...` link.

---

## 5. Security checklist

- [ ] An **independent review** of `PPPToken`, `PPPHook`, `PPPFactory` and `PPPFeeVault` is done before mainnet.
- [ ] All 52 tests pass on a fresh mainnet fork.
- [ ] The deployer key stays on your own computer or hardware wallet. It is never shared, pasted or committed.
- [ ] The treasury is a wallet or multisig you control. Check the address twice.
- [ ] The dry run succeeds on chain 4663 before broadcasting.
- [ ] Start with a **small canary launch**: one test coin with a small amount of real ETH. Buy and sell a little, and check the daily sell gauge.

## 6. Checks after deployment

Use `cast` with the addresses from `deployments/mainnet-4663.json`:

`@bash
RPC=https://rpc.mainnet.chain.robinhood.com
cast chain-id --rpc-url $RPC                                   # must be 4663
cast call <PPPFeeVault> "hook()(address)" --rpc-url $RPC         # must equal the PPPHook address
cast call <PPPHook> "factory()(address)" --rpc-url $RPC          # must equal the PPPFactory address
cast call <PPPHook> "deployer()(address)" --rpc-url $RPC         # must equal your deployer address
cast call <PPPFeeVault> "treasury()(address)" --rpc-url $RPC     # must equal your treasury
cast call <PPPFactory> "getLaunchFeeWei()(uint256)" --rpc-url $RPC   # about $3 worth of ETH
`@

Also check that:

- The `PPPHook` address ends in `8acc`.
- All three contracts are verified on Blockscout.
- The website shows live coins and enables transactions once the `VITE_PPP_*` addresses are set and the site is rebuilt.

---

## 7. Notes for developers

- `PPPHook` takes an explicit `wiringAdmin` constructor argument. Foundry deploys salted CREATE2 contracts through the canonical CREATE2 deployer `0x4e59…956C`, so `msg.sender` inside the hook's constructor is that helper, not your wallet. The deploy script passes your deployer address as `wiringAdmin`.
- The launch fee function is named `getLaunchFeeWei()` in the contract.
- The website builds UniversalRouter swaps the same way live swaps on Robinhood Chain do: command `0x10`, actions `06 0c 0f`, with the swap parameters encoded as a struct. `test/frontend/FrontendSwapEncoding.t.sol` sends exactly that encoding to the live router on a fork and checks that a buy and a sell both succeed and match the Quoter preview.
