import { formatUnits, parseUnits } from "viem";

export function toNum(v: bigint | undefined, decimals = 18): number {
  if (v === undefined) return 0;
  return Number(formatUnits(v, decimals));
}

export const fmt = (n: number) => n.toLocaleString("en-US", { maximumFractionDigits: 2 });

export function fmtTok(v: bigint | undefined, maxFrac = 2): string {
  if (v === undefined) return "—";
  const n = toNum(v);
  if (n >= 1_000_000) return (n / 1_000_000).toLocaleString("en-US", { maximumFractionDigits: 2 }) + "M";
  return n.toLocaleString("en-US", { maximumFractionDigits: n < 1 ? 6 : maxFrac });
}

export function fmtEth(v: bigint | undefined, digits = 6): string {
  if (v === undefined) return "—";
  return toNum(v).toLocaleString("en-US", { maximumFractionDigits: digits });
}

export function shortUsd(n: number | undefined): string {
  if (n === undefined || !isFinite(n)) return "—";
  if (n >= 1e6) return "$" + (n / 1e6).toFixed(2) + "M";
  if (n >= 1e3) return "$" + (n / 1e3).toFixed(1) + "K";
  return "$" + n.toFixed(n < 1 ? 4 : 2);
}

export function fmtPrice(n: number | undefined): string {
  if (n === undefined || !isFinite(n) || n === 0) return "—";
  if (n >= 1) return n.toFixed(4);
  const s = n.toFixed(12).replace(/0+$/, "");
  return s.length > 12 ? n.toPrecision(4) : s;
}

export function shortAddr(a?: string): string {
  if (!a) return "—";
  return a.slice(0, 6) + "…" + a.slice(-4);
}

export function parseAmount(s: string, decimals = 18): bigint | undefined {
  const t = s.trim().replace(/,/g, "");
  if (!t || !/^\d*\.?\d*$/.test(t) || t === ".") return undefined;
  try {
    return parseUnits(t, decimals);
  } catch {
    return undefined;
  }
}

export function hms(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  return [Math.floor(s / 3600), Math.floor(s / 60) % 60, s % 60].map((n) => String(n).padStart(2, "0")).join(":");
}

export function ageLabel(ts: number | undefined, now = Date.now() / 1000): string {
  if (!ts) return "";
  const m = Math.max(0, Math.floor((now - ts) / 60));
  if (m < 60) return m + "m ago";
  if (m < 1440) return Math.floor(m / 60) + "h ago";
  return Math.floor(m / 1440) + "d ago";
}

export function taxModeLabel(mode: number): string {
  if (mode === 1) return "Creator ETH";
  if (mode === 2) return "Auto-Burn for Holders";
  return "None";
}

export function errMsg(e: unknown): string {
  const anyE = e as { shortMessage?: string; message?: string };
  const m = anyE?.shortMessage || anyE?.message || String(e);
  if (/DailySellCapExceeded/.test(m)) return "This sell is above your remaining daily sell limit (min of 10% of eligible balance or 200,000 tokens per 24h).";
  if (/InsufficientEligibleBalance/.test(m))
    return "Not enough eligible tokens. Tokens received by wallet transfer unlock for selling after 48h.";
  if (/User rejected|denied|rejected the request/i.test(m)) return "Transaction rejected in wallet.";
  if (/InsufficientLaunchFee/.test(m)) return "Launch fee too low. Refresh the fee and try again.";
  if (/InvalidCreatorTax/.test(m)) return "Invalid creator tax. Max is 3% (300 bps).";
  if (/SlippageExceeded|Too little received|V4TooLittleReceived|InsufficientOutput/i.test(m))
    return "Price moved beyond your slippage tolerance. Try a higher slippage or a smaller amount.";
  if (/NothingToClaim/.test(m)) return "Nothing to claim.";
  if (/StaleOracleData/.test(m)) return "Chainlink ETH/USD price is stale; launch is paused until it updates.";
  return m.length > 240 ? m.slice(0, 240) + "…" : m;
}

/** Resolve a metadata URI (https, ipfs://, or a JSON metadata URL) to something usable as an <img src>. */
export function imageSrc(uri: string | undefined): string | undefined {
  if (!uri) return undefined;
  const u = uri.trim();
  if (u.startsWith("ipfs://")) return "https://ipfs.io/ipfs/" + u.slice(7);
  if (/^https?:\/\//.test(u) || u.startsWith("data:image/") || u.startsWith("blob:")) return u;
  return undefined;
}
