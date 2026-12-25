import { useMemo } from "react";
import { useQuery } from "@tanstack/react-query";
import { usePublicClient } from "wagmi";
import {
  encodeAbiParameters,
  keccak256,
  parseAbiItem,
  type Address,
  type Hex,
  type PublicClient,
} from "viem";
import {
  CHAINLINK_ETH_USD,
  FACTORY_ADDRESS,
  FEE_VAULT_ADDRESS,
  HOOK_ADDRESS,
  IS_CONFIGURED,
  NATIVE,
  POOL_MANAGER,
  STATE_VIEW,
  TICK_SPACING,
  chainlinkAbi,
  factoryAbi,
  feeVaultAbi,
  hookAbi,
  poolKeyComponents,
  stateViewAbi,
  swapEvent,
  tokenAbi,
} from "./contracts";
import { toNum } from "./format";

export type Point = { t: number; p: number; v?: number };

export type Coin = {
  address: Address;
  name: string;
  symbol: string;
  metadataURI: string;
  creator: Address;
  creatorTaxBps: number;
  taxMode: number;
  poolId: Hex;
  blockNumber: bigint;
  launchedAt: number; // unix seconds, 0 if unknown
  priceEth: number;
  priceUsd: number;
  mcapUsd: number;
  vol24hUsd: number;
  change24h: number;
  history: Point[];
  i: number;
};


const tokenLaunchedEvent = parseAbiItem(
  "event TokenLaunched(address token, address creator, bytes32 poolId, string name, string symbol, string metadataURI, uint16 creatorTaxBps, uint8 taxMode, int24 startTick, uint160 startSqrtPriceX96, uint256 ethPriceUsd8, uint256 launchFeeWei)",
);

export function poolIdFor(token: Address, hook: Address): Hex {
  return keccak256(encodeAbiParameters(poolKeyComponents, [NATIVE, token, 0, TICK_SPACING, hook]));
}

/** ETH per token from sqrtPriceX96 (currency0 = ETH, currency1 = token). */
export function ethPerToken(sqrtPriceX96: bigint): number {
  const s = Number(sqrtPriceX96) / 2 ** 96;
  const tokensPerEth = s * s;
  return tokensPerEth > 0 ? 1 / tokensPerEth : 0;
}

async function blockTimestamps(client: PublicClient, blocks: bigint[]): Promise<Map<string, number>> {
  const uniq = [...new Set(blocks.map((b) => b.toString()))];
  const out = new Map<string, number>();
  await Promise.all(
    uniq.map(async (b) => {
      try {
        const blk = await client.getBlock({ blockNumber: BigInt(b) });
        out.set(b, Number(blk.timestamp));
      } catch {
        /* ignore */
      }
    }),
  );
  return out;
}

export async function getEthUsd(client: PublicClient): Promise<number> {
  const r = (await client.readContract({
    address: CHAINLINK_ETH_USD,
    abi: chainlinkAbi,
    functionName: "latestRoundData",
  })) as readonly [bigint, bigint, bigint, bigint, bigint];
  return Number(r[1]) / 1e8;
}

type LaunchLog = {
  token: Address;
  creator: Address;
  poolId: Hex;
  name: string;
  symbol: string;
  metadataURI: string;
  creatorTaxBps: number;
  taxMode: number;
  blockNumber: bigint;
};


/** eth_getLogs with automatic range splitting (RPC caps a query at 10M blocks and 10,000 results). */
async function getLogsSafe<T>(
  client: PublicClient,
  params: { address: Address; event: unknown; args?: unknown },
  from: bigint,
  to: bigint,
  depth = 0,
): Promise<T[]> {
  const MAX_SPAN = 9_500_000n;
  if (to - from > MAX_SPAN) {
    const out: T[] = [];
    for (let f = from; f <= to; f += MAX_SPAN + 1n) {
      const t = f + MAX_SPAN > to ? to : f + MAX_SPAN;
      out.push(...(await getLogsSafe<T>(client, params, f, t, depth)));
    }
    return out;
  }
  try {
    return (await client.getLogs({ ...(params as object), fromBlock: from, toBlock: to } as never)) as T[];
  } catch (e) {
    const msg = String((e as { details?: string; message?: string }).details ?? (e as Error).message ?? e);
    if (depth > 24 || from >= to || !/limit|exceed|too many|range/i.test(msg)) throw e;
    const mid = (from + to) / 2n;
    const a = await getLogsSafe<T>(client, params, from, mid, depth + 1);
    const b = await getLogsSafe<T>(client, params, mid + 1n, to, depth + 1);
    return [...a, ...b];
  }
}

async function fetchLaunchLogs(client: PublicClient): Promise<LaunchLog[]> {
  if (!FACTORY_ADDRESS) return [];
  const latest = await client.getBlockNumber();
  // The public RPC has no archive state, so scan the whole chain in <=10M-block windows.
  const raw = await getLogsSafe<{ args: Record<string, unknown>; blockNumber: bigint | null }>(
    client,
    { address: FACTORY_ADDRESS, event: tokenLaunchedEvent },
    0n,
    latest,
  );
  const logs: LaunchLog[] = [];
  for (const l of raw) {
    const a = l.args as {
      token?: Address;
      creator?: Address;
      poolId?: Hex;
      name?: string;
      symbol?: string;
      metadataURI?: string;
      creatorTaxBps?: number;
      taxMode?: number;
    };
    if (!a.token) continue;
    logs.push({
      token: a.token,
      creator: a.creator ?? NATIVE,
      poolId: a.poolId ?? poolIdFor(a.token, HOOK_ADDRESS!),
      name: a.name ?? "",
      symbol: a.symbol ?? "",
      metadataURI: a.metadataURI ?? "",
      creatorTaxBps: Number(a.creatorTaxBps ?? 0),
      taxMode: Number(a.taxMode ?? 0),
      blockNumber: l.blockNumber ?? 0n,
    });
  }
  return logs;
}

export async function fetchCoins(client: PublicClient): Promise<{ coins: Coin[]; ethUsd: number }> {
  const ethUsd = await getEthUsd(client).catch(() => 0);
  if (!IS_CONFIGURED) return { coins: [], ethUsd };
  const launches = await fetchLaunchLogs(client);
  if (!launches.length) return { coins: [], ethUsd };

  const latestBlock = await client.getBlock({ blockTag: "latest" });
  const nowTs = Number(latestBlock.timestamp);
  const latest = latestBlock.number;
  // Estimate block of 24h ago from recent block rate.
  let blocksPerSec = 8;
  try {
    const back = latest > 100_000n ? latest - 100_000n : 0n;
    const b = await client.getBlock({ blockNumber: back });
    const dt = nowTs - Number(b.timestamp);
    if (dt > 0) blocksPerSec = Number(latest - back) / dt;
  } catch {
    /* default */
  }
  const span24h = BigInt(Math.ceil(86_400 * blocksPerSec * 1.05));
  const from24h = latest > span24h ? latest - span24h : 0n;

  const tsMap = await blockTimestamps(client, launches.map((l) => l.blockNumber));

  const coins = await Promise.all(
    launches.map(async (l, i): Promise<Coin> => {
      let priceEth = 0;
      try {
        const slot = (await client.readContract({
          address: STATE_VIEW,
          abi: stateViewAbi,
          functionName: "getSlot0",
          args: [l.poolId],
        })) as readonly [bigint, number, number, number];
        priceEth = ethPerToken(slot[0]);
      } catch {
        /* ignore */
      }
      const history: Point[] = [];
      let volEth = 0;
      let price24hAgo: number | undefined;
      try {
        const from = l.blockNumber > from24h ? l.blockNumber : from24h;
        const swaps = await getLogsSafe<{ args: { amount0?: bigint; sqrtPriceX96?: bigint }; blockNumber: bigint | null }>(
          client,
          { address: POOL_MANAGER, event: swapEvent, args: { id: l.poolId } },
          from,
          latest,
        );
        const swapTs = await blockTimestamps(
          client,
          swaps.length > 60
            ? swaps.filter((_, k) => k % Math.ceil(swaps.length / 60) === 0).map((s) => s.blockNumber ?? 0n)
            : swaps.map((s) => s.blockNumber ?? 0n),
        );
        const step = Math.max(1, Math.ceil(swaps.length / 60));
        swaps.forEach((s, k) => {
          const a0 = s.args.amount0 ?? 0n;
          volEth += toNum(a0 < 0n ? -a0 : a0);
          const p = ethPerToken(s.args.sqrtPriceX96 ?? 0n) * ethUsd;
          if (k % step === 0 || k === swaps.length - 1) {
            const t = swapTs.get((s.blockNumber ?? 0n).toString()) ?? 0;
            history.push({ t, p });
          }
        });
      } catch {
        /* logs optional */
      }
      const priceUsd = priceEth * ethUsd;
      const launchedAt = tsMap.get(l.blockNumber.toString()) ?? 0;
      if (history.length) {
        const first = history[0].p;
        if (launchedAt && nowTs - launchedAt < 86_400) price24hAgo = 4500 / 1e9; // $4,500 FDV start
        else price24hAgo = first;
      }
      const change24h = price24hAgo && price24hAgo > 0 ? ((priceUsd - price24hAgo) / price24hAgo) * 100 : 0;
      return {
        address: l.token,
        name: l.name,
        symbol: l.symbol,
        metadataURI: l.metadataURI,
        creator: l.creator,
        creatorTaxBps: l.creatorTaxBps,
        taxMode: l.taxMode,
        poolId: l.poolId,
        blockNumber: l.blockNumber,
        launchedAt,
        priceEth,
        priceUsd,
        mcapUsd: priceUsd * 1e9,
        vol24hUsd: volEth * ethUsd,
        change24h: Math.round(change24h * 100) / 100,
        history,
        i,
      };
    }),
  );
  return { coins, ethUsd };
}

export function useCoins() {
  const client = usePublicClient();
  const q = useQuery({
    queryKey: ["ppp-coins", FACTORY_ADDRESS],
    enabled: Boolean(client),
    refetchInterval: 30_000,
    queryFn: () => fetchCoins(client as PublicClient),
  });
  const coins = useMemo(() => q.data?.coins ?? [], [q.data]);
  return { ...q, coins, ethUsd: q.data?.ethUsd ?? 0 };
}

export type VaultState = {
  treasuryBalance: bigint;
  pppBuyBurnPot: bigint;
  dailyPumpPot: bigint;
  nextPumpTime: bigint;
  lastPumpWinner: Address;
  lastPumpEth: bigint;
  pumpCount: bigint;
  totalPppTokensBurned: bigint;
  pppToken: Address;
};

export function useVault() {
  const client = usePublicClient();
  return useQuery({
    queryKey: ["ppp-vault", FEE_VAULT_ADDRESS],
    enabled: Boolean(client && FEE_VAULT_ADDRESS),
    refetchInterval: 30_000,
    queryFn: async (): Promise<VaultState> => {
      const c = client as PublicClient;
      const read = (functionName: string) =>
        c.readContract({ address: FEE_VAULT_ADDRESS!, abi: feeVaultAbi as never, functionName } as never);
      const [treasuryBalance, pppBuyBurnPot, dailyPumpPot, nextPumpTime, lastPumpWinner, lastPumpEth, pumpCount, totalPppTokensBurned, pppToken] =
        await Promise.all(
          [
            "treasuryBalance",
            "pppBuyBurnPot",
            "dailyPumpPot",
            "nextPumpTime",
            "lastPumpWinner",
            "lastPumpEth",
            "pumpCount",
            "totalPppTokensBurned",
            "pppToken",
          ].map(read),
        );
      return {
        treasuryBalance: treasuryBalance as bigint,
        pppBuyBurnPot: pppBuyBurnPot as bigint,
        dailyPumpPot: dailyPumpPot as bigint,
        nextPumpTime: nextPumpTime as bigint,
        lastPumpWinner: lastPumpWinner as Address,
        lastPumpEth: lastPumpEth as bigint,
        pumpCount: pumpCount as bigint,
        totalPppTokensBurned: totalPppTokensBurned as bigint,
        pppToken: pppToken as Address,
      };
    },
  });
}

export type SellStatus = {
  totalBalance: bigint;
  pumpPace: bigint;
  soldInWindow: bigint;
  remainingToday: bigint;
  windowResetAt: bigint;
  dustExitAvailable: boolean;
  daysLeft: bigint;
};

export function useSellStatus(token: Address | undefined, user: Address | undefined) {
  const client = usePublicClient();
  return useQuery({
    queryKey: ["ppp-sell-status", token, user],
    enabled: Boolean(client && token && user),
    refetchInterval: 15_000,
    queryFn: async (): Promise<SellStatus> => {
      const r = (await (client as PublicClient).readContract({
        address: token!,
        abi: tokenAbi as never,
        functionName: "getDailySellStatus",
        args: [user!],
      } as never)) as readonly [bigint, bigint, bigint, bigint, bigint, boolean];
      // Pump Pace 6-tuple: totalBalance, userPumpPace, soldInWindow, remainingToday, windowResetAt, dustExitAvailable
      const daysLeft = (await (client as PublicClient).readContract({
        address: token!,
        abi: tokenAbi as never,
        functionName: "pumpPaceDaysLeft",
        args: [user!],
      } as never)) as bigint;
      return {
        totalBalance: r[0],
        pumpPace: r[1],
        soldInWindow: r[2],
        remainingToday: r[3],
        windowResetAt: r[4],
        dustExitAvailable: r[5],
        daysLeft,
      };
    },
  });
}

export function useLaunchFee() {
  const client = usePublicClient();
  return useQuery({
    queryKey: ["ppp-launch-fee", FACTORY_ADDRESS],
    enabled: Boolean(client && FACTORY_ADDRESS),
    refetchInterval: 60_000,
    queryFn: async () =>
      (await (client as PublicClient).readContract({
        address: FACTORY_ADDRESS!,
        abi: factoryAbi as never,
        functionName: "getLaunchFeeWei",
      } as never)) as bigint,
  });
}

export { hookAbi };
