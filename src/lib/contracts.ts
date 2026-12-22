import { isAddress, type Address } from "viem";
import factoryAbiJson from "./abis/PPPFactory.json";
import hookAbiJson from "./abis/PPPHook.json";
import feeVaultAbiJson from "./abis/PPPFeeVault.json";
import tokenAbiJson from "./abis/PPPToken.json";

function envAddress(v: string | undefined): Address | undefined {
  if (!v) return undefined;
  const t = v.trim();
  if (!isAddress(t)) return undefined;
  if (/^0x0{40}$/i.test(t)) return undefined;
  return t as Address;
}

const env = import.meta.env;

export const FACTORY_ADDRESS = envAddress(env.VITE_PPP_FACTORY_ADDRESS as string | undefined);
export const HOOK_ADDRESS = envAddress(env.VITE_PPP_HOOK_ADDRESS as string | undefined);
export const FEE_VAULT_ADDRESS = envAddress(env.VITE_PPP_FEE_VAULT_ADDRESS as string | undefined);
/** Optional: the $PPP flagship token (once launched and wired into PPPFeeVault). */
export const PPP_TOKEN_ADDRESS = envAddress(env.VITE_PPP_TOKEN_ADDRESS as string | undefined);
export const RPC_URL =
  (env.VITE_ROBINHOOD_RPC_URL as string | undefined)?.trim() || "https://rpc.mainnet.chain.robinhood.com";

/** True once the core PPP contracts are configured. Before that, live data stays empty and transactions stay disabled. */
export const IS_CONFIGURED = Boolean(FACTORY_ADDRESS && HOOK_ADDRESS && FEE_VAULT_ADDRESS);

// Verified Robinhood Chain Mainnet (4663) infrastructure
export const POOL_MANAGER: Address = "0x8366a39CC670B4001A1121B8F6A443A643e40951";
export const POSITION_MANAGER: Address = "0x58daec3116aae6d93017baaea7749052e8a04fa7";
export const QUOTER: Address = "0x8dc178efb8111bb0973dd9d722ebeff267c98f94";
export const STATE_VIEW: Address = "0xf3334192d15450cdd385c8b70e03f9a6bd9e673b";
/**
 * Uniswap UniversalRouter used for swaps. 0x8876…0904 is the router the Foundry fork test
 * test/frontend/FrontendSwapEncoding.t.sol exercises with this exact calldata layout.
 * Override with VITE_UNIVERSAL_ROUTER_ADDRESS if needed (e.g. 0x204FAca1764B154221e35c0d20aBb3c525710498,
 * another live UniversalRouter on 4663 that also reports the same PoolManager).
 */
export const UNIVERSAL_ROUTER: Address =
  envAddress(env.VITE_UNIVERSAL_ROUTER_ADDRESS as string | undefined) ??
  "0x8876789976dEcBfCbBbe364623C63652db8C0904";
export const PERMIT2: Address = "0x000000000022D473030F116dDEE9F6B43aC78BA3";
export const WETH: Address = "0x0bd7d308f8e1639fab988df18a8011f41eacad73";
export const CHAINLINK_ETH_USD: Address = "0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9";
export const NATIVE: Address = "0x0000000000000000000000000000000000000000";

export const EXPLORER = "https://robinhoodchain.blockscout.com";
export const explorerAddress = (a: string) => `${EXPLORER}/address/${a}`;
export const explorerTx = (h: string) => `${EXPLORER}/tx/${h}`;
export const gmgnToken = (a: string) => `https://gmgn.ai/robinhood/token/${a}`;
export const GMGN_HOME = "https://gmgn.ai/?chain=robinhood";

// Hardened v2 protocol constants (mirrors the contracts)
export const TICK_SPACING = 60;
export const TOTAL_SUPPLY_TOKENS = 1_000_000_000;
export const CAP_BPS = 1000n; // 10% of eligible balance
export const HARD_CAP_TOKENS = 200_000;
export const DUST_THRESHOLD_TOKENS = 100;
export const TRANSFER_LOCK_HOURS = 48;
export const MAX_CREATOR_TAX_BPS = 300; // 3%
export const PPP_FEE_BPS = 100; // 1%
export const START_FDV_USD = 4_500;
export const LAUNCH_FEE_USD = 3;

export const factoryAbi = factoryAbiJson as readonly unknown[];
export const hookAbi = hookAbiJson as readonly unknown[];
export const feeVaultAbi = feeVaultAbiJson as readonly unknown[];
export const tokenAbi = tokenAbiJson as readonly unknown[];

export const poolKeyComponents = [
  { name: "currency0", type: "address" },
  { name: "currency1", type: "address" },
  { name: "fee", type: "uint24" },
  { name: "tickSpacing", type: "int24" },
  { name: "hooks", type: "address" },
] as const;

export const quoterAbi = [
  {
    type: "function",
    name: "quoteExactInputSingle",
    stateMutability: "nonpayable",
    inputs: [
      {
        name: "params",
        type: "tuple",
        components: [
          { name: "poolKey", type: "tuple", components: poolKeyComponents },
          { name: "zeroForOne", type: "bool" },
          { name: "exactAmount", type: "uint128" },
          { name: "hookData", type: "bytes" },
        ],
      },
    ],
    outputs: [
      { name: "amountOut", type: "uint256" },
      { name: "gasEstimate", type: "uint256" },
    ],
  },
] as const;

export const stateViewAbi = [
  {
    type: "function",
    name: "getSlot0",
    stateMutability: "view",
    inputs: [{ name: "poolId", type: "bytes32" }],
    outputs: [
      { name: "sqrtPriceX96", type: "uint160" },
      { name: "tick", type: "int24" },
      { name: "protocolFee", type: "uint24" },
      { name: "lpFee", type: "uint24" },
    ],
  },
] as const;

export const universalRouterAbi = [
  {
    type: "function",
    name: "execute",
    stateMutability: "payable",
    inputs: [
      { name: "commands", type: "bytes" },
      { name: "inputs", type: "bytes[]" },
      { name: "deadline", type: "uint256" },
    ],
    outputs: [],
  },
] as const;

export const permit2Abi = [
  {
    type: "function",
    name: "allowance",
    stateMutability: "view",
    inputs: [
      { name: "user", type: "address" },
      { name: "token", type: "address" },
      { name: "spender", type: "address" },
    ],
    outputs: [
      { name: "amount", type: "uint160" },
      { name: "expiration", type: "uint48" },
      { name: "nonce", type: "uint48" },
    ],
  },
  {
    type: "function",
    name: "approve",
    stateMutability: "nonpayable",
    inputs: [
      { name: "token", type: "address" },
      { name: "spender", type: "address" },
      { name: "amount", type: "uint160" },
      { name: "expiration", type: "uint48" },
    ],
    outputs: [],
  },
] as const;

export const erc20Abi = [
  {
    type: "function",
    name: "allowance",
    stateMutability: "view",
    inputs: [
      { name: "owner", type: "address" },
      { name: "spender", type: "address" },
    ],
    outputs: [{ name: "", type: "uint256" }],
  },
  {
    type: "function",
    name: "approve",
    stateMutability: "nonpayable",
    inputs: [
      { name: "spender", type: "address" },
      { name: "amount", type: "uint256" },
    ],
    outputs: [{ name: "", type: "bool" }],
  },
  {
    type: "function",
    name: "balanceOf",
    stateMutability: "view",
    inputs: [{ name: "account", type: "address" }],
    outputs: [{ name: "", type: "uint256" }],
  },
] as const;

export const chainlinkAbi = [
  {
    type: "function",
    name: "latestRoundData",
    stateMutability: "view",
    inputs: [],
    outputs: [
      { name: "roundId", type: "uint80" },
      { name: "answer", type: "int256" },
      { name: "startedAt", type: "uint256" },
      { name: "updatedAt", type: "uint256" },
      { name: "answeredInRound", type: "uint80" },
    ],
  },
] as const;

export const swapEvent = {
  type: "event",
  name: "Swap",
  inputs: [
    { name: "id", type: "bytes32", indexed: true },
    { name: "sender", type: "address", indexed: true },
    { name: "amount0", type: "int128", indexed: false },
    { name: "amount1", type: "int128", indexed: false },
    { name: "sqrtPriceX96", type: "uint160", indexed: false },
    { name: "liquidity", type: "uint128", indexed: false },
    { name: "tick", type: "int24", indexed: false },
    { name: "fee", type: "uint24", indexed: false },
  ],
} as const;
