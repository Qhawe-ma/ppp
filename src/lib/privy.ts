import type { PrivyClientConfig } from "@privy-io/react-auth";
import { robinhoodChain } from "./chain";

/** Public Privy App ID. Empty in local/CI so the app falls back to injected wagmi. */
export const PRIVY_APP_ID = (import.meta.env.VITE_PRIVY_APP_ID as string | undefined)?.trim() ?? "";

export const PRIVY_ENABLED = PRIVY_APP_ID.length > 0;

export const privyConfig: PrivyClientConfig = {
  defaultChain: robinhoodChain,
  supportedChains: [robinhoodChain],
  loginMethods: ["wallet", "email", "passkey"],
  appearance: {
    theme: "dark",
    accentColor: "#CCFF00",
    logo: "/ppp-logo.png",
    showWalletLoginFirst: true,
    walletChainType: "ethereum-only",
    landingHeader: "Connect to PPP",
  },
  embeddedWallets: {
    ethereum: {
      createOnLogin: "users-without-wallets",
    },
  },
};
