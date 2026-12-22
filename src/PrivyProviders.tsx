import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { PrivyProvider } from "@privy-io/react-auth";
import { WagmiProvider, createConfig } from "@privy-io/wagmi";
import { useState, type ReactNode } from "react";
import { http } from "wagmi";
import { robinhoodChain } from "./lib/chain";
import { RPC_URL } from "./lib/contracts";
import { PRIVY_APP_ID, privyConfig } from "./lib/privy";
import { PrivyWalletBridge } from "./lib/privyWallet";

const privyWagmiConfig = createConfig({
  chains: [robinhoodChain],
  transports: { [robinhoodChain.id]: http(RPC_URL) },
});

export function PrivyProviders({ children }: { children: ReactNode }) {
  const [qc] = useState(() => new QueryClient());
  return (
    <PrivyProvider appId={PRIVY_APP_ID} config={privyConfig}>
      <QueryClientProvider client={qc}>
        <WagmiProvider config={privyWagmiConfig}>
          <PrivyWalletBridge>{children}</PrivyWalletBridge>
        </WagmiProvider>
      </QueryClientProvider>
    </PrivyProvider>
  );
}
