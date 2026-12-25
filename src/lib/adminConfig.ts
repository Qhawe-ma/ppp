import { isAddress, type Address } from "viem";

function parseNonZeroAddress(raw: string | undefined): Address | undefined {
  if (!raw) return undefined;
  const trimmed = raw.trim();
  if (!isAddress(trimmed)) return undefined;
  if (/^0x0{40}$/i.test(trimmed)) return undefined;
  return trimmed as Address;
}

/**
 * Optional UI gate override (VITE_ADMIN_ADDRESS).
 *
 * IMPORTANT: The UI gate in Admin.tsx is purely cosmetic so random visitors do
 * not see internal controls. Real security lives entirely onchain: PPPFeeVault
 * reverts with OnlyTreasury() unless msg.sender == treasury.
 */
export const ADMIN_ADDRESS_OVERRIDE = parseNonZeroAddress(
  import.meta.env.VITE_ADMIN_ADDRESS as string | undefined,
);

export type DevMockMode = "authorized" | "not-authorized" | "undeployed" | null;

/**
 * Dev-only mock selector for local visual review and screenshots.
 * Strictly guarded by `import.meta.env.DEV`, so Vite/Rollup replaces this with
 * `null` and strips all mock paths from production builds (`vite build`).
 */
export function getDevMockMode(): DevMockMode {
  if (!import.meta.env.DEV) return null;
  if (typeof window === "undefined") return null;
  const fromSearch = new URLSearchParams(window.location.search).get("adminMock");
  const hashQuery = window.location.hash.includes("?") ? window.location.hash.split("?")[1] : "";
  const fromHash = new URLSearchParams(hashQuery).get("mock");
  const raw = (fromSearch || fromHash || "").trim().toLowerCase();
  if (raw === "authorized" || raw === "not-authorized" || raw === "undeployed") return raw;
  return null;
}
