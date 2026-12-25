import type { Address, Hex } from "viem";
import type { Coin, Point } from "./data";

export type PreviewTrade = {
  id: string;
  side: "Buy" | "Sell";
  eth: number;
  tokens: number;
  priceUsd: number;
  wallet: Address;
  ago: string;
  hash: string;
};

export type PreviewHolder = {
  rank: number;
  address: Address;
  label?: "lp" | "dev";
  balance: number;
  sharePct: number;
  paceToday: number | null;
};

export type PreviewCoin = Coin & {
  preview: true;
  holders: number;
  description: string;
  liquidityUsd: number;
};

const SUPPLY = 1_000_000_000;
const ZERO_POOL = ("0x" + "0".repeat(64)) as Hex;

function svgArt(bg: string, fg: string, mark: string): string {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96"><rect width="96" height="96" rx="48" fill="${bg}"/><text x="48" y="58" text-anchor="middle" font-family="Inter,Arial,sans-serif" font-size="28" font-weight="700" fill="${fg}">${mark}</text></svg>`;
  return "data:image/svg+xml;utf8," + encodeURIComponent(svg);
}

function rng(seed: number) {
  let s = seed >>> 0 || 1;
  return () => {
    s = (Math.imul(s, 1664525) + 1013904223) >>> 0;
    return s / 4294967296;
  };
}

function history(endPrice: number, change24h: number, seed: number): Point[] {
  const now = Math.floor(Date.now() / 1000);
  const start = endPrice / (1 + change24h / 100);
  const rand = rng(seed * 97 + 13);
  const steps = 7 * 24 * 4;
  const day = 24 * 4;
  const raw: number[] = [];
  let price = start * 0.78;
  for (let i = 0; i <= steps; i++) {
    if (i === steps - day) price = start;
    const shock = (rand() - 0.48) * 0.07;
    const jump = rand() > 0.9 ? (rand() - 0.42) * 0.12 : 0;
    if (i > 0 && i !== steps - day) price = Math.max(price * (1 + shock + jump), endPrice * 0.04);
    raw.push(price);
  }
  const endWalk = raw[steps];
  for (let j = 0; j <= day; j++) {
    const i = steps - day + j;
    const t = j / day;
    const pinned = raw[i] * (start / raw[steps - day]) * Math.pow(endPrice / endWalk, t);
    raw[i] = j === 0 ? start : j === day ? endPrice : Math.max(pinned, endPrice * 0.04);
  }
  const pts: Point[] = [];
  for (let i = 0; i <= steps; i++) {
    const t = now - (steps - i) * 900;
    const v = 0.25 + rand() * 0.8 + Math.abs(raw[i] - raw[Math.max(0, i - 1)]) / Math.max(raw[i], 1e-12);
    pts.push({ t, p: raw[i], v });
  }
  return pts;
}

function coin(input: {
  address: Address;
  creator: Address;
  name: string;
  symbol: string;
  art: string;
  mcapUsd: number;
  change24h: number;
  vol24hUsd: number;
  holders: number;
  taxBps: number;
  launchedHoursAgo: number;
  description: string;
  seed: number;
}): PreviewCoin {
  const priceUsd = input.mcapUsd / SUPPLY;
  return {
    preview: true,
    address: input.address,
    name: input.name,
    symbol: input.symbol,
    metadataURI: input.art,
    creator: input.creator,
    creatorTaxBps: input.taxBps,
    taxMode: input.taxBps ? 1 : 0,
    poolId: ZERO_POOL,
    blockNumber: 0n,
    launchedAt: Math.floor(Date.now() / 1000) - input.launchedHoursAgo * 3600,
    priceEth: 0,
    priceUsd,
    mcapUsd: input.mcapUsd,
    vol24hUsd: input.vol24hUsd,
    change24h: input.change24h,
    history: history(priceUsd, input.change24h, input.seed),
    i: input.seed,
    holders: input.holders,
    description: input.description,
    liquidityUsd: input.mcapUsd,
  };
}

export const PREVIEW_COINS: PreviewCoin[] = [
  coin({
    address: "0x5050505050505050505050505050505050505050",
    creator: "0x1111111111111111111111111111111111111111",
    name: "Player Pump Player",
    symbol: "PPP",
    art: "/ppp-logo.png",
    mcapUsd: 48_200,
    change24h: 142.4,
    vol24hUsd: 19_400,
    holders: 184,
    taxBps: 100,
    launchedHoursAgo: 18,
    description: "The house coin. Pool stays locked, and nobody dumps the whole bag in one clip.",
    seed: 3,
  }),
  coin({
    address: "0x484f4f4443415400000000000000000000000001",
    creator: "0x2222222222222222222222222222222222222222",
    name: "Hood Cat",
    symbol: "HOODCAT",
    art: svgArt("#e8f6c8", "#1d3a12", "HC"),
    mcapUsd: 21_600,
    change24h: 36.8,
    vol24hUsd: 8_120,
    holders: 97,
    taxBps: 100,
    launchedHoursAgo: 9,
    description: "A cat in a hoodie who thinks the chart owes him rent.",
    seed: 7,
  }),
  coin({
    address: "0x4c494d4550555000000000000000000000000002",
    creator: "0x3333333333333333333333333333333333333333",
    name: "Lime Pup",
    symbol: "LIME",
    art: svgArt("#f3f7d4", "#3d4a10", "LP"),
    mcapUsd: 12_450,
    change24h: -8.6,
    vol24hUsd: 3_480,
    holders: 61,
    taxBps: 0,
    launchedHoursAgo: 5,
    description: "Small dog. Loud bark. Zero creator tax.",
    seed: 11,
  }),
  coin({
    address: "0x434841494e46524f470000000000000000000003",
    creator: "0x4444444444444444444444444444444444444444",
    name: "Chain Frog",
    symbol: "FROG",
    art: svgArt("#dff3ea", "#0f3d2c", "CF"),
    mcapUsd: 7_880,
    change24h: 19.2,
    vol24hUsd: 1_940,
    holders: 44,
    taxBps: 200,
    launchedHoursAgo: 2,
    description: "Sits on the chain and waits for the next green candle.",
    seed: 15,
  }),
];

export function isPreviewAddress(value: string | undefined): boolean {
  if (!value) return false;
  const key = value.toLowerCase();
  return PREVIEW_COINS.some((c) => c.address.toLowerCase() === key);
}

export function previewCoin(value: string | undefined): PreviewCoin | undefined {
  if (!value) return undefined;
  const key = value.toLowerCase();
  return PREVIEW_COINS.find((c) => c.address.toLowerCase() === key);
}

const HOLDER_ADDRS: Address[] = [
  "0x7c1e9a04b6d2f8135a90c4e7d1b6082f3a5c9e17",
  "0x2b8d4f16c0a7935e1d6b8c4a2f9071e5d3c6a840",
  "0x91a0c3e7d5b2486f0c1e9a7d4b2f6083c5e1a974",
  "0x4e6b1d90a8c3f2570d9e4b1c7a5f2086d3c9e142",
  "0xc5d8a2170e4b9f63a1c7d0e5b8f246913a0c7d58",
  "0x18f3c6a90d2e7b541c8a0f3d6e9b2475a1c8d0e3",
  "0x6a9d2e14c7b0f5831a4d8c0e6b2f9753d1a8c046",
  "0xd0b7e4c19a5f2860d3b8e1c6a4f70925b8d3e6a1",
  "0x3f5a8c21d6e0b9742c7a1f5d8e0b3649a2c7d150",
  "0x8e2c5b70a1d4f6930e8c2b5a7d1f4068c3e9a275",
  "0xb4f1d8a36c0e7952b7f1d4a8c2e60539a7b1d4f0",
  "0x5d0a7c3e9b2f1648d5a0c7e3b9f24618a0d5c7e2",
  "0xe7b3a9c15d0f4826e1b7a3c9d5f02864b0e7a3c1",
];

const WALLETS: Address[] = [
  "0xa1b2c3d4e5f60718293a4b5c6d7e8f9012345678",
  "0xb2c3d4e5f60718293a4b5c6d7e8f9012345678a1",
  "0xc3d4e5f60718293a4b5c6d7e8f9012345678a1b2",
  "0xd4e5f60718293a4b5c6d7e8f9012345678a1b2c3",
  "0xe5f60718293a4b5c6d7e8f9012345678a1b2c3d4",
  "0xf60718293a4b5c6d7e8f9012345678a1b2c3d4e5",
  "0x0718293a4b5c6d7e8f9012345678a1b2c3d4e5f6",
  "0x18293a4b5c6d7e8f9012345678a1b2c3d4e5f607",
  "0x293a4b5c6d7e8f9012345678a1b2c3d4e5f60718",
  "0x3a4b5c6d7e8f9012345678a1b2c3d4e5f6071829",
  "0x4b5c6d7e8f9012345678a1b2c3d4e5f60718293a",
  "0x5c6d7e8f9012345678a1b2c3d4e5f60718293a4b",
];

const AGOS = ["2m ago", "5m ago", "8m ago", "12m ago", "18m ago", "24m ago", "31m ago", "44m ago", "1h ago", "1h ago", "2h ago", "2h ago", "3h ago", "4h ago", "5h ago", "7h ago", "9h ago", "11h ago"];

export function previewTrades(c: PreviewCoin): PreviewTrade[] {
  return AGOS.map((ago, i) => {
    const side: "Buy" | "Sell" = i % 3 === 2 ? "Sell" : "Buy";
    const eth = Number((0.04 + ((i * 7 + c.i) % 11) * 0.035).toFixed(3));
    const priceUsd = c.priceUsd * (1 + ((i % 5) - 2) * 0.012);
    const tokens = Math.round((eth * 3200) / priceUsd / 1000) * 1000;
    return {
      id: c.symbol + "-" + i,
      side,
      eth,
      tokens,
      priceUsd,
      wallet: WALLETS[i % WALLETS.length],
      ago,
      hash: "0xpreview" + c.symbol.toLowerCase() + String(i).padStart(2, "0"),
    };
  });
}

export function previewHolders(c: PreviewCoin): PreviewHolder[] {
  const lpBalance = 612_400_000;
  const devBalance = 18_400_000;
  const rows: PreviewHolder[] = [
    {
      rank: 1,
      address: "0x8366a39cc670b4001a1121b8f6a443a643e40951",
      label: "lp",
      balance: lpBalance,
      sharePct: (lpBalance / SUPPLY) * 100,
      paceToday: null,
    },
    {
      rank: 2,
      address: c.creator,
      label: "dev",
      balance: devBalance,
      sharePct: (devBalance / SUPPLY) * 100,
      paceToday: devBalance / PACE_DAYS,
    },
  ];
  let remaining = SUPPLY - lpBalance - devBalance;
  for (let i = 0; i < 13; i++) {
    const balance = Math.round(remaining * (0.18 - i * 0.008));
    remaining -= balance;
    rows.push({
      rank: 0,
      address: HOLDER_ADDRS[i],
      balance,
      sharePct: (balance / SUPPLY) * 100,
      paceToday: balance / PACE_DAYS,
    });
  }
  return rows
    .sort((a, b) => b.balance - a.balance)
    .map((row, i) => ({ ...row, rank: i + 1 }));
}

export const PACE_DAYS = 30;

/** Pump Pace: 1/30 of the bag per 24h, so every bag is out in 30 days. */
export function pumpPace(balance: number): number {
  return balance / PACE_DAYS;
}
