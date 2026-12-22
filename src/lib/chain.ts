import { defineChain } from "viem";
import { RPC_URL } from "./contracts";

/** Robinhood Chain Mainnet (4663) — the only chain PPP runs on. */
export const robinhoodMainnet = defineChain({
  id: 4663,
  name: "Robinhood Chain",
  nativeCurrency: { name: "Ether", symbol: "ETH", decimals: 18 },
  rpcUrls: { default: { http: [RPC_URL] } },
  blockExplorers: { default: { name: "Blockscout", url: "https://robinhoodchain.blockscout.com" } },
  contracts: { multicall3: { address: "0xcA11bde05977b3631167028862bE2a173976CA11" } },
});

/** Alias used by Privy `defaultChain` / `supportedChains`. */
export const robinhoodChain = robinhoodMainnet;
