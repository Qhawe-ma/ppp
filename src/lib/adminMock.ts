import { getAddress, type Address } from "viem";
import type { AdminCoinRow, AdminVaultSnapshot } from "./adminData";

const addr = (hex: string): Address => getAddress(hex.toLowerCase());

/**
 * Dev-only mock fixtures used solely when `import.meta.env.DEV` is true and
 * `?adminMock=authorized|not-authorized|undeployed` is passed. Never shipped in
 * production builds.
 */
export const MOCK_TREASURY_ADDRESS: Address = addr("0x7F3a91c4D2E8b5012A4c9091B6E2c714D9F042A1");
export const MOCK_OTHER_ADDRESS: Address = addr("0x19C204bE77d13A5b9f01dC628e4823A09bE1582C");
export const MOCK_FACTORY_ADDRESS: Address = addr("0x4B82e9031C5D2a41E77b9321C09e8f1103A52bD0");
export const MOCK_HOOK_ADDRESS: Address = addr("0x80F1c028a6B344d51E01c600A4221b5520D310C4");
export const MOCK_PPP_TOKEN: Address = addr("0x9100aB2340D91f67c112B44198E3001cA5218F01");

const CANDLE_ADDR = addr("0xA241e098b34C102F991c7712b401E280d6104B12");
const HOODS_ADDR = addr("0x31F8c721a490Be03D219A055c11044dE8a213004");
const STEADY_ADDR = addr("0x72E4d5109b88A221f301980C5633A77e0f90C118");

export function makeMockVault(nowSec: number, ready: boolean): AdminVaultSnapshot {
  return {
    treasury: MOCK_TREASURY_ADDRESS,
    deployer: MOCK_TREASURY_ADDRESS,
    hook: MOCK_HOOK_ADDRESS,
    factory: MOCK_FACTORY_ADDRESS,
    pppToken: MOCK_PPP_TOKEN,
    treasuryBalance: 4_820_000_000_000_000_000n, // 4.82 ETH
    pppBuyBurnPot: 2_892_000_000_000_000_000n, // 2.892 ETH
    dailyPumpPot: 1_928_000_000_000_000_000n, // 1.928 ETH
    totalCreatorPending: 1_140_000_000_000_000_000n, // 1.14 ETH
    totalPppEthBurned: 9_450_000_000_000_000_000n, // 9.45 ETH
    totalPppTokensBurned: 18_420_000_000_000_000_000_000_000n, // 18.42M
    nextPumpTime: BigInt(ready ? nowSec - 120 : nowSec + 5 * 3600 + 42 * 60 + 18),
    lastPumpTime: BigInt(nowSec - 18 * 3600 - 17 * 60),
    lastPumpWinner: CANDLE_ADDR,
    lastPumpEth: 1_410_000_000_000_000_000n,
    lastPumpTokensBurned: 4_910_000_000_000_000_000_000_000n,
    pumpCount: 11n,
    totalDailyPumpEth: 12_880_000_000_000_000_000n,
    totalDailyPumpTokensBurned: 41_250_000_000_000_000_000_000_000n,
    pumpInterval: 86_400n,
    launchedCount: 6n,
  };
}

export const MOCK_ETH_USD = 3_420;

export const MOCK_COINS: AdminCoinRow[] = [
  {
    address: CANDLE_ADDR,
    name: "Green Candle Club",
    symbol: "CANDLE",
    metadataURI: "",
    mcapUsd: 284_000,
    vol24hUsd: 92_400,
    change24h: 34.2,
    holders: 412,
    creatorTaxBps: 100,
    taxMode: 2,
    launchedAt: Math.floor(Date.now() / 1000) - 86_400 * 5,
  },
  {
    address: HOODS_ADDR,
    name: "Robin Hoods",
    symbol: "HOODS",
    metadataURI: "",
    mcapUsd: 162_500,
    vol24hUsd: 64_180,
    change24h: 18.7,
    holders: 289,
    creatorTaxBps: 200,
    taxMode: 1,
    launchedAt: Math.floor(Date.now() / 1000) - 86_400 * 3,
  },
  {
    address: STEADY_ADDR,
    name: "Steady Hands",
    symbol: "STEADY",
    metadataURI: "",
    mcapUsd: 98_200,
    vol24hUsd: 38_750,
    change24h: -4.6,
    holders: 194,
    creatorTaxBps: 0,
    taxMode: 0,
    launchedAt: Math.floor(Date.now() / 1000) - 86_400 * 7,
  },
  {
    address: MOCK_PPP_TOKEN,
    name: "Player Pump Player",
    symbol: "PPP",
    metadataURI: "",
    mcapUsd: 615_000,
    vol24hUsd: 141_200,
    change24h: 12.1,
    holders: 836,
    creatorTaxBps: 0,
    taxMode: 0,
    launchedAt: Math.floor(Date.now() / 1000) - 86_400 * 14,
  },
];
