import { useQuery } from "@tanstack/react-query";
import { parseAbiItem, type Address, type PublicClient } from "viem";
import {
  FACTORY_ADDRESS,
  FEE_VAULT_ADDRESS,
  HOOK_ADDRESS,
  IS_CONFIGURED,
  NATIVE,
  POOL_MANAGER,
  QUOTER,
  TICK_SPACING,
  factoryAbi,
  feeVaultAbi,
  quoterAbi,
} from "./contracts";
import { errMsg } from "./format";

export const ZERO_ADDRESS: Address = "0x0000000000000000000000000000000000000000";
export const DEAD_ADDRESS: Address = "0x000000000000000000000000000000000000dEaD";

export type AdminVaultSnapshot = {
  treasury: Address;
  deployer: Address;
  hook: Address;
  factory: Address;
  pppToken: Address;
  treasuryBalance: bigint;
  pppBuyBurnPot: bigint;
  dailyPumpPot: bigint;
  totalCreatorPending: bigint;
  totalPppEthBurned: bigint;
  totalPppTokensBurned: bigint;
  nextPumpTime: bigint;
  lastPumpTime: bigint;
  lastPumpWinner: Address;
  lastPumpEth: bigint;
  lastPumpTokensBurned: bigint;
  pumpCount: bigint;
  totalDailyPumpEth: bigint;
  totalDailyPumpTokensBurned: bigint;
  pumpInterval: bigint;
  launchedCount: bigint | undefined;
};

export type AdminCoinRow = {
  address: Address;
  name: string;
  symbol: string;
  metadataURI: string;
  mcapUsd: number;
  vol24hUsd: number;
  change24h: number;
  holders: number | null;
  creatorTaxBps: number;
  taxMode: number;
  launchedAt: number;
};

export async function readAdminVault(client: PublicClient): Promise<AdminVaultSnapshot> {
  if (!FEE_VAULT_ADDRESS) {
    throw new Error("PPPFeeVault address is not configured.");
  }
  const readVault = (functionName: string) =>
    client.readContract({
      address: FEE_VAULT_ADDRESS!,
      abi: feeVaultAbi as never,
      functionName,
    } as never);

  const [
    treasury,
    deployer,
    hook,
    factory,
    pppToken,
    treasuryBalance,
    pppBuyBurnPot,
    dailyPumpPot,
    totalCreatorPending,
    totalPppEthBurned,
    totalPppTokensBurned,
    nextPumpTime,
    lastPumpTime,
    lastPumpWinner,
    lastPumpEth,
    lastPumpTokensBurned,
    pumpCount,
    totalDailyPumpEth,
    totalDailyPumpTokensBurned,
    pumpInterval,
    launchedCount,
  ] = await Promise.all([
    readVault("treasury"),
    readVault("deployer"),
    readVault("hook"),
    readVault("factory"),
    readVault("pppToken"),
    readVault("treasuryBalance"),
    readVault("pppBuyBurnPot"),
    readVault("dailyPumpPot"),
    readVault("totalCreatorPending"),
    readVault("totalPppEthBurned"),
    readVault("totalPppTokensBurned"),
    readVault("nextPumpTime"),
    readVault("lastPumpTime"),
    readVault("lastPumpWinner"),
    readVault("lastPumpEth"),
    readVault("lastPumpTokensBurned"),
    readVault("pumpCount"),
    readVault("totalDailyPumpEth"),
    readVault("totalDailyPumpTokensBurned"),
    readVault("PUMP_INTERVAL"),
    FACTORY_ADDRESS
      ? client
          .readContract({
            address: FACTORY_ADDRESS,
            abi: factoryAbi as never,
            functionName: "launchedTokensCount",
          } as never)
          .catch(() => undefined)
      : Promise.resolve(undefined),
  ]);

  return {
    treasury: treasury as Address,
    deployer: deployer as Address,
    hook: hook as Address,
    factory: factory as Address,
    pppToken: pppToken as Address,
    treasuryBalance: treasuryBalance as bigint,
    pppBuyBurnPot: pppBuyBurnPot as bigint,
    dailyPumpPot: dailyPumpPot as bigint,
    totalCreatorPending: totalCreatorPending as bigint,
    totalPppEthBurned: totalPppEthBurned as bigint,
    totalPppTokensBurned: totalPppTokensBurned as bigint,
    nextPumpTime: nextPumpTime as bigint,
    lastPumpTime: lastPumpTime as bigint,
    lastPumpWinner: lastPumpWinner as Address,
    lastPumpEth: lastPumpEth as bigint,
    lastPumpTokensBurned: lastPumpTokensBurned as bigint,
    pumpCount: pumpCount as bigint,
    totalDailyPumpEth: totalDailyPumpEth as bigint,
    totalDailyPumpTokensBurned: totalDailyPumpTokensBurned as bigint,
    pumpInterval: pumpInterval as bigint,
    launchedCount: launchedCount as bigint | undefined,
  };
}

export function useAdminVault(client: PublicClient | undefined, enabled: boolean) {
  return useQuery({
    queryKey: ["ppp-admin-vault", FEE_VAULT_ADDRESS, FACTORY_ADDRESS],
    enabled: Boolean(enabled && client && FEE_VAULT_ADDRESS),
    refetchInterval: 20_000,
    queryFn: () => readAdminVault(client as PublicClient),
  });
}

/** Lightweight onchain check for the treasury() address used by the UI gate. */
export function useVaultTreasury(client: PublicClient | undefined, enabled: boolean) {
  return useQuery({
    queryKey: ["ppp-vault-treasury", FEE_VAULT_ADDRESS],
    enabled: Boolean(enabled && client && FEE_VAULT_ADDRESS),
    staleTime: 60_000,
    queryFn: async () =>
      (await (client as PublicClient).readContract({
        address: FEE_VAULT_ADDRESS!,
        abi: feeVaultAbi as never,
        functionName: "treasury",
      } as never)) as Address,
  });
}

export type PoolKeyTuple = {
  currency0: Address;
  currency1: Address;
  fee: number;
  tickSpacing: number;
  hooks: Address;
};

/**
 * Quotes an exact-ETH buy on Uniswap v4 via the Robinhood Chain Quoter.
 * Returns null if the contracts are missing, pot is 0, or the quote call reverts.
 */
export async function quoteV4Buy(
  client: PublicClient,
  token: Address,
  ethIn: bigint,
): Promise<bigint> {
  if (!token || ethIn <= 0n) return 0n;
  const maxUint128 = (1n << 128n) - 1n;
  if (ethIn > maxUint128) throw new Error("Amount exceeds uint128 quote limit.");

  let poolKey: PoolKeyTuple | undefined;
  if (FACTORY_ADDRESS) {
    try {
      const k = (await client.readContract({
        address: FACTORY_ADDRESS,
        abi: factoryAbi as never,
        functionName: "getPoolKey",
        args: [token],
      } as never)) as PoolKeyTuple;
      if (k?.currency1 && k.hooks) poolKey = k;
    } catch {
      /* fallback to canonical key below */
    }
  }
  if (!poolKey) {
    if (!HOOK_ADDRESS) throw new Error("Hook address not configured.");
    poolKey = {
      currency0: NATIVE,
      currency1: token,
      fee: 0,
      tickSpacing: TICK_SPACING,
      hooks: HOOK_ADDRESS,
    };
  }

  const sim = await client.simulateContract({
    address: QUOTER,
    abi: quoterAbi,
    functionName: "quoteExactInputSingle",
    args: [
      {
        poolKey,
        zeroForOne: true,
        exactAmount: ethIn,
        hookData: "0x",
      },
    ],
  });
  return sim.result[0];
}

export function applySlippage(amountOut: bigint, slippageBps: number): bigint {
  if (amountOut <= 0n) return 0n;
  const clamped = Math.max(0, Math.min(5000, Math.round(slippageBps)));
  return (amountOut * BigInt(10_000 - clamped)) / 10_000n;
}

const transferEvent = parseAbiItem(
  "event Transfer(address indexed from, address indexed to, uint256 value)",
);

/**
 * Best-effort unique holder estimate from Transfer logs for a launched token.
 * Excludes zero, DEAD, PoolManager, and Factory addresses. Returns null on RPC
 * errors or when the contract set is not deployed.
 */
export async function estimateHolderCount(
  client: PublicClient,
  token: Address,
  fromBlock: bigint,
): Promise<number | null> {
  if (!IS_CONFIGURED) return null;
  try {
    const latest = await client.getBlockNumber();
    const maxRange = 2_000_000n;
    const start = latest > fromBlock && latest - fromBlock > maxRange ? latest - maxRange : fromBlock;
    const logs = await client.getLogs({
      address: token,
      event: transferEvent,
      fromBlock: start,
      toBlock: latest,
    });
    const balances = new Map<string, bigint>();
    const exclude = new Set([
      ZERO_ADDRESS.toLowerCase(),
      DEAD_ADDRESS.toLowerCase(),
      POOL_MANAGER.toLowerCase(),
      ...(FACTORY_ADDRESS ? [FACTORY_ADDRESS.toLowerCase()] : []),
    ]);
    for (const log of logs) {
      const args = log.args as { from?: Address; to?: Address; value?: bigint };
      const value = args.value ?? 0n;
      if (value === 0n) continue;
      if (args.from) {
        const k = args.from.toLowerCase();
        if (!exclude.has(k)) balances.set(k, (balances.get(k) ?? 0n) - value);
      }
      if (args.to) {
        const k = args.to.toLowerCase();
        if (!exclude.has(k)) balances.set(k, (balances.get(k) ?? 0n) + value);
      }
    }
    let count = 0;
    for (const bal of balances.values()) {
      if (bal > 0n) count += 1;
    }
    return count;
  } catch {
    return null;
  }
}

export function adminErrMsg(e: unknown): string {
  const anyE = e as { shortMessage?: string; message?: string };
  const raw = anyE?.shortMessage || anyE?.message || String(e);
  if (/OnlyTreasury/.test(raw)) return "Only the treasury wallet configured in PPPFeeVault can run this.";
  if (/PumpTooEarly/.test(raw)) return "Too early. Wait until the 24-hour pump timer reaches zero.";
  if (/EmptyPot/.test(raw)) return "That pot is empty right now (0 ETH available).";
  if (/NotLaunchedToken/.test(raw)) return "That address is not a token launched through PPPFactory.";
  if (/PppTokenNotSet/.test(raw)) return "Set the flagship $PPP token first before running Buy & Burn.";
  if (/PppTokenAlreadySet/.test(raw)) return "The flagship $PPP token is already locked and cannot be changed.";
  if (/FactoryNotSet/.test(raw)) return "PPPFactory is not wired into the vault yet.";
  if (/InvalidAmount/.test(raw)) return "Amount must be greater than 0 and within the treasury balance.";
  if (/NothingToClaim/.test(raw)) return "Treasury balance is 0 ETH — nothing to withdraw.";
  if (/SlippageExceeded/.test(raw)) return "Output fell below your minTokensOut. Refresh the quote or raise slippage.";
  if (/ZeroAddress/.test(raw)) return "Enter a valid non-zero address.";
  return errMsg(e);
}
